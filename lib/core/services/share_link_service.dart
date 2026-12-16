import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/models/song.dart';
import 'song_share_link.dart';

/// 最新收到的歌曲分享（来自 Android 深链或剪贴板检测）。
///
/// 由 [ShareLinkService] 写入；`_MainLayout` 监听后弹确认框，确认才拉详情起播。
final ValueNotifier<SongShareTarget?> sharedSongLink =
    ValueNotifier<SongShareTarget?>(null);

/// 歌曲分享服务：分享（系统分享面板）+ 接收（Android 深链 / 剪贴板）。
///
/// 接收走原生 ShareLinkBridge 的「推送 onShareLink + 拉取 takePendingShareLink」
/// 双通道（与 external_media 同一套已验证模式），本服务汇聚为 [sharedSongLink]。
class ShareLinkService {
  ShareLinkService._();

  static final ShareLinkService instance = ShareLinkService._();

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/share_link',
  );

  /// 推送与拉取把同一次 intent 送达两遍时的去重窗口。
  static const int _dedupeWindowMs = 5000;

  bool _started = false;

  /// 统一去重：同一链接在窗口内只派发一次（推送/拉取/剪贴板共用，避免
  /// 「点深链进应用」同时又被剪贴板检测命中时弹两次确认框）。
  String? _lastEmittedKey;
  int _lastEmittedAtMs = 0;

  /// 剪贴板去重：记住上次已经提示过的链接（剪贴板没变就不再弹）。
  String? _lastClipboardKey;

  /// 首帧后调用：注册原生推送回调，并主动拉取一次冷启动期间积压的分享链接。
  Future<void> start() async {
    if (_started || kIsWeb || !Platform.isAndroid) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onShareLink') {
        _dispatchFromNative(call.arguments as String?);
      }
      return null;
    });
    try {
      final pending = await _channel.invokeMethod<String>(
        'takePendingShareLink',
      );
      if (pending != null && pending.isNotEmpty) {
        _dispatchFromNative(pending);
      }
    } catch (e) {
      debugPrint('[ShareLink] takePendingShareLink 失败: $e');
    }
  }

  void _emit(SongShareTarget target) {
    final key = buildSongShareUri(target);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (key == _lastEmittedKey && now - _lastEmittedAtMs < _dedupeWindowMs) {
      return;
    }
    _lastEmittedKey = key;
    _lastEmittedAtMs = now;
    sharedSongLink.value = target;
  }

  void _dispatchFromNative(String? rawUri) {
    if (rawUri == null || rawUri.isEmpty) return;
    final target = parseSongShareLink(rawUri);
    if (target == null) return;
    // 这条链接已经从深链进入过：剪贴板里还留着同一条时不再重复提示
    _lastClipboardKey = buildSongShareUri(target);
    _emit(target);
  }

  /// 应用回到前台时检查剪贴板里是否有歌曲分享链接（模仿 EchoMusic 的剪贴板提示）。
  ///
  /// Android 10+ 只允许**当前有焦点**的应用读剪贴板，`resumed` 时调用正好满足；
  /// 读不到/无权限都静默忽略。同一段剪贴板内容只提示一次，粘贴新链接才会再弹。
  Future<void> checkClipboard() async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text == null || text.trim().isEmpty) return;
      final target = parseSongShareLink(text);
      if (target == null) {
        // 剪贴板已经不是分享链接：允许下次再提示同一个链接
        _lastClipboardKey = null;
        return;
      }
      final key = buildSongShareUri(target);
      if (key == _lastClipboardKey) return;
      _lastClipboardKey = key;
      _emit(target);
    } catch (e) {
      debugPrint('[ShareLink] 读取剪贴板失败: $e');
    }
  }

  /// 经系统分享面板分享一首在线歌曲（文案 + `md3music://song/<hash>` 深链）。
  ///
  /// [sharer] 为分享文案的署名，调用方传当前登录用户的昵称；未登录/无昵称时
  /// 传 null，回退为 `MD3Music`。
  ///
  /// 返回 false 表示该曲目没有可分享的 hash（本地歌曲等），调用方负责提示。
  Future<bool> shareSong(Song song, {String? sharer}) async {
    final target = songShareTargetFromSong(song);
    if (target == null) return false;
    await SharePlus.instance.share(
      ShareParams(
        text: buildSongShareText(target, sharer: sharer ?? 'MD3Music'),
        subject: '分享歌曲：${target.displayTitle}',
      ),
    );
    return true;
  }
}
