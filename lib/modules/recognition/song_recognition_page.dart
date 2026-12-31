import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/platform_capabilities.dart';
import '../../core/services/windows_audio_input_device_service.dart';
import '../../core/services/windows_system_audio_capture_service.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/motion_constants.dart';
import '../../core/utils/app_toast.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../player/secondary_mini_player.dart';
import 'floating_recognition_service.dart';
import 'recognition_utils.dart';
import '../../widgets/scroll_aware_app_bar.dart';

class SongRecognitionPage extends StatefulWidget {
  const SongRecognitionPage({super.key});

  @override
  State<SongRecognitionPage> createState() => _SongRecognitionPageState();
}

class _SongRecognitionPageState extends State<SongRecognitionPage> {
  final AudioRecorder _recorder = AudioRecorder();
  bool _isRecording = false;
  bool _isRecognizing = false;
  bool _isLooping = false;
  int _attemptCount = 0;
  String? _error;
  Map<String, dynamic>? _result;

  /// Windows 端枚举到的录音端点；未加载时为空（只显示「跟随系统默认」）。
  final List<WindowsAudioInputDevice> _inputDevices =
      <WindowsAudioInputDevice>[];

  /// 当前选中的录音端点；null = 跟随系统默认。
  WindowsAudioInputDevice? _selectedInputDevice;

  /// 当前音源（Windows 可切「麦克风 / 系统声音」，其它平台恒为麦克风）。
  RecognitionAudioSource _source = RecognitionAudioSource.microphone;

  /// 麦克风下拉条目。**稳定实例**，只在设备列表或选中项变化时整体重建
  /// （M3EDropdownMenu 以列表同一性判断是否 setItems）。
  List<M3EDropdownItem<String>> _inputDeviceItems =
      _buildInputDeviceItems(const <WindowsAudioInputDevice>[], null);

  /// 主按钮与外圈进度环尺寸（参考 Mornye `_MicrophoneButton`：环比按钮大一圈，
  /// 光环最大 140×1.3=182 不会溢出 192 的环）。
  static const double _micButtonSize = 140;
  static const double _micRingSize = 192;

  /// 聆听秒表：只在真正录音的 8s 段内计时（进度环 = 已听 / 56s）。
  final Stopwatch _listenWatch = Stopwatch();

  /// 已聆听时长（4fps Timer 步进）：只驱动进度环与「正在聆听 Xs / 56s」文案，
  /// 不触发整页 setState（渲染性能 §10.2 / §10.4 第 2 条）。
  final ValueNotifier<Duration> _elapsed = ValueNotifier<Duration>(Duration.zero);

  /// 输入电平 0..1（record 振幅流 dBFS 归一化）：只驱动聆听光环缩放。
  final ValueNotifier<double> _level = ValueNotifier<double>(0.0);

  /// 进度环 4fps 步进定时器（仅聆听中运行，停录即停表置空）。
  Timer? _elapsedTimer;

  /// record 振幅流订阅（懒订阅：仅录音开始后建立，停录/离开取消，
  /// 避免 record 内部的振幅轮询 Timer 在空闲时一直空转）。
  StreamSubscription<Amplitude>? _amplitudeSub;

  /// 录音采样率（44100Hz，安卓原生支持率）
  static const int _recordSampleRate = 44100;
  /// 目标采样率（酷狗指纹接口要求 8000Hz）
  static const int _targetSampleRate = 8000;
  /// 每段录制时长（秒）
  static const int _segmentDuration = 8;
  /// 最大总录制时长（秒），56s = 7 轮（每轮 8s）
  static const int _maxTotalDuration = 56;

  @override
  void initState() {
    super.initState();
    // 监听悬浮窗识曲状态变化（开启/关闭）刷新入口按钮
    FloatingRecognitionService.instance.addListener(_onFloatingRecognitionChanged);
    if (isWindowsDesktop) {
      unawaited(_refreshInputDevices());
      unawaited(_restoreAudioSource());
    }
  }

  Future<void> _restoreAudioSource() async {
    final source = await loadRecognitionAudioSource();
    if (!mounted) return;
    setState(() => _source = source);
  }

  /// 系统声音内录只在 Windows 成立（WASAPI 设备环回）。
  bool get _usesSystemAudio =>
      isWindowsDesktop && _source == RecognitionAudioSource.system;

  /// 拉取持久化选择 + 当前设备列表；保存的设备已失效时静默回落系统默认。
  Future<void> _refreshInputDevices() async {
    final selectedId = await WindowsAudioInputDeviceService.selectedDeviceId();
    final devices = await WindowsAudioInputDeviceService.listDevices();
    if (!mounted) return;
    setState(() {
      _inputDevices
        ..clear()
        ..addAll(devices);
      _selectedInputDevice = resolveInputDevice(devices, selectedId);
      _rebuildInputDeviceItems();
    });
  }

  /// 生成下拉条目：首项是「跟随系统默认」（值为空串）。
  static List<M3EDropdownItem<String>> _buildInputDeviceItems(
    List<WindowsAudioInputDevice> devices,
    WindowsAudioInputDevice? selected,
  ) {
    final selectedId = selected?.id ?? '';
    return [
      M3EDropdownItem(
        label: '跟随系统默认',
        value: '',
        selected: selectedId.isEmpty,
      ),
      for (final device in devices)
        M3EDropdownItem(
          label: device.isSystemDefault
              ? '${device.name}（系统默认）'
              : device.name,
          value: device.id,
          selected: device.id == selectedId,
        ),
    ];
  }

  void _rebuildInputDeviceItems() {
    _inputDeviceItems =
        _buildInputDeviceItems(_inputDevices, _selectedInputDevice);
  }

  void _onFloatingRecognitionChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    FloatingRecognitionService.instance.removeListener(_onFloatingRecognitionChanged);
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _amplitudeSub?.cancel();
    _amplitudeSub = null;
    _elapsed.dispose();
    _level.dispose();
    _recorder.dispose();
    super.dispose();
  }

  /// 聆听计时起动（进入 8s 录音段时）：秒表续走 + 4fps 步进定时器。
  ///
  /// 进度环与「正在聆听 Xs / 56s」文案只在聆听中需要，按 §10.4 第 7 条：
  /// Timer 停录即 cancel 并置空，dispose 兜底；不走 Ticker（§10.1）。
  void _resumeListeningClock() {
    _listenWatch.start();
    _elapsedTimer ??= Timer.periodic(const Duration(milliseconds: 250), (_) {
      _elapsed.value = _listenWatch.elapsed;
    });
  }

  /// 聆听计时收口（录音段结束）：停秒表 + 停表，并把最终值落一次。
  void _pauseListeningClock() {
    _listenWatch.stop();
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _elapsed.value = _listenWatch.elapsed;
  }

  /// 懒订阅 record 振幅流（100ms 一档）：仅录音开始后建立。
  void _ensureAmplitudeSubscription() {
    _amplitudeSub ??= _recorder
        .onAmplitudeChanged(const Duration(milliseconds: 100))
        .listen(_onAmplitude, onError: (Object _) {});
  }

  /// dBFS 振幅（-160 静音 ~ 0 满幅）→ 0..1 电平，-60dB 以下视为静音
  /// （与 Mornye `pcmLevel` 同一口径）。
  void _onAmplitude(Amplitude amplitude) {
    if (!_isRecording) return;
    final double db = amplitude.current;
    if (db.isNaN || db.isInfinite) return;
    final double level = ((db + 60) / 60).clamp(0.0, 1.0);
    // 0.02 的抖动不刷新，避免安静环境下的无意义重建。
    if ((level - _level.value).abs() < 0.02) return;
    _level.value = level;
  }

  Future<void> _toggleRecording() async {
    if (_isLooping) {
      await _stopLoop();
    } else {
      await _startRecognitionLoop();
    }
  }

  Future<void> _startRecognitionLoop() async {
    // Windows 不走 Android 那套：record_windows 的 hasPermission 恒为 true，
    // 真正的授权失败在 start() 时以 PlatformException（0x80070005）抛回，
    // 由 describeRecordingStartError 翻成隐私设置指引。
    if (!isWindowsDesktop && !await _ensureMicPermission()) return;

    setState(() {
      _error = null;
      _result = null;
      _isLooping = true;
      _attemptCount = 0;
    });
    // 新一轮识曲：聆听计时与电平从零开始（进度环 0，光环收起）。
    _listenWatch
      ..stop()
      ..reset();
    _elapsed.value = Duration.zero;
    _level.value = 0;

    // 切换音频会话为录音模式（Android/iOS 概念，Windows 无对应实现）
    if (!isWindowsDesktop) {
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration(
          avAudioSessionCategory: AVAudioSessionCategory.playAndRecord,
          avAudioSessionMode: AVAudioSessionMode.defaultMode,
          androidAudioAttributes: AndroidAudioAttributes(
            contentType: AndroidAudioContentType.music,
            usage: AndroidAudioUsage.media,
          ),
          androidWillPauseWhenDucked: false,
        ));
      } catch (_) {}
    }

    await _recordAndRecognizeSegment();
  }

  /// Android 侧麦克风权限：先问 record，再走 permission_handler 兜底。
  Future<bool> _ensureMicPermission() async {
    if (await _recorder.hasPermission()) return true;
    try {
      final status = await Permission.microphone.request();
      if (status.isGranted) return true;
    } catch (_) {}
    if (mounted) setState(() => _error = '需要麦克风权限才能使用听歌识曲');
    return false;
  }

  Future<void> _recordAndRecognizeSegment() async {
    if (!_isLooping) return;

    final elapsed = _attemptCount * _segmentDuration;
    if (elapsed >= _maxTotalDuration) {
      await _stopLoop();
      if (_result == null && _error == null) {
        setState(() => _error = _usesSystemAudio
            ? '未识别出系统声音：请确认有音乐正在播放（DRM 保护音轨与独占模式播放无法内录）'
            : '未能识别出歌曲，请换个环境重试');
      }
      return;
    }

    _attemptCount++;
    print('[SongRecognition] === 第 $_attemptCount 轮，已用 ${elapsed}s / ${_maxTotalDuration}s ===');

    if (_usesSystemAudio) {
      await _systemAudioSegment();
      return;
    }

    final dir = await getTemporaryDirectory();
    final filePath = '${dir.path}/recording_${DateTime.now().millisecondsSinceEpoch}.wav';
    if (!await _startRecorder(filePath)) return;
    _ensureAmplitudeSubscription();

    setState(() {
      _isRecording = true;
      _isRecognizing = false;
      _error = null;
    });
    _resumeListeningClock();

    await Future.delayed(const Duration(seconds: _segmentDuration));

    if (!_isLooping) return;

    String? path;
    try {
      path = await _recorder.stop();
    } catch (e) {
      print('[SongRecognition] stop recorder error: $e');
    }

    _pauseListeningClock();
    _level.value = 0;
    setState(() {
      _isRecording = false;
      _isRecognizing = true;
    });

    if (path == null || path.isEmpty) {
      await _recordAndRecognizeSegment();
      return;
    }

    final recognized = await _processAndRecognize(path);

    if (!_isLooping) return;

    if (recognized) {
      await _stopLoop();
    } else {
      await _recordAndRecognizeSegment();
    }
  }

  /// 启动录音。Android 保持 unprocessed → mic 的两级回退；
  /// Windows 按 [kWindowsCaptureFormats] 逐个试设备原生格式
  /// （MediaFoundation 不做重采样，不支持请求格式时 start 直接抛异常）。
  Future<bool> _startRecorder(String filePath) async {
    if (!isWindowsDesktop) {
      try {
        await _recorder.start(
          RecordConfig(
            encoder: AudioEncoder.wav,
            sampleRate: _recordSampleRate,
            numChannels: 1,
            autoGain: false,
            echoCancel: false,
            noiseSuppress: false,
            androidConfig: const AndroidRecordConfig(
              // 使用 unprocessed 源获取原始麦克风信号，不经过系统降噪/增益处理
              audioSource: AndroidAudioSource.unprocessed,
              audioManagerMode: AudioManagerMode.modeNormal,
            ),
          ),
          path: filePath,
        );
        return true;
      } catch (_) {
        // unprocessed 可能在部分设备不支持，回退到 mic
        try {
          await _recorder.start(
            RecordConfig(
              encoder: AudioEncoder.wav,
              sampleRate: _recordSampleRate,
              numChannels: 1,
              autoGain: false,
              echoCancel: false,
              noiseSuppress: false,
              androidConfig: const AndroidRecordConfig(
                audioSource: AndroidAudioSource.mic,
                audioManagerMode: AudioManagerMode.modeNormal,
              ),
            ),
            path: filePath,
          );
          return true;
        } catch (e) {
          if (mounted) {
            setState(() {
              _isLooping = false;
              _error = '录音启动失败: $e';
            });
          }
          return false;
        }
      }
    }

    Object? lastError;
    final selected = _selectedInputDevice;
    for (final format in kWindowsCaptureFormats) {
      try {
        await _recorder.start(
          RecordConfig(
            encoder: AudioEncoder.wav,
            sampleRate: format.sampleRate,
            numChannels: format.channels,
            autoGain: false,
            echoCancel: false,
            noiseSuppress: false,
            device: selected == null
                ? null
                : InputDevice(id: selected.id, label: selected.name),
          ),
          path: filePath,
        );
        print('[SongRecognition] windows capture '
            '${format.sampleRate}Hz/${format.channels}ch '
            'device=${selected?.name ?? 'system-default'}');
        return true;
      } catch (e) {
        lastError = e;
      }
    }

    if (mounted) {
      setState(() {
        _isLooping = false;
        _error = describeRecordingStartError(lastError, windows: true);
      });
    }
    return false;
  }

  /// 系统声音的一轮：内录 8s → 直接送指纹（无文件、无 WAV 头）。
  Future<void> _systemAudioSegment() async {
    if (!await WindowsSystemAudioCaptureService.start()) {
      if (mounted) {
        setState(() {
          _isLooping = false;
          _error = '无法开始内录：未找到默认播放设备；'
              'DRM 保护音轨或独占模式播放同样无法采集';
        });
      }
      return;
    }

    setState(() {
      _isRecording = true;
      _isRecognizing = false;
      _error = null;
    });
    _resumeListeningClock();

    await Future.delayed(const Duration(seconds: _segmentDuration));

    final segment = await WindowsSystemAudioCaptureService.stop();
    _pauseListeningClock();

    if (!_isLooping) return;

    setState(() {
      _isRecording = false;
      _isRecognizing = true;
    });

    if (segment == null) {
      await _recordAndRecognizeSegment();
      return;
    }

    final recognized = await _recognizeBytes(
      segment.pcm,
      fallbackSampleRate: segment.sampleRate,
    );

    if (!_isLooping) return;

    if (recognized) {
      await _stopLoop();
    } else {
      await _recordAndRecognizeSegment();
    }
  }

  Future<bool> _processAndRecognize(String path) async {
    try {
      final file = File(path);
      final exists = await file.exists();
      if (!exists) return false;

      final fileBytes = await file.readAsBytes();
      await file.delete().catchError((_) {});

      if (fileBytes.isEmpty) return false;

      return await _recognizeBytes(
        fileBytes,
        fallbackSampleRate: _recordSampleRate,
        isWavContainer: true,
      );
    } catch (e) {
      print('[SongRecognition] 识别出错: $e');
      return false;
    }
  }

  /// 把一段音频（WAV 容器或裸 PCM16 单声道）交给指纹链路。
  ///
  /// - [fallbackSampleRate]：读不到 WAV 头时（裸 PCM）用的采样率；
  /// - [isWavContainer]：true 才尝试解析 WAV 头拿真实采样率/声道数
  ///   （Windows 录音生效格式由设备决定，只有文件头能确认）。
  Future<bool> _recognizeBytes(
    Uint8List bytes, {
    required int fallbackSampleRate,
    bool isWavContainer = false,
  }) async {
    try {
      final wavInfo = isWavContainer ? parseWavInfo(bytes) : null;
      final fromHz = wavInfo?.sampleRate ?? fallbackSampleRate;

      // 优先用本地 Rust 服务器做 PCM 前处理（WAV 解析 + 降采样 + 增益归一化），
      // 全程网络 IO + Rust 计算，不占用 UI isolate；服务器不可用时降级回 Dart 实现。
      final rustResult = await processPcmWithRust(
        input: bytes,
        fromHz: fromHz,
        toHz: _targetSampleRate,
      );
      Uint8List pcmData;
      int maxAmplitude;
      if (rustResult != null) {
        pcmData = rustResult.pcm;
        maxAmplitude = rustResult.maxAmplitude;
        print('[SongRecognition] rust pcm: len=${pcmData.length} (${_targetSampleRate}Hz) maxAmp=$maxAmplitude');
      } else {
        // 降级：Dart 实现（原逻辑）
        var rawPcm = isWavContainer ? _extractPcmFromWav(bytes) : bytes;
        final channels = wavInfo?.channels ?? 1;
        if (channels > 1) rawPcm = downmixToMono(rawPcm, channels);
        print('[SongRecognition] bytes=${bytes.length}, '
            'rawPcm=${rawPcm.length} (${fromHz}Hz/${channels}ch)');
        pcmData = downsamplePcm(rawPcm, fromHz, _targetSampleRate);
        print('[SongRecognition] dart pcm fallback: ${pcmData.length} bytes (${_targetSampleRate}Hz)');
        maxAmplitude = computeMaxAmplitude(pcmData);
        if (maxAmplitude >= kSilenceAmplitudeThreshold) {
          pcmData = normalizeGain(pcmData, maxAmplitude);
        }
      }

      // 检查音量（静音段跳过）
      print('[SongRecognition] maxAmplitude=$maxAmplitude');
      if (maxAmplitude < kSilenceAmplitudeThreshold) {
        print('[SongRecognition] 本段为静音，跳过');
        return false;
      }

      final api = KugouApiClient();
      final response = await api.audioMatch(pcmData);

      if (!mounted || !_isLooping) return false;

      print('[SongRecognition] 第 $_attemptCount 轮响应: $response');

      if (response != null && hasSongData(response)) {
        setState(() {
          _result = response;
          _isRecognizing = false;
        });
        return true;
      }
      return false;
    } catch (e) {
      print('[SongRecognition] 识别出错: $e');
      return false;
    }
  }

  Future<void> _stopLoop() async {
    _isLooping = false;
    _pauseListeningClock();
    _level.value = 0;
    _amplitudeSub?.cancel();
    _amplitudeSub = null;

    try {
      await _recorder.stop();
    } catch (_) {}

    // 麦克风走 record.stop()，内录必须单独收口：不停采集线程会一直跑到
    // maxDurationMs 上限，用户点了停止却还在采。
    if (_usesSystemAudio) {
      try {
        await WindowsSystemAudioCaptureService.stop();
      } catch (_) {}
    }

    if (!isWindowsDesktop) {
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration.music());
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _isRecording = false;
        if (_result == null) {
          _isRecognizing = false;
          if (_error == null) {
            _error = '已停止识别';
          }
        } else {
          _isRecognizing = false;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // 悬浮窗运行中时同步最新主题色（跟随设置页莫奈/动态取色）
    if (FloatingRecognitionService.instance.isActive) {
      FloatingRecognitionService.instance
          .pushThemeColors(Theme.of(context).colorScheme);
    }
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    // 液态玻璃：顶栏浮在内容之上 + alpha 渐变遮罩；开关翻转时重建同帧换型。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        return Scaffold(
          extendBodyBehindAppBar:
              !kTvBuild && (glass || frostAppBarFloats(context)),
          // 与听书页同款 ScrollAwareAppBar（遮罩无断层，返回键自动玻璃化）。
          appBar: kTvBuild ? null : ScrollAwareAppBar(
            title: '听歌识曲',
            opaque: true,
          ),
          // 悬浮播放器宿主统一承载：二级形态渲染悬浮条，一级 Tab 形态自动退化
          // 交由主脚手架底部常驻 MiniPlayer（复用 isSecondaryRoutePage 路由栈判据）
          body: SecondaryMiniPlayerHost(
            child: _buildRecognitionBody(colorScheme, textTheme),
          ),
        );
      },
    );
  }

  Widget _buildRecognitionBody(ColorScheme colorScheme, TextTheme textTheme) {
    return Column(
        children: [
          // 与听书页同口径：内容紧贴栏底，遮罩平滑渐隐无断层。
          SizedBox(height: glassTopContentInsetWithMask(context)),
          // 悬浮窗识曲依赖 Android 悬浮窗权限 + MediaProjection，桌面端不出现
          if (supportsFloatingSongRecognition)
            _buildFloatingEntry(colorScheme, textTheme),
          if (isWindowsDesktop) _buildAudioSourceSelector(),
          // 设备选择只对麦克风有意义；内录固定跟随默认播放设备
          if (isWindowsDesktop && !_usesSystemAudio)
            _buildInputDeviceSelector(),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight - 48,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        const SizedBox(height: 32),
                        _buildPulseCircle(colorScheme),
                        const SizedBox(height: 32),
                        _buildStatusText(textTheme, colorScheme),
                        const SizedBox(height: 32),
                        // 结果 / 错误卡片：淡入 + 轻微上浮（参考 Mornye 阶段切换）
                        _revealCard(
                          _result != null
                              ? KeyedSubtree(
                                  key: const ValueKey<String>('recognition-result'),
                                  child: _buildResult(colorScheme, textTheme),
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey<String>('recognition-result-empty'),
                                ),
                        ),
                        _revealCard(
                          _error != null
                              ? KeyedSubtree(
                                  key: const ValueKey<String>('recognition-error'),
                                  child: _buildError(colorScheme, textTheme),
                                )
                              : const SizedBox.shrink(
                                  key: ValueKey<String>('recognition-error-empty'),
                                ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      );
  }

  /// 悬浮窗识曲入口按钮（顶部横幅）。
  /// 点击开启/关闭悬浮窗式识曲；Android < 10 或权限缺失时给出提示。
  Widget _buildFloatingEntry(ColorScheme colorScheme, TextTheme textTheme) {
    final active = FloatingRecognitionService.instance.isActive;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.tonalIcon(
          onPressed: _openFloatingRecognition,
          icon: Icon(active ? Icons.stop : Icons.picture_in_picture_alt),
          label: Text(active ? '关闭悬浮窗识曲' : '悬浮窗模式'),
        ),
      ),
    );
  }

  Future<void> _openFloatingRecognition() async {
    final svc = FloatingRecognitionService.instance;
    if (svc.isActive) {
      await svc.stop();
      if (mounted) {
        showToast('已关闭悬浮窗识曲', long: true);
        setState(() {});
      }
      return;
    }

    final result = await svc.start();
    if (!mounted) return;
    switch (result) {
      case FloatingStartResult.started:
        // 开启后立即同步当前主题色到悬浮窗
        await svc.pushThemeColors(Theme.of(context).colorScheme);
        if (!mounted) return;
        showToast('悬浮窗识曲已开启，可返回任意界面点击悬浮按钮识别', long: true);
        Navigator.of(context).pop();
      case FloatingStartResult.alreadyActive:
        break;
      case FloatingStartResult.unsupported:
        showToast('仅支持 Android 10 及以上', long: true);
      case FloatingStartResult.permissionDenied:
        showToast('需要麦克风/悬浮窗权限，请在系统设置中开启后重试', long: true);
      case FloatingStartResult.failed:
        showToast('启动失败，请重试', long: true);
    }
  }

  /// Windows：音源二选一（与设置页「主题模式」同款 M3EToggleButtonGroup）。
  /// 识别中禁用，避免一轮中途换源。
  Widget _buildAudioSourceSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      // 与设置页「主题模式」同宽：外层 Column 是居中对齐（松约束），
      // 这里显式给满宽，组内两段才会像设置页那样铺开。
      child: SizedBox(
        width: double.infinity,
        child: M3EToggleButtonGroup(
          actions: [
            M3EToggleButtonGroupAction(
              label: const Text('麦克风'),
              icon: const Icon(Icons.mic),
              enabled: !_isLooping,
            ),
            M3EToggleButtonGroupAction(
              label: const Text('系统声音'),
              icon: const Icon(Icons.computer),
              enabled: !_isLooping,
            ),
          ],
          selectedIndex: _source == RecognitionAudioSource.system ? 1 : 0,
          onSelectedIndexChanged: (index) {
            if (index == null) return;
            unawaited(_selectAudioSource(
              index == 1
                  ? RecognitionAudioSource.system
                  : RecognitionAudioSource.microphone,
            ));
          },
        ),
      ),
    );
  }

  Future<void> _selectAudioSource(RecognitionAudioSource source) async {
    await saveRecognitionAudioSource(source);
    if (!mounted) return;
    setState(() => _source = source);
  }

  /// Windows：麦克风设备下拉（M3E 字段式下拉，单选）。
  ///
  /// `items` 必须是**稳定实例**：M3EDropdownMenu 以列表同一性判断是否 setItems，
  /// 每次 build 新建列表会触发 build 期间回调互递归（真机 ANR）。故只在设备
  /// 列表或选中项真正变化时整体重建（见 [_rebuildInputDeviceItems]）。
  Widget _buildInputDeviceSelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SizedBox(
        width: double.infinity,
        child: M3EDropdownMenu<String>(
          items: _inputDeviceItems,
          singleSelect: true,
          // 单选下关闭 chip 动画，当前值才渲染为可省略的纯文本
          showChipAnimation: false,
          // 外层 20 = 条目外角 12 + 列表内边距 8，同心圆（默认 28 过大）
          containerRadius: AppRadius.dropdownPanel,
          enabled: !_isLooping,
          fieldStyle: const M3EDropdownFieldStyle(
            hintText: '选择麦克风设备',
            padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
          onSelectionChanged: _onInputDeviceSelected,
        ),
      ),
    );
  }

  /// 下拉选中回调。
  ///
  /// 两个守卫缺一不可：
  /// - 空选（单选下再点已选中项会取消选中）只重建条目，恢复原值；
  /// - 同值守卫读**实时字段**而非闭包参数：setItems 会在 build 期间同步回调，
  ///   闭包里的旧值会让守卫失效（见 comments_view 的同源教训）。
  void _onInputDeviceSelected(List<M3EDropdownItem<String>> selected) {
    if (selected.isEmpty) {
      setState(_rebuildInputDeviceItems);
      return;
    }
    final id = selected.first.value;
    if (id == (_selectedInputDevice?.id ?? '')) return;
    WindowsAudioInputDevice? device;
    for (final candidate in _inputDevices) {
      if (candidate.id == id) {
        device = candidate;
        break;
      }
    }
    unawaited(_applyInputDevice(device));
  }

  Future<void> _applyInputDevice(WindowsAudioInputDevice? device) async {
    await WindowsAudioInputDeviceService.selectDevice(device?.id);
    if (!mounted) return;
    setState(() {
      _selectedInputDevice = device;
      _rebuildInputDeviceItems();
    });
  }

  Widget _buildPulseCircle(ColorScheme colorScheme) {
    return Center(
      // tv: TV 构建下识别大圆钮单停点（GestureDetector 不可聚焦，D-pad 原生
      // 遍历到不了；OK=开始/停止识别），并作为本页主操作抢占初始焦点
      child: kTvBuild
          ? DpadFocusable(
              autofocus: kTvBuild,
              onSelect: _toggleRecording,
              child: _buildPulseCircleBody(colorScheme),
            )
          : Semantics(
              // 读屏语义：整钮单停点，朗读「开始/停止听歌识曲」并可激活。
              button: true,
              container: true,
              label: _isLooping ? '停止听歌识曲' : '开始听歌识曲',
              excludeSemantics: true,
              onTap: _toggleRecording,
              child: GestureDetector(
                onTap: _toggleRecording,
                child: _buildPulseCircleBody(colorScheme),
              ),
            ),
    );
  }

  /// 识曲主按钮（参考 Mornye `_MicrophoneButton`）：
  ///
  /// - 电平光环：跟随输入音量缩放（`1 + 0.3 × level`，静音时被按钮盖住）；
  /// - 外圈进度环：m3e_core 波浪进度环（`M3ECircularWavyProgressIndicator`，
  ///   对齐 Mornye `AppProgressIndicator.circular` 的 M3E 表达形式）——
  ///   聆听中显示已听进度（已听 / 56s，4fps 步进）并持续滚动波纹，
  ///   识别中为不确定态波浪；系统「移除动画」下退回扁平进度环；
  /// - 主按钮：颜色平滑过渡，图标以缩放 + 淡入切换（mic ↔ stop）。
  ///
  /// 原先的 `AnimationController.repeat()` 整体缩放脉冲违反渲染性能 §10.1
  /// （Ticker 常驻顶高帧率），已由上述「事件驱动的光环 + 进度环」替代；
  /// 波浪环只在识别会话进行中（[active]）挂载，离开页面 / 结束即随子树销毁。
  Widget _buildPulseCircleBody(ColorScheme colorScheme) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final bool listening = _isRecording;
    final bool active = _isLooping;
    final Color fill = listening
        ? colorScheme.error
        : active
            ? colorScheme.tertiary
            : colorScheme.primaryContainer;
    final Color glyph = listening
        ? colorScheme.onError
        : active
            ? colorScheme.onTertiary
            : colorScheme.onPrimaryContainer;
    final IconData iconData =
        listening ? Icons.mic : (active ? Icons.stop : Icons.mic_none);

    return SizedBox.square(
      dimension: _micRingSize,
      child: Stack(
        alignment: Alignment.center,
        children: [
          // 1. 电平光环：跟随输入音量缩放（参考 Mornye `_MicrophoneButton`）。
          //    静音时 scale=1 与按钮同尺寸被其盖住；有声时最多放大到 1.3 倍
          //    （182 < 192 环径，不会溢出外圈）。
          if (active)
            ValueListenableBuilder<double>(
              valueListenable: _level,
              builder: (context, level, child) => AnimatedScale(
                scale: !reduceMotion && listening ? 1 + 0.3 * level : 1,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                child: child,
              ),
              child: Container(
                width: _micButtonSize,
                height: _micButtonSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colorScheme.error.withValues(alpha: 0.16),
                ),
              ),
            ),
          // 2. 外圈进度环：m3e_core 波浪进度环（对齐 Mornye
          //    `AppProgressIndicator.circular`）：聆听中随已听进度（已听 / 56s，
          //    4fps 步进）推进并持续滚动波纹（振幅按 M3E 规范在 10%~95% 段为 1、
          //    两端为 0），识别中为不确定态旋转波浪；系统「移除动画」下退回扁平
          //    进度环（不跑波浪 / 转圈，识别中停转显示整圈）。
          if (active)
            ValueListenableBuilder<Duration>(
              valueListenable: _elapsed,
              builder: (context, elapsed, _) {
                final double progress = (elapsed.inMilliseconds /
                        (_maxTotalDuration * 1000))
                    .clamp(0.0, 1.0);
                final Color ringColor = _isRecognizing
                    ? colorScheme.tertiary
                    : colorScheme.error;
                if (reduceMotion) {
                  // 移除动画：M3E 扁平进度环（value 非空时不启动动画控制器）。
                  return M3ECircularProgressIndicator(
                    value: _isRecognizing ? 1.0 : progress,
                    size: _micRingSize,
                    strokeWidth: 3,
                    strokeCap: StrokeCap.round,
                    backgroundColor: colorScheme.surfaceContainerHighest,
                    color: ringColor,
                  );
                }
                return M3ECircularWavyProgressIndicator(
                  value: _isRecognizing ? null : progress,
                  size: _micRingSize,
                  strokeWidth: 3,
                  trackStrokeWidth: 3,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  color: ringColor,
                );
              },
            ),
          // 3. 主按钮：颜色平滑过渡 + 图标缩放淡入切换
          AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 240),
            curve: M3ExpressiveMotion.expressiveEasing,
            width: _micButtonSize,
            height: _micButtonSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fill,
            ),
            child: Center(
              child: AnimatedSwitcher(
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.7, end: 1.0)
                        .animate(animation),
                    child: child,
                  ),
                ),
                child: Icon(
                  iconData,
                  key: ValueKey<IconData>(iconData),
                  size: 56,
                  color: glyph,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 结果 / 错误卡片入场：淡入 + 轻微上浮（参考 Mornye 阶段切换的
  /// `AnimatedSwitcher`；reduced-motion 下瞬时切换）。
  Widget _revealCard(Widget child) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration:
          reduceMotion ? Duration.zero : const Duration(milliseconds: 320),
      reverseDuration:
          reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
      switchInCurve: M3ExpressiveMotion.expressiveEasing,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.06),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }

  Widget _buildStatusText(TextTheme textTheme, ColorScheme colorScheme) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final TextStyle? style = textTheme.titleMedium?.copyWith(
      color: colorScheme.onSurfaceVariant,
    );
    final Widget child;
    if (_isRecording) {
      // 每 250ms 的已听时长更新只重建这一段文案（不整页 setState）。
      child = ValueListenableBuilder<Duration>(
        key: const ValueKey<String>('status-listening'),
        valueListenable: _elapsed,
        builder: (context, elapsed, _) => Text(
          '正在聆听... ${elapsed.inSeconds}s / ${_maxTotalDuration}s',
          style: style,
        ),
      );
    } else if (_isRecognizing) {
      child = Text(
        '正在识别第 $_attemptCount 段...',
        key: const ValueKey<String>('status-recognizing'),
        style: style,
      );
    } else if (_isLooping) {
      child = Text(
        '准备录制第 $_attemptCount 段...',
        key: const ValueKey<String>('status-preparing'),
        style: style,
      );
    } else {
      child = Text(
        '点击开始听歌识曲',
        key: const ValueKey<String>('status-idle'),
        style: style,
      );
    }
    // 阶段切换（待机 ↔ 聆听 ↔ 识别）淡入 + 上浮；同一阶段内每秒文案变化
    // 不改 key，不触发切换动画。
    return AnimatedSwitcher(
      duration:
          reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.25),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: child,
    );
  }

  Widget _buildResult(ColorScheme colorScheme, TextTheme textTheme) {
    final data = _result!;
    final responseData = data['data'];
    Map<String, dynamic>? audioInfo;

    if (responseData is List && responseData.isNotEmpty) {
      final first = responseData.first;
      if (first is Map) {
        audioInfo = Map<String, dynamic>.from(first);
      }
    } else if (responseData is Map) {
      audioInfo = Map<String, dynamic>.from(responseData);
    } else if (data is Map) {
      audioInfo = data;
    }

    final songName = extractField(audioInfo, ['songname', 'song_name', 'name', 'SongName']) ?? '未知歌曲';
    final artist = extractField(audioInfo, ['singername', 'singer_name', 'artist', 'SingerName']) ?? '未知歌手';
    final albumName = extractField(audioInfo, ['album_name', 'AlbumName', 'albumname']) ?? '';
    final score = audioInfo?['score']?.toString() ?? '';
    // 封面 URL（与播放逻辑中的字段顺序一致），union_cover 可能带 {size} 占位符
    final coverUrl = extractCoverUrl(audioInfo);

    // 歌曲信息列（歌名/歌手/专辑）
    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          songName,
          style: textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 4),
        Text(
          artist,
          style: textTheme.bodyMedium?.copyWith(color: colorScheme.onSurfaceVariant),
        ),
        if (albumName.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            albumName,
            style: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ],
    );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle, color: colorScheme.primary, size: 20),
              const SizedBox(width: 8),
              Text(
                '识别成功',
                style: textTheme.titleSmall?.copyWith(
                  color: colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (score.isNotEmpty) ...[
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '匹配度 $score',
                    style: textTheme.labelSmall?.copyWith(color: colorScheme.primary),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 16),
          // 有封面时：左侧封面 + 右侧信息；无封面时保持原有纯文本布局
          if (coverUrl != null && coverUrl.isNotEmpty)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildCover(coverUrl, colorScheme),
                const SizedBox(width: 16),
                Expanded(child: infoColumn),
              ],
            )
          else
            infoColumn,
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: () => playRecognizedSong(
                context,
                audioInfo,
                openFullPlayer: true,
                onError: (msg) {
                  if (mounted) setState(() => _error = msg);
                },
              ),
              icon: const Icon(Icons.play_arrow),
              label: const Text('播放'),
            ),
          ),
        ],
      ),
    );
  }

  /// 识别结果卡片左侧的歌曲封面（96x96 圆角，带加载中/失败占位）。
  Widget _buildCover(String coverUrl, ColorScheme colorScheme) {
    Widget placeholder() => Container(
      width: 96,
      height: 96,
      color: colorScheme.surfaceContainerHighest,
      child: Icon(Icons.music_note, color: colorScheme.onSurfaceVariant, size: 32),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: CachedNetworkImage(
        imageUrl: coverUrl,
        width: 96,
        height: 96,
        fit: BoxFit.cover,
        memCacheWidth: 288,
        memCacheHeight: 288,
        placeholder: (_, _) => placeholder(),
        errorWidget: (_, _, _) => placeholder(),
      ),
    );
  }

  Uint8List _extractPcmFromWav(List<int> bytes) {
    if (bytes.length < 44) return Uint8List.fromList(bytes);
    if (bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46) {
      for (int i = 12; i < bytes.length - 4; i++) {
        if (bytes[i] == 0x64 && bytes[i + 1] == 0x61 && bytes[i + 2] == 0x74 && bytes[i + 3] == 0x61) {
          final pcmStart = i + 8;
          if (pcmStart < bytes.length) {
            return Uint8List.fromList(bytes.sublist(pcmStart));
          }
        }
      }
    }
    return Uint8List.fromList(bytes);
  }

  Widget _buildError(ColorScheme colorScheme, TextTheme textTheme) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colorScheme.errorContainer.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: colorScheme.error, size: 20),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _error!,
                style: textTheme.bodyMedium?.copyWith(color: colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
