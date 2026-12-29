/// AppleLyricsView 渲染预览页（开发调试用）。
///
/// 参照 spec.md "Requirement: 单元测试与渲染预览页" 与 tasks.md Task 22。
/// 不依赖 just_audio 与 KugouProvider，可独立运行：
/// - 文本框输入 KRC/LRC 原文，点击"渲染"按钮解析并显示 [AppleLyricsView]
/// - 时间滑块（0~60000ms）模拟播放进度，验证动画时序
/// - "播放/暂停"按钮通过 [AnimationController] 每帧 +16ms 自动推进时间
/// - 顶部 PopupMenuButton 提供示例数据一键加载
library;

import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:md3music/core/build_flags.dart';
import 'package:md3music/core/remote/remote_slider.dart';
import 'package:md3music/core/utils/app_text_context_menu.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences_panel.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:md3music/widgets/apple_lyrics/parsers/lyric_parser_chain.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/utils/lyric_credit_filter.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_sheet.dart';

class LyricsPreviewPage extends StatefulWidget {
  const LyricsPreviewPage({super.key});

  @override
  State<LyricsPreviewPage> createState() => _LyricsPreviewPageState();
}

class _LyricsPreviewPageState extends State<LyricsPreviewPage>
    with SingleTickerProviderStateMixin {
  late final TextEditingController _textController;
  // 用 AnimationController.repeat() 的 addListener 作为每帧回调（≈16ms/帧），
  // 在 _isPlaying=true 时推进 _currentTimeMs，模拟播放器时钟。
  // 选用 AnimationController 而非 Timer，是因为它受 Ticker 驱动，
  // 在页面不可见时自动暂停，节省 CPU。
  late final AnimationController _playController;

  List<LyricLine> _parsedLines = const [];
  /// 未经「屏蔽歌词作者信息」过滤的解析结果：开关变化时即时重派生。
  List<LyricLine> _parsedLinesRaw = const [];
  int _currentTimeMs = 0;
  bool _isPlaying = false;

  /// 时间滑块与自动播放的循环周期上限（毫秒），覆盖示例数据最大 startTime。
  static const int _maxTimeMs = 60000;

  @override
  void initState() {
    super.initState();
    _textController = TextEditingController(text: _krcSample);
    _parseAndRender();
    // 「屏蔽歌词作者信息」开关/正则变化时即时重派生（预览与播放页同口径）
    LyricPreferences.instance.addListener(_onFilterPrefsChanged);
    _playController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 1),
    )..addListener(() {
        if (!_isPlaying) return;
        setState(() {
          // 每帧 +16ms 模拟 60fps 播放推进，到达上限后循环回到 0
          _currentTimeMs = (_currentTimeMs + 16) % _maxTimeMs;
        });
      });
    _playController.repeat();
  }

  /// 解析文本框内容并刷新预览，重置时间到 0。
  void _parseAndRender() {
    final text = _textController.text;
    setState(() {
      _parsedLinesRaw = LyricParserChain.parse(text);
      _parsedLines = LyricCreditFilter.filterLines(_parsedLinesRaw);
      // 记录过滤快照：否则「进页面时开关已开」的情况下，监听器会把
      // 第一次关闭误判为无变化而跳过重派生。
      _derivedFilterEnabled = LyricCreditFilter.enabled;
      _derivedFilterPattern = LyricPreferences.instance.creditPattern;
      _currentTimeMs = 0;
    });
  }

  void _togglePlay() {
    setState(() {
      _isPlaying = !_isPlaying;
    });
  }

  /// 「屏蔽歌词作者信息」开关/正则变化：从 raw 结果即时重派生预览行。
  ///
  /// 只在过滤相关偏好真正变化时 setState（字号等无关通知直接返回），
  /// 避免打穿 AppleLyricsView 的行高/模糊缓存。
  bool _derivedFilterEnabled = false;
  String _derivedFilterPattern = '';
  void _onFilterPrefsChanged() {
    final filterEnabled = LyricCreditFilter.enabled;
    final filterPattern = LyricPreferences.instance.creditPattern;
    if (filterEnabled == _derivedFilterEnabled &&
        filterPattern == _derivedFilterPattern) {
      return;
    }
    _derivedFilterEnabled = filterEnabled;
    _derivedFilterPattern = filterPattern;
    if (!mounted) return;
    setState(() => _parsedLines = LyricCreditFilter.filterLines(_parsedLinesRaw));
  }

  @override
  void dispose() {
    LyricPreferences.instance.removeListener(_onFilterPrefsChanged);
    _playController.dispose();
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('歌词预览'),
        actions: [
          // 歌词显示设置（字号/行间距）
          AppIconButton(
            icon: const Icon(Icons.lyrics),
            tooltip: '歌词显示设置',
            onPressed: () {
              showGlassM3EModalSheet(
                context: context,
                isScrollControlled: true,
                builder: (context) => SafeArea(
                  child: const LyricPreferencesPanel(),
                ),
              );
            },
          ),
          // 示例数据按钮：一键加载 KRC / LRC 示例并立即渲染
          // 用 m3e_core 的 M3EPopupMenuButton：itemBuilder/onSelected 语义与
          // PopupMenuButton 一致，额外获得弹簧入场与 M3E 菜单行观感。
          // triggerStyle 取 text：原 PopupMenuButton 未传 icon 时是裸 more_vert
          // 图标触发器、无容器背景；默认 tonal 会平白加一层色块。
          M3EPopupMenuButton<String>(
            triggerStyle: M3EButtonStyle.text,
            onSelected: (value) {
              _textController.text = value == 'krc' ? _krcSample : _lrcSample;
              _parseAndRender();
            },
            itemBuilder: (_) => const [
              M3EPopupMenuItem(value: 'krc', child: Text('加载 KRC 示例')),
              M3EPopupMenuItem(value: 'lrc', child: Text('加载 LRC 示例')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // 1. 歌词渲染区（占大部分空间）
          Expanded(
            flex: 3,
            child: AppleLyricsView(
              lines: _parsedLines,
              currentTimeMs: _currentTimeMs,
              isPlaying: _isPlaying,
              onSeek: (ms) => setState(() => _currentTimeMs = ms),
            ),
          ),
          // 2. 控制区：时间滑块 + 播放/暂停 + 可折叠文本输入
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Row(
                  children: [
                    Text('${(_currentTimeMs / 1000).toStringAsFixed(1)}s'),
                    Expanded(
                      // tv: TV 构建换 RemoteSlider——原生 Slider 吞四方向键（P-C）
                      child: kTvBuild
                          ? RemoteSlider(
                              value: _currentTimeMs.toDouble(),
                              min: 0,
                              max: _maxTimeMs.toDouble(),
                              onChanged: (v) =>
                                  setState(() => _currentTimeMs = v.toInt()),
                            )
                          : Slider(
                              value: _currentTimeMs.toDouble(),
                              min: 0,
                              max: _maxTimeMs.toDouble(),
                              onChanged: (v) =>
                                  setState(() => _currentTimeMs = v.toInt()),
                            ),
                    ),
                    IconButton(
                      icon: Icon(_isPlaying ? Icons.pause : Icons.play_arrow),
                      onPressed: _togglePlay,
                    ),
                  ],
                ),
                // 3. 文本输入框（可折叠），方便快速替换歌词数据
                ExpansionTile(
                  title: const Text('歌词文本'),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: TextField(
                        controller: _textController,
                        contextMenuBuilder: buildAppTextContextMenu,
                        maxLines: 10,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          hintText: '输入 KRC 或 LRC 歌词文本',
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: ElevatedButton(
                        onPressed: _parseAndRender,
                        child: const Text('渲染'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// KRC 示例：包含元数据、逐字时间戳、间奏行，用于验证 Apple Music 逐字动画。
const String _krcSample = '''[id:\$00000000]
[ar:トゲナシトゲアリ]
[ti:運命の華]
[total:195735]
[offset:0]
[0,3000]<0,300,0>運<300,400,0>命<700,500,0>の<1200,600,0>華<1800,1200,0>
[3000,4000]<0,350,0>泣<350,450,0>き<800,500,0>出<1300,700,0>し<2000,1000,0>た<3000,1000,0>
[7000,3000]<0,500,0>運<500,500,0>命<1000,500,0>の<1500,500,0>華<2000,1000,0>
[10000,5000]<0,400,0>咲<400,600,0>き<1000,800,0>誇<1800,1000,0>れ<2800,1200,0>ば<4000,1000,0>
[15000,0]間奏
[20000,3000]<0,500,0>終<500,500,0>わ<1000,500,0>り<1500,500,0>な<2000,500,0>き<2500,500,0>旅<3000,0,0>
''';

/// LRC 示例：仅整行时间戳，用于验证降级渲染模式（整行渐入渐出）。
const String _lrcSample = '''[ar:Sample Artist]
[ti:Sample Song]
[00:00.00]First line of lyrics
[00:03.00]Second line here
[00:07.00]Third line continues
[00:10.00]Fourth line of the song
[00:15.00]Fifth line ending
[00:20.00]Outro
''';
