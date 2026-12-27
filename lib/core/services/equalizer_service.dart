import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/repositories/settings_repository.dart';
import 'audio_service.dart';

/// 均衡器服务：通过 Android 原生 Equalizer API 实现音频均衡器。
///
/// 关键设计：
/// - 单例 ChangeNotifier，通过 MethodChannel 与原生 EqualizerPlugin 通信
/// - 频段数和频率由设备硬件决定（通常 5 段）
/// - 增益单位为 millibel (mB)，范围由设备决定（通常 ±1500 mB = ±15 dB）
/// - 自定义预设按 5 个频率区域定义（bass/lowmid/mid/highmid/treble），
///   应用时根据设备实际频段频率映射到最接近的区域
/// - 绑定到 just_audio 的 audio session ID，仅在播放歌曲后可用
/// - 4 秒超时保护（原生端实现）
class EqualizerService extends ChangeNotifier {
  static final EqualizerService instance = EqualizerService._();

  EqualizerService._();

  static const _channel = MethodChannel('com.kupod.musicdisk/equalizer');

  // 频率区域边界（Hz），用于将设备频段映射到预设的 5 个区域
  static const _zoneBoundaries = [250.0, 500.0, 2000.0, 6000.0];

  /// 自定义预设（dB 值，5 个区域：bass/lowmid/mid/highmid/treble）
  static const Map<String, List<double>> customPresets = {
    '正常': [0, 0, 0, 0, 0],
    '流行': [-1, 2, 4, 2, -1],
    '摇滚': [4, -1, 0, 3, 4],
    '爵士': [3, 2, -1, 1, 3],
    '古典': [4, 0, -1, 2, 4],
    '重低音': [6, 0, 0, 0, 0],
    '高音增强': [0, 0, 0, 4, 6],
    '人声': [-2, 2, 4, 3, -1],
    '电子': [4, -2, 0, 3, 5],
  };

  bool _enabled = false;
  bool _systemEffectsDisabled = false;
  bool _isBound = false;
  bool _isBinding = false;

  /// 运行期挂起（Direct PCM 模式用）：与 [setSystemEffectsDisabled] 行为一致
  /// （释放已绑定的原生 Equalizer、恢复时重新绑定），但**不写持久化** ——
  /// 挂起与否由输出模式决定，退出模式后应自动回到用户原本的均衡器配置。
  bool _suspended = false;

  int _bandCount = 0;
  int _minLevel = 0; // mB
  int _maxLevel = 0; // mB
  List<int> _centerFreqs = []; // milliHz
  List<int> _bandLevels = []; // mB
  List<String> _systemPresets = [];
  String _currentPreset = '正常';

  bool get enabled => _enabled && !_systemEffectsDisabled && !_suspended;
  bool get systemEffectsDisabled => _systemEffectsDisabled;
  bool get suspended => _suspended;
  bool get isBound => _isBound;
  bool get isBinding => _isBinding;
  int get bandCount => _bandCount;
  int get minLevel => _minLevel;
  int get maxLevel => _maxLevel;
  int get minDb => (_minLevel / 100).round();
  int get maxDb => (_maxLevel / 100).round();
  List<int> get centerFreqs => List.unmodifiable(_centerFreqs);
  List<int> get bandLevels => List.unmodifiable(_bandLevels);
  List<String> get systemPresets => List.unmodifiable(_systemPresets);
  String get currentPreset => _currentPreset;

  /// 所有可选预设名（自定义 + 系统）
  List<String> get allPresetNames => [
        ...customPresets.keys,
        ..._systemPresets.where((p) => !customPresets.containsKey(p)),
      ];

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<List<int>>? _sessionIdsSub;

  /// 已绑定原生 Equalizer 实例的 audio session ID。
  /// 主 / 辅播放器各有独立会话，每个都要挂一个实例，淡化全程两路才都走音效。
  final Set<int> _boundSessions = <int>{};

  /// 初始化：从 SharedPreferences 恢复设置。
  /// 不绑定音频会话（需等播放器就绪后调用 [tryBind]）。
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _enabled = prefs.getBool('eq_enabled') ?? false;
      _currentPreset = prefs.getString('eq_preset') ?? '正常';
      _systemEffectsDisabled =
          await SettingsRepository().getDisableSystemAudioEffects();

      // 恢复保存的频段增益（mB），实际频段数在绑定后才知道
      // 先读取已保存的值，绑定后按实际频段数应用
      _savedBandLevels = _loadSavedBandLevels(prefs);

      // 监听播放状态，播放时自动绑定
      _playingSub?.cancel();
      _playingSub = AudioService().playingStream.listen((playing) {
        if (playing && !_isBinding) {
          tryBind();
        }
      });

      // 会话集合变化：辅播放器首次创建（crossfade 预加载时）会多出一个会话，
      // 播放器平台重新激活会换掉旧 id —— 新增的要绑，消失的要释放。
      _sessionIdsSub?.cancel();
      _sessionIdsSub =
          AudioService().androidAudioSessionIdsStream.listen((ids) {
        _releaseVanishedSessions(ids);
        if (_boundSessions.isNotEmpty && !_isBinding) tryBind();
      });

      notifyListeners();
    } catch (e) {
      debugPrint('EqualizerService init error: $e');
    }
  }

  /// 释放已经不存在的会话上的实例，避免残留 native 音效。
  void _releaseVanishedSessions(List<int> currentIds) {
    final gone = _boundSessions.where((id) => !currentIds.contains(id)).toList();
    for (final id in gone) {
      _boundSessions.remove(id);
      try {
        _channel.invokeMethod('release', {'audioSessionId': id});
      } catch (_) {}
    }
    if (gone.isNotEmpty) {
      _isBound = _boundSessions.isNotEmpty;
      notifyListeners();
    }
  }

  List<int> _savedBandLevels = [];

  List<int> _loadSavedBandLevels(SharedPreferences prefs) {
    final levels = <int>[];
    for (int i = 0; i < 16; i++) {
      final val = prefs.getInt('eq_band_level_$i');
      if (val != null) {
        levels.add(val);
      } else {
        break;
      }
    }
    return levels;
  }

  /// 为当前所有已就绪的 audio session 各绑定一个原生 Equalizer 实例。
  /// 返回 true 表示至少有一个会话已绑定。
  Future<bool> tryBind() async {
    if (kIsWeb) return false;
    if (_systemEffectsDisabled || _suspended) return false;
    if (_isBinding) return _isBound;
    if (!Platform.isAndroid && !Platform.isWindows) return false;

    // Windows 没有 audio session ID：整条链只有一张图，绑定一次即可。
    if (Platform.isWindows) {
      if (_isBound) return true;
      _isBinding = true;
      try {
        final info = await _channel.invokeMapMethod<String, dynamic>(
          'init', {'audioSessionId': 0});
        if (info != null) {
          _bandCount = (info['bandCount'] as num?)?.toInt() ?? 4;
          _minLevel = (info['minLevel'] as num?)?.toInt() ?? -1800;
          _maxLevel = (info['maxLevel'] as num?)?.toInt() ?? 1800;
          _centerFreqs = (info['centerFreqs'] as List?)
                  ?.map((e) => (e as num).toInt()).toList() ?? [];
          _bandLevels = (info['bandLevels'] as List?)
                  ?.map((e) => (e as num).toInt()).toList() ??
              List.filled(_bandCount, 0);
          _isBound = true;
        }
      } catch (e) {
        debugPrint('EqualizerService Windows bind error: $e');
      } finally {
        _isBinding = false;
        notifyListeners();
      }
      return _isBound;
    }

    final pending = AudioService()
        .androidAudioSessionIds
        .where((id) => !_boundSessions.contains(id))
        .toList();
    if (pending.isEmpty) return _isBound;

    _isBinding = true;
    notifyListeners();

    for (final sessionId in pending) {
      await _bindSession(sessionId);
    }

    _isBinding = false;
    notifyListeners();
    return _isBound;
  }

  /// 绑定单个会话。第一个成功绑定的会话负责读回频段信息、预设表并应用已保存设置；
  /// 之后加入的会话由原生侧照镜像自动初始化（见 EqualizerPlugin.applyMirroredState）。
  Future<bool> _bindSession(int audioSessionId) async {
    if (_systemEffectsDisabled || _suspended) return false;
    final isFirst = _boundSessions.isEmpty;
    try {
      final result = await _channel.invokeMethod<Map>('init', {
        'audioSessionId': audioSessionId,
      });
      if (result == null) return false;
      if (_systemEffectsDisabled || _suspended) {
        try {
          await _channel.invokeMethod('release', {'audioSessionId': audioSessionId});
        } catch (_) {}
        return false;
      }
      _boundSessions.add(audioSessionId);
      _isBound = true;

      if (!isFirst) return true;

      _bandCount = result['bandCount'] as int? ?? 0;
      _minLevel = result['minLevel'] as int? ?? 0;
      _maxLevel = result['maxLevel'] as int? ?? 0;
      _centerFreqs = (result['centerFreqs'] as List?)?.cast<int>() ?? [];
      // 本次執行期間調過的頻段優先於啟動時讀到的舊值。
      if (_bandLevels.isNotEmpty) _savedBandLevels = _bandLevels;
      _bandLevels = List.filled(_bandCount, 0);

      // 获取系统预设
      try {
        final presets = await _channel.invokeMethod<List>('getPresets');
        _systemPresets = presets?.cast<String>() ?? [];
      } catch (_) {
        _systemPresets = [];
      }

      // 应用已保存的设置
      if (_enabled) {
        await _channel.invokeMethod('setEnabled', {'enabled': true});
      }

      // 应用预设或保存的频段
      if (!customPresets.containsKey(_currentPreset) &&
          _savedBandLevels.isNotEmpty) {
        // 恢复用户自定义（或系统预设）的频段增益
        for (int i = 0; i < _bandCount && i < _savedBandLevels.length; i++) {
          final level = _savedBandLevels[i].clamp(_minLevel, _maxLevel);
          _bandLevels[i] = level;
          if (_enabled) {
            await _channel.invokeMethod('setBandLevel', {
              'band': i,
              'level': level,
            });
          }
        }
      } else if (customPresets.containsKey(_currentPreset)) {
        await _applyCustomPreset(_currentPreset);
      }
      return true;
    } on PlatformException catch (e) {
      debugPrint('Equalizer bind failed on session $audioSessionId: '
          '${e.code} - ${e.message}');
      return false;
    } catch (e) {
      debugPrint('Equalizer bind error on session $audioSessionId: $e');
      return false;
    }
  }

  /// 解绑（释放全部原生 Equalizer 实例）
  Future<void> unbind() async {
    if (!_isBound) return;
    try {
      await _channel.invokeMethod('release');
    } catch (_) {}
    _boundSessions.clear();
    _isBound = false;
    _bandCount = 0;
    if (_bandLevels.isNotEmpty) _savedBandLevels = _bandLevels;
    _bandLevels = [];
    _centerFreqs = [];
    _systemPresets = [];
    notifyListeners();
  }

  /// 设置均衡器开关
  Future<void> setEnabled(bool value) async {
    _enabled = value;
    if (_isBound) {
      try {
        // 關閉期間選好的頻段只存在 Dart 端，打開前要先送出，否則聲音沒有變化。
        if (value) {
          for (var i = 0; i < _bandLevels.length; i++) {
            await _channel.invokeMethod('setBandLevel', {
              'band': i,
              'level': _bandLevels[i],
            });
          }
        }
        await _channel.invokeMethod('setEnabled', {'enabled': value});
      } catch (e) {
        debugPrint('Equalizer setEnabled error: $e');
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('eq_enabled', value);
    notifyListeners();
  }

  /// 禁用/恢复本应用挂载的 Android 系统音效链。
  ///
  /// 该开关不改变均衡器本身的用户配置；禁用期间只释放已绑定的原生
  /// Equalizer，恢复后会重新绑定当前播放会话并应用原配置。
  Future<void> setSystemEffectsDisabled(bool value) async {
    if (_systemEffectsDisabled == value) return;
    _systemEffectsDisabled = value;
    if (value) {
      await unbind();
    } else {
      await tryBind();
    }
    await SettingsRepository().setDisableSystemAudioEffects(value);
    notifyListeners();
  }

  /// 运行期挂起/恢复原生 Equalizer（Direct PCM 模式用，**不写持久化**）。
  ///
  /// 挂起期间：已绑定的原生实例全部释放（bit-perfect 要求会话上没有音频效果），
  /// 且 [tryBind] 不再新建绑定；恢复后若正在播放则重新绑定并应用原配置。
  Future<void> setSuspended(bool value) async {
    if (_suspended == value) return;
    _suspended = value;
    if (value) {
      await unbind();
    } else {
      await tryBind();
    }
    notifyListeners();
  }

  /// 设置指定频段增益（mB）。
  /// notifyListeners 在 async 操作前同步调用，确保滑块拖动时 UI 即时响应。
  Future<void> setBandLevel(int band, int levelMb) async {
    if (band < 0 || band >= _bandCount) return;
    final clamped = levelMb.clamp(_minLevel, _maxLevel);
    _bandLevels[band] = clamped;
    _currentPreset = '自定义';
    notifyListeners();

    // 原生调用 + 持久化（异步，不阻塞 UI）
    if (_isBound && _enabled) {
      try {
        await _channel.invokeMethod('setBandLevel', {
          'band': band,
          'level': clamped,
        });
      } catch (e) {
        debugPrint('Equalizer setBandLevel error: $e');
      }
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('eq_band_level_$band', clamped);
    await prefs.setString('eq_preset', '自定义');
  }

  /// 应用预设
  Future<void> applyPreset(String name) async {
    _currentPreset = name;

    if (customPresets.containsKey(name)) {
      await _applyCustomPreset(name);
    } else if (_systemPresets.contains(name)) {
      // 系统预设
      final index = _systemPresets.indexOf(name);
      if (_isBound) {
        try {
          await _channel.invokeMethod('usePreset', {'preset': index});
          // 读取应用后的频段值
          final info = await _channel.invokeMethod<Map>('getBandInfo');
          if (info != null) {
            _bandLevels = (info['bandLevels'] as List?)?.cast<int>() ??
                List.filled(_bandCount, 0);
          }
        } catch (e) {
          debugPrint('Equalizer usePreset error: $e');
        }
      }
    }

    // 持久化
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('eq_preset', name);
    // 保存当前频段值
    for (int i = 0; i < _bandLevels.length; i++) {
      await prefs.setInt('eq_band_level_$i', _bandLevels[i]);
    }
    notifyListeners();
  }

  /// 将自定义预设（5 区域 dB 值）映射到设备实际频段并应用
  Future<void> _applyCustomPreset(String name) async {
    final presetDb = customPresets[name]!;
    if (_bandCount == 0) return;

    for (int i = 0; i < _bandCount; i++) {
      final zoneIndex = _freqToZoneIndex(_centerFreqs[i]);
      final db = presetDb[zoneIndex];
      final levelMb = (db * 100).round().clamp(_minLevel, _maxLevel);
      _bandLevels[i] = levelMb;

      if (_isBound && _enabled) {
        try {
          await _channel.invokeMethod('setBandLevel', {
            'band': i,
            'level': levelMb,
          });
        } catch (e) {
          debugPrint('Equalizer setBandLevel error: $e');
        }
      }
    }
  }

  /// 将频率（milliHz）映射到 5 个区域索引（0-4）
  int _freqToZoneIndex(int milliHz) {
    final hz = milliHz / 1000.0;
    for (int i = 0; i < _zoneBoundaries.length; i++) {
      if (hz < _zoneBoundaries[i]) return i;
    }
    return _zoneBoundaries.length; // treble
  }

  /// 重置所有频段为 0 dB
  Future<void> reset() async {
    for (int i = 0; i < _bandCount; i++) {
      _bandLevels[i] = 0;
      if (_isBound && _enabled) {
        try {
          await _channel.invokeMethod('setBandLevel', {
            'band': i,
            'level': 0,
          });
        } catch (e) {
          debugPrint('Equalizer reset band error: $e');
        }
      }
    }
    _currentPreset = '正常';

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('eq_preset', '正常');
    for (int i = 0; i < _bandLevels.length; i++) {
      await prefs.setInt('eq_band_level_$i', 0);
    }
    notifyListeners();
  }

  /// 格式化频率显示：60000 mHz → "60Hz", 1000000 mHz → "1k", 14000000 mHz → "14k"
  static String formatFreq(int milliHz) {
    final hz = milliHz / 1000.0;
    if (hz >= 1000) {
      final khz = hz / 1000.0;
      return khz == khz.roundToDouble()
          ? '${khz.round()}k'
          : '${khz.toStringAsFixed(1)}k';
    }
    return '${hz.round()}Hz';
  }

  /// 将 mB 转换为 dB 显示值
  static double mbToDb(int mb) => mb / 100.0;

  /// 将 dB 转换为 mB
  static int dbToMb(double db) => (db * 100).round();

  @override
  void dispose() {
    _playingSub?.cancel();
    _sessionIdsSub?.cancel();
    super.dispose();
  }
}
