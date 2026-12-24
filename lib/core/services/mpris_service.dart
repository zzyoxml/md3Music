import 'dart:async';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import '../platform_capabilities.dart';

/// Linux 桌面移植：MPRIS2（org.mpris.MediaPlayer2）D-Bus 服务。
///
/// KDE Plasma 媒体小组件、`playerctl`、锁屏媒体控制、蓝牙/耳机媒体键等
/// 都通过 session bus 上的 org.mpris.MediaPlayer2.md3music 控制播放器。
/// 本服务只做「状态镜像 + 命令转发」：
/// - 播放器状态（歌名/歌手/专辑/封面/时长/播放态/循环/随机/倍速/音量）
///   由 PlayerProvider 在 [_pushNotification] 处调用 [update] 推入；
/// - 控制命令通过回调交回 PlayerProvider，不直接碰 AudioService。
class MprisService {
  MprisService._();

  static final MprisService instance = MprisService._();

  static const String busName = 'org.mpris.MediaPlayer2.md3music';
  static const String objectPath = '/org/mpris/MediaPlayer2';
  static const String rootInterface = 'org.mpris.MediaPlayer2';
  static const String playerInterface = 'org.mpris.MediaPlayer2.Player';
  static const String trackPathPrefix = '/com/md3music/track/';
  static const String desktopEntryId = 'md3music';

  DBusClient? _client;
  _MprisObject? _object;
  bool _initStarted = false;
  bool _available = false;

  /// 播放器命令回调，由 PlayerProvider 在初始化时注入。
  VoidCallback? onPlay;
  VoidCallback? onPause;
  VoidCallback? onTogglePlayPause;
  VoidCallback? onNext;
  VoidCallback? onPrevious;
  VoidCallback? onStop;
  void Function(Duration)? onSeekTo;
  void Function(double)? onSetVolume;

  /// 实时读取当前位置（由 PlayerProvider 注入 `() => _position`）。
  Duration Function()? positionProvider;

  // ---- 状态镜像 ----
  String _trackId = '';
  String _title = '';
  String _artist = '';
  String _album = '';
  String? _artUrl;
  Duration _duration = Duration.zero;
  bool _hasTrack = false;
  bool _isPlaying = false;
  String _loopStatus = 'None';
  bool _shuffle = false;
  double _rate = 1.0;
  double _volume = 1.0;
  String _playbackStatusCache = 'Stopped';

  bool get isAvailable => _available;

  Future<void> init() async {
    if (_initStarted || !isLinuxDesktop) return;
    _initStarted = true;
    try {
      final client = DBusClient.session();
      final object = _MprisObject(this);
      client.nameAcquired.listen((name) {
        if (name == busName) {
          _available = true;
        }
      });
      client.nameLost.listen((name) {
        if (name == busName) _available = false;
      });
      final reply = await client.requestName(
        busName,
        flags: const {
          DBusRequestNameFlag.doNotQueue,
          DBusRequestNameFlag.allowReplacement,
        },
      );
      if (reply != DBusRequestNameReply.primaryOwner &&
          reply != DBusRequestNameReply.alreadyOwner) {
        debugPrint('[Mpris] 未能取得总线名 $busName：$reply');
        await client.close();
        return;
      }
      await client.registerObject(object);
      _client = client;
      _object = object;
      _available = true;
      debugPrint('[Mpris] 已注册 $busName');
    } catch (e) {
      debugPrint('[Mpris] 初始化失败（无 session bus 时属正常降级）：$e');
    }
  }

  Future<void> dispose() async {
    final client = _client;
    _client = null;
    _object = null;
    _available = false;
    try {
      await client?.close();
    } catch (_) {}
  }

  static String trackPathFor(String songId) {
    final cleaned = songId.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
    final safe = cleaned.isEmpty ? 'unknown' : cleaned;
    return '$trackPathPrefix$safe';
  }

  static String loopStatusFor(String loopModeName) {
    switch (loopModeName) {
      case 'one':
        return 'Track';
      case 'all':
        return 'Playlist';
      default:
        return 'None';
    }
  }

  String get playbackStatus {
    if (!_hasTrack) return 'Stopped';
    return _isPlaying ? 'Playing' : 'Paused';
  }

  Duration get position {
    try {
      return positionProvider?.call() ?? Duration.zero;
    } catch (_) {
      return Duration.zero;
    }
  }

  Map<String, DBusValue> _metadata() {
    final trackId = _trackId.isEmpty ? trackPathFor('none') : _trackId;
    final map = <String, DBusValue>{
      'mpris:trackid': DBusObjectPath(trackId),
      'mpris:length': DBusInt64(_duration.inMicroseconds),
      'xesam:title': DBusString(_title),
      'xesam:artist': DBusArray.string(
        _artist.isEmpty ? const <String>[] : <String>[_artist],
      ),
    };
    if (_album.isNotEmpty) {
      map['xesam:album'] = DBusString(_album);
    }
    final art = _artUrl;
    if (art != null && art.isNotEmpty) {
      map['mpris:artUrl'] = DBusString(art);
    }
    return map;
  }

  /// 由 PlayerProvider 的 `_pushNotification` 调用：推入最新播放状态。
  void update({
    required String songId,
    required String title,
    required String artist,
    String? album,
    String? artUrl,
    required bool isPlaying,
    required Duration duration,
    required String loopModeName,
    required bool shuffleEnabled,
    required double playbackRate,
    double? volume,
  }) {
    final newTrackId = trackPathFor(songId);
    final newLoop = loopStatusFor(loopModeName);
    final newVolume = volume?.clamp(0.0, 1.0);
    final changed = <String, DBusValue>{};

    if (_trackId != newTrackId ||
        _title != title ||
        _artist != artist ||
        _album != (album ?? '') ||
        _artUrl != artUrl ||
        _duration != duration) {
      _trackId = newTrackId;
      _title = title;
      _artist = artist;
      _album = album ?? '';
      _artUrl = artUrl;
      _duration = duration;
      changed['Metadata'] = DBusDict.stringVariant(_metadata());
    }
    _hasTrack = true;
    _isPlaying = isPlaying;
    final newStatus = playbackStatus;
    if (newStatus != _playbackStatusCache) {
      _playbackStatusCache = newStatus;
      changed['PlaybackStatus'] = DBusString(newStatus);
    }
    if (newLoop != _loopStatus) {
      _loopStatus = newLoop;
      changed['LoopStatus'] = DBusString(newLoop);
    }
    if (shuffleEnabled != _shuffle) {
      _shuffle = shuffleEnabled;
      changed['Shuffle'] = DBusBoolean(shuffleEnabled);
    }
    if (playbackRate != _rate) {
      _rate = playbackRate.clamp(0.25, 4.0);
      changed['Rate'] = DBusDouble(_rate);
    }
    if (newVolume != null && newVolume != _volume) {
      _volume = newVolume;
      changed['Volume'] = DBusDouble(_volume);
    }
    _emitChanged(changed);
  }

  void _emitChanged(Map<String, DBusValue> changed) {
    final object = _object;
    if (object == null || changed.isEmpty) return;
    unawaited(
      object
          .emitPropertiesChanged(playerInterface, changedProperties: changed)
          .catchError((Object e) {
        debugPrint('[Mpris] PropertiesChanged 发送失败：$e');
      }),
    );
  }

  void _notifySeeked(Duration target) {
    final object = _object;
    if (object == null) return;
    unawaited(
      object
          .emitSignal(playerInterface, 'Seeked', [
        DBusInt64(target.inMicroseconds < 0 ? 0 : target.inMicroseconds),
      ])
          .catchError((Object e) {
        debugPrint('[Mpris] Seeked 发送失败：$e');
      }),
    );
  }

  Future<DBusMethodResponse> _handleMethod(DBusMethodCall call) async {
    final iface = call.interface;
    final name = call.name;
    if (iface == rootInterface) {
      switch (name) {
        case 'Raise':
          return DBusMethodSuccessResponse();
        case 'Quit':
          return DBusMethodSuccessResponse();
      }
      return DBusMethodErrorResponse.unknownMethod();
    }
    if (iface != playerInterface) {
      return DBusMethodErrorResponse.unknownInterface();
    }
    switch (name) {
      case 'Next':
        onNext?.call();
        return DBusMethodSuccessResponse();
      case 'Previous':
        onPrevious?.call();
        return DBusMethodSuccessResponse();
      case 'Pause':
        onPause?.call();
        return DBusMethodSuccessResponse();
      case 'Play':
        onPlay?.call();
        return DBusMethodSuccessResponse();
      case 'PlayPause':
        onTogglePlayPause?.call();
        return DBusMethodSuccessResponse();
      case 'Stop':
        if (onStop != null) {
          onStop!.call();
        } else {
          onPause?.call();
        }
        return DBusMethodSuccessResponse();
      case 'Seek':
        if (call.values.length != 1 || call.values[0] is! DBusInt64) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final offsetUs = (call.values[0] as DBusInt64).value;
        var targetUs = position.inMicroseconds + offsetUs;
        if (targetUs < 0) targetUs = 0;
        if (_duration.inMicroseconds > 0 &&
            targetUs > _duration.inMicroseconds) {
          targetUs = _duration.inMicroseconds;
        }
        final target = Duration(microseconds: targetUs);
        onSeekTo?.call(target);
        _notifySeeked(target);
        return DBusMethodSuccessResponse();
      case 'SetPosition':
        if (call.values.length != 2 ||
            call.values[0] is! DBusObjectPath ||
            call.values[1] is! DBusInt64) {
          return DBusMethodErrorResponse.invalidArgs();
        }
        final requestedTrack = (call.values[0] as DBusObjectPath).value;
        var posUs = (call.values[1] as DBusInt64).value;
        if (posUs < 0) posUs = 0;
        if (requestedTrack != _trackId) {
          // 规范：TrackId 不匹配时忽略该请求。
          return DBusMethodSuccessResponse();
        }
        final target = Duration(microseconds: posUs);
        onSeekTo?.call(target);
        _notifySeeked(target);
        return DBusMethodSuccessResponse();
      case 'OpenUri':
        return DBusMethodErrorResponse.notSupported();
    }
    return DBusMethodErrorResponse.unknownMethod();
  }

  Future<DBusMethodResponse> _getProperty(String iface, String name) async {
    if (iface == rootInterface) {
      switch (name) {
        case 'CanQuit':
          return DBusGetPropertyResponse(const DBusBoolean(false));
        case 'CanRaise':
          return DBusGetPropertyResponse(const DBusBoolean(false));
        case 'HasTrackList':
          return DBusGetPropertyResponse(const DBusBoolean(false));
        case 'Identity':
          return DBusGetPropertyResponse(const DBusString('MD3Music'));
        case 'DesktopEntry':
          return DBusGetPropertyResponse(const DBusString(desktopEntryId));
        case 'SupportedUriSchemes':
          return DBusGetPropertyResponse(DBusArray.string(const []));
        case 'SupportedMimeTypes':
          return DBusGetPropertyResponse(DBusArray.string(const []));
      }
      return DBusMethodErrorResponse.unknownProperty();
    }
    if (iface == playerInterface) {
      final value = _playerProperty(name);
      return value == null
          ? DBusMethodErrorResponse.unknownProperty()
          : DBusGetPropertyResponse(value);
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  DBusValue? _playerProperty(String name) {
    switch (name) {
      case 'PlaybackStatus':
        return DBusString(playbackStatus);
      case 'LoopStatus':
        return DBusString(_loopStatus);
      case 'Rate':
        return DBusDouble(_rate);
      case 'Shuffle':
        return DBusBoolean(_shuffle);
      case 'Metadata':
        return DBusDict.stringVariant(_metadata());
      case 'Volume':
        return DBusDouble(_volume);
      case 'Position':
        return DBusInt64(position.inMicroseconds);
      case 'MinimumRate':
        return const DBusDouble(0.25);
      case 'MaximumRate':
        return const DBusDouble(4.0);
      case 'CanGoNext':
        return const DBusBoolean(true);
      case 'CanGoPrevious':
        return const DBusBoolean(true);
      case 'CanPlay':
        return const DBusBoolean(true);
      case 'CanPause':
        return const DBusBoolean(true);
      case 'CanSeek':
        return const DBusBoolean(true);
      case 'CanControl':
        return const DBusBoolean(true);
    }
    return null;
  }

  Future<DBusMethodResponse> _setProperty(
    String iface,
    String name,
    DBusValue value,
  ) async {
    if (iface == playerInterface) {
      if (name == 'Volume' && value is DBusDouble) {
        final v = value.value.clamp(0.0, 1.0);
        _volume = v;
        onSetVolume?.call(v);
        return DBusMethodSuccessResponse();
      }
      if (name == 'LoopStatus' || name == 'Shuffle' || name == 'Rate') {
        // 暂时只读：循环/随机/倍速由应用内 UI 控制，避免状态漂移。
        return DBusMethodErrorResponse.propertyReadOnly();
      }
      if (_playerProperty(name) != null) {
        return DBusMethodErrorResponse.propertyReadOnly();
      }
      return DBusMethodErrorResponse.unknownProperty();
    }
    if (iface == rootInterface) {
      final known = [
        'CanQuit',
        'CanRaise',
        'HasTrackList',
        'Identity',
        'DesktopEntry',
        'SupportedUriSchemes',
        'SupportedMimeTypes',
      ];
      return known.contains(name)
          ? DBusMethodErrorResponse.propertyReadOnly()
          : DBusMethodErrorResponse.unknownProperty();
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  Future<DBusMethodResponse> _getAll(String iface) async {
    if (iface == rootInterface) {
      return DBusGetAllPropertiesResponse({
        'CanQuit': const DBusBoolean(false),
        'CanRaise': const DBusBoolean(false),
        'HasTrackList': const DBusBoolean(false),
        'Identity': const DBusString('MD3Music'),
        'DesktopEntry': const DBusString(desktopEntryId),
        'SupportedUriSchemes': DBusArray.string(const []),
        'SupportedMimeTypes': DBusArray.string(const []),
      });
    }
    if (iface == playerInterface) {
      const names = [
        'PlaybackStatus',
        'LoopStatus',
        'Rate',
        'Shuffle',
        'Metadata',
        'Volume',
        'Position',
        'MinimumRate',
        'MaximumRate',
        'CanGoNext',
        'CanGoPrevious',
        'CanPlay',
        'CanPause',
        'CanSeek',
        'CanControl',
      ];
      final result = <String, DBusValue>{};
      for (final n in names) {
        final v = _playerProperty(n);
        if (v != null) result[n] = v;
      }
      return DBusGetAllPropertiesResponse(result);
    }
    return DBusMethodErrorResponse.unknownInterface();
  }

  List<DBusIntrospectInterface> introspect() {
    return [
      DBusIntrospectInterface(
        rootInterface,
        methods: [
          DBusIntrospectMethod('Raise'),
          DBusIntrospectMethod('Quit'),
        ],
        properties: [
          DBusIntrospectProperty('CanQuit', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanRaise', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('HasTrackList', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('Identity', DBusSignature('s'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('DesktopEntry', DBusSignature('s'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty(
              'SupportedUriSchemes', DBusSignature('as'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty(
              'SupportedMimeTypes', DBusSignature('as'),
              access: DBusPropertyAccess.read),
        ],
      ),
      DBusIntrospectInterface(
        playerInterface,
        methods: [
          DBusIntrospectMethod('Next'),
          DBusIntrospectMethod('Previous'),
          DBusIntrospectMethod('Pause'),
          DBusIntrospectMethod('PlayPause'),
          DBusIntrospectMethod('Stop'),
          DBusIntrospectMethod('Play'),
          DBusIntrospectMethod('Seek', args: [
            DBusIntrospectArgument(DBusSignature('x'),
                DBusArgumentDirection.in_,
                name: 'Offset'),
          ]),
          DBusIntrospectMethod('SetPosition', args: [
            DBusIntrospectArgument(DBusSignature('o'),
                DBusArgumentDirection.in_,
                name: 'TrackId'),
            DBusIntrospectArgument(DBusSignature('x'),
                DBusArgumentDirection.in_,
                name: 'Position'),
          ]),
          DBusIntrospectMethod('OpenUri', args: [
            DBusIntrospectArgument(DBusSignature('s'),
                DBusArgumentDirection.in_,
                name: 'Uri'),
          ]),
        ],
        signals: [
          DBusIntrospectSignal('Seeked', args: [
            DBusIntrospectArgument(DBusSignature('x'),
                DBusArgumentDirection.out,
                name: 'Position'),
          ]),
        ],
        properties: [
          DBusIntrospectProperty('PlaybackStatus', DBusSignature('s'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('LoopStatus', DBusSignature('s'),
              access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Rate', DBusSignature('d'),
              access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Shuffle', DBusSignature('b'),
              access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Metadata', DBusSignature('a{sv}'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('Volume', DBusSignature('d'),
              access: DBusPropertyAccess.readwrite),
          DBusIntrospectProperty('Position', DBusSignature('x'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('MinimumRate', DBusSignature('d'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('MaximumRate', DBusSignature('d'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanGoNext', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanGoPrevious', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanPlay', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanPause', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanSeek', DBusSignature('b'),
              access: DBusPropertyAccess.read),
          DBusIntrospectProperty('CanControl', DBusSignature('b'),
              access: DBusPropertyAccess.read),
        ],
      ),
    ];
  }
}

class _MprisObject extends DBusObject {
  _MprisObject(this.service) : super(DBusObjectPath(MprisService.objectPath));

  final MprisService service;

  @override
  List<DBusIntrospectInterface> introspect() => service.introspect();

  @override
  Future<DBusMethodResponse> handleMethodCall(DBusMethodCall methodCall) =>
      service._handleMethod(methodCall);

  @override
  Future<DBusMethodResponse> getProperty(String interface, String name) =>
      service._getProperty(interface, name);

  @override
  Future<DBusMethodResponse> setProperty(
    String interface,
    String name,
    DBusValue value,
  ) =>
      service._setProperty(interface, name, value);

  @override
  Future<DBusMethodResponse> getAllProperties(String interface) =>
      service._getAll(interface);
}