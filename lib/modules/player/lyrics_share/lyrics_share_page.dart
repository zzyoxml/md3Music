/// 歌词分享编辑页：移植参考库 Mornye 的选行、样式面板、预览与保存/分享。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:m3e_core/m3e_core.dart';

import '../../../core/a11y/a11y_slider.dart';
import '../../../core/platform_capabilities.dart';
import '../../../core/services/custom_font_loader.dart';
import '../../../core/theme/app_dimens.dart';
import '../../../core/utils/app_toast.dart';
import '../../../core/utils/artwork_color_extractor.dart';
import '../../../data/models/song.dart';
import '../../../widgets/apple_lyrics/models/lyric_line.dart';
import '../../../widgets/scroll_aware_app_bar.dart';
import '../../share/share_card_export.dart';
import 'lyrics_share_card.dart';
import 'lyrics_share_lines.dart';
import 'lyrics_share_live_export.dart';
import 'lyrics_share_models.dart';
import 'lyrics_share_palette.dart';

/// 一张歌词卡片最多分享的行数。
const int lyricsShareMaxLines = 5;

/// 从播放器打开歌词分享页。
///
/// [initialSelected] 用于长按选择栏进入（保持用户已选行）；[initialIndex]
/// 用于播放页菜单进入（预选当前播放行）。二者都从分享候选行下标计算。
Future<void> showLyricsSharePage({
  required BuildContext context,
  required Song song,
  required List<LyricLine> lyrics,
  List<LyricLine> initialSelected = const [],
  int? initialIndex,
}) async {
  final candidates = prepareLyricsShareLines(lyrics);
  final initial = <int>{};
  if (initialSelected.isNotEmpty) {
    initial.addAll(lyricsShareIndicesForSelection(candidates, initialSelected));
  } else if (initialIndex != null &&
      initialIndex >= 0 &&
      initialIndex < candidates.length) {
    initial.add(initialIndex);
  }
  final limited = initial.take(lyricsShareMaxLines).toList()..sort();
  final style = await LyricsCardStyle.load();
  if (!context.mounted) return;
  await Navigator.of(context, rootNavigator: true).push<void>(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => LyricsSharePage(
        song: song,
        candidates: candidates,
        initialSelection: limited,
        initialStyle: style,
      ),
    ),
  );
}

class LyricsSharePage extends StatefulWidget {
  const LyricsSharePage({
    super.key,
    required this.song,
    required this.candidates,
    this.initialSelection = const [],
    this.initialStyle = const LyricsCardStyle(),
    this.canShare = true,
  });

  final Song song;
  final List<LyricsShareLine> candidates;
  final List<int> initialSelection;
  final LyricsCardStyle initialStyle;

  /// 系统不能分享图片时只保留保存按钮。
  final bool canShare;

  @override
  State<LyricsSharePage> createState() => _LyricsSharePageState();
}

class _LyricsSharePageState extends State<LyricsSharePage> {
  final GlobalKey _cardKey = GlobalKey();
  final GlobalKey _shareButtonKey = GlobalKey();
  final GlobalKey _initialRow = GlobalKey();
  late final Set<int> _selected;
  late LyricsCardStyle _style;
  int? _initialSelectedRow;

  /// 列表第一次布局时按预选行居中。
  ScrollController? _list;

  /// 下方面板切换到样式选择。
  bool _styling = false;
  bool _busy = false;

  /// 实况导出时卡片当前渲染的绝对歌曲时间（毫秒）；null = 静态卡片。
  ///
  /// 用 ValueNotifier 只重建卡片子树（不整页 setState）——导出最多 300 帧时，
  /// 整页重建是主要 Dart 开销之一。
  final ValueNotifier<int?> _liveFrameTime = ValueNotifier<int?>(null);

  /// 实况导出进行中。
  bool _liveBusy = false;

  /// 用户请求取消实况导出。
  bool _liveCancelRequested = false;

  Color? _coverColor;
  LyricsCardPalette? _cardPalette;

  /// 重点句对应的候选行下标；null 表示不强调任何一句。
  int? _keyLine;

  /// 自定义字体加载成功后的 family；null 时歌词跟随应用字体。
  String? _customFontFamily;

  /// 手机端单行行高（含 2dp 间隔）。
  static const double _rowExtent = 58.0;

  @override
  void initState() {
    super.initState();
    _selected = {
      for (final index in widget.initialSelection)
        if (index >= 0 && index < widget.candidates.length) index,
    }.take(lyricsShareMaxLines).toSet();
    _style = widget.initialStyle;
    if (_selected.isNotEmpty) {
      final sorted = _selected.toList()..sort();
      _initialSelectedRow = sorted.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // 换行行会让估算偏差，已构建的行会再校正一次。
        final row = _initialRow.currentContext;
        if (!mounted || row == null) return;
        Scrollable.ensureVisible(row, alignment: 0.5);
      });
    }
    unawaited(_extractCoverPalette());
    unawaited(_loadCustomFont(_style.fontPath));
  }

  Future<void> _loadCustomFont(String? path) async {
    if (path == null || path.isEmpty) return;
    final family = await CustomFontLoader.loadIfAvailable(path);
    if (!mounted || _style.fontPath != path) return;
    setState(() => _customFontFamily = family);
  }

  Future<void> _pickCustomFont() async {
    final path = await CustomFontLoader.pickFontFile(
      fileName: CustomFontLoader.lyricsShareFontFileName,
    );
    if (!mounted) return;
    if (path == null) {
      showToast('未选择字体文件', long: true);
      return;
    }
    final family = await CustomFontLoader.loadIfAvailable(path);
    if (!mounted) return;
    if (family == null) {
      showToast('字体加载失败，已保留当前字体', long: true);
      return;
    }
    setState(() {
      _style = _style.copyWith(fontPath: path);
      _customFontFamily = family;
    });
    unawaited(_style.save());
    showToast('已应用自定义字体');
  }

  void _resetCustomFont() {
    if (!_style.hasCustomFont) return;
    setState(() {
      _style = _style.copyWith(clearFontPath: true);
      _customFontFamily = null;
    });
    unawaited(_style.save());
  }

  Future<void> _extractCoverPalette() async {
    final artUri = widget.song.artworkUri;
    if (artUri == null || artUri.isEmpty) return;
    final palette = await ArtworkColorExtractor.loadPalette(
      artUri,
      maxDecodeWidth: 480,
    );
    if (!mounted || palette == null) return;
    final scheme = Theme.of(context).colorScheme;
    final generated = LyricsCardPalette.fromCover(
      palette,
      darkFallback: Theme.of(context).brightness == Brightness.dark,
      fallbackSeed: scheme.primary,
    );
    setState(() {
      _cardPalette = generated;
      _coverColor = generated.seed;
    });
  }

  @override
  void dispose() {
    _list?.dispose();
    _liveFrameTime.dispose();
    super.dispose();
  }

  String get _title {
    final title = widget.song.displayName.trim();
    return title.isEmpty ? '未知歌曲' : title;
  }

  String get _artist =>
      isUnknownArtist(widget.song.artist) ? '' : widget.song.artist.trim();

  String get _songLabel {
    if (_artist.isEmpty) return _title;
    return '$_title · $_artist';
  }

  /// 在 [viewport] 高的列表里把预选行居中，行高按单行估算避免打开时跳动。
  double _initialOffset(double viewport, {double extent = _rowExtent}) {
    final row = _initialSelectedRow;
    if (row == null || !viewport.isFinite) return 0;
    final content =
        widget.candidates.length * extent - (extent == _rowExtent ? 2 : 0);
    final centered = (row + 0.5) * extent - viewport / 2;
    return centered.clamp(0, (content - viewport).clamp(0, double.infinity));
  }

  void _toggle(int index) {
    if (_selected.contains(index)) {
      setState(() {
        _selected.remove(index);
        if (_keyLine == index) _keyLine = null;
      });
      return;
    }
    if (_selected.length >= lyricsShareMaxLines) {
      showToast('最多可分享 $lyricsShareMaxLines 行');
      return;
    }
    setState(() => _selected.add(index));
  }

  void _toggleKeyLine(int index) {
    if (!_selected.contains(index)) return;
    setState(() => _keyLine = _keyLine == index ? null : index);
  }

  void _toggleKeyLineAtOrdinal(int ordinal) {
    final indices = _selected.toList()..sort();
    if (ordinal < 0 || ordinal >= indices.length) return;
    _toggleKeyLine(indices[ordinal]);
  }

  int? get _keyLineOrdinal {
    final key = _keyLine;
    if (key == null) return null;
    final indices = _selected.toList()..sort();
    final ordinal = indices.indexOf(key);
    return ordinal >= 0 ? ordinal : null;
  }

  bool get _hasTranslation =>
      _quoted.any((line) => line.translation != null);

  List<LyricsShareLine> get _quoted {
    final indices = _selected.toList()..sort();
    return [for (final index in indices) widget.candidates[index]];
  }

  void _restyle(LyricsCardStyle style) {
    if (style == _style) return;
    setState(() => _style = style);
    unawaited(style.save());
  }

  Future<void> _save() async {
    if (_busy || _liveBusy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final bytes = await ShareCardExporter.capturePng(
        _cardKey,
        pixelRatio: _style.shape.pixelRatio,
      );
      final path = await ShareCardExporter.savePng(
        bytes,
        fileName: 'MD3Music_$_songLabel',
      );
      if (!mounted) return;
      if (path != null) {
        showToast(isAndroidPlatform ? '已保存到相册' : '歌词卡片已保存');
      }
    } catch (_) {
      if (mounted) showToast('无法创建歌词图片');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _share() async {
    if (_busy || _liveBusy || _selected.isEmpty) return;
    final origin = _originOf(_shareButtonKey.currentContext);
    setState(() => _busy = true);
    try {
      final bytes = await ShareCardExporter.capturePng(
        _cardKey,
        pixelRatio: _style.shape.pixelRatio,
      );
      if (!mounted) return;
      final result = await ShareCardExporter.sharePng(
        bytes,
        fileName: 'MD3Music_$_songLabel',
        text: _songLabel,
        sharePositionOrigin: origin,
      );
      if (!mounted) return;
      switch (result.status) {
        case ShareCardExportStatus.shared:
          showToast('已打开系统分享');
          break;
        case ShareCardExportStatus.savedToFile:
          showToast('歌词卡片已保存');
          break;
        case ShareCardExportStatus.savedToGallery:
          showToast('已保存到相册');
          break;
        case ShareCardExportStatus.cancelled:
          break;
      }
    } catch (_) {
      if (mounted) showToast('无法创建歌词图片');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 打开「实况照片」底部面板：说明时长与音频，选择保存 / 分享。
  Future<void> _openLivePhotoSheet() async {
    if (_selected.isEmpty || _busy || _liveBusy) return;
    final window = lyricsShareLiveWindow(widget.candidates, _selected);
    if (window == null) return;
    final seconds = (window.durationMs / 1000).toStringAsFixed(1);
    // 打开面板就开始解析音频（本地/缓存/下载），与用户看面板、点按钮的时间重叠。
    final audioFuture = resolveLivePhotoAudioPath(widget.song);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('实况照片', style: Theme.of(sheetContext).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                '用选中的 ${_selected.length} 行歌词生成 $seconds 秒实况照片，'
                '声音为这几行对应的音频片段。',
                style: Theme.of(sheetContext).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      key: const ValueKey<String>('lyrics_share_live_save'),
                      onPressed: () => Navigator.of(sheetContext).pop('save'),
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('保存实况'),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey<String>('lyrics_share_live_share'),
                      onPressed: () => Navigator.of(sheetContext).pop('share'),
                      icon: const Icon(Icons.ios_share),
                      label: const Text('分享实况'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    await _exportLivePhoto(share: action == 'share', audioFuture: audioFuture);
  }

  /// 按计划生成实况照片（Motion Photo 1.0）：
  /// 逐帧渲染卡片 → LivePhotoPlugin 编 H.264 + AAC → 静态卡片作封面（JPEG）
  /// → 插 XMP 后追加 mp4 → `*_MP.jpg` 存相册 / 分享。
  Future<void> _exportLivePhoto({
    required bool share,
    Future<String?>? audioFuture,
  }) async {
    if (_liveBusy || _busy || _selected.isEmpty) return;
    final window = lyricsShareLiveWindow(widget.candidates, _selected);
    if (window == null) return;
    final shape = _style.shape;
    final width = (shape.width * livePhotoPixelRatio).round();
    final height = (shape.height * livePhotoPixelRatio).round();
    final frameCount = (window.durationMs * livePhotoFps / 1000).ceil();
    if (frameCount <= 0) return;
    final origin = _originOf(_shareButtonKey.currentContext);
    final progress = ValueNotifier<double>(0);

    setState(() {
      _liveBusy = true;
      _liveCancelRequested = false;
    });

    // 导出期间显示模态进度；卡片留在树里继续逐帧重建 + toImage。
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: const Text('正在生成实况照片'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (context, value, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                M3ELinearWavyProgressIndicator(value: value),
                const SizedBox(height: 12),
                Text('${(value * 100).clamp(0, 100).round()}%'),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey<String>('lyrics_share_live_cancel'),
              onPressed: () => _liveCancelRequested = true,
              child: const Text('取消'),
            ),
          ],
        ),
      ).whenComplete(() => dialogOpen = false),
    );

    String? videoPath;
    try {
      if (window.truncated) {
        showToast('已截取前 ${lyricsShareLiveMaxDurationMs ~/ 1000} 秒');
      }
      final audioPath = await (audioFuture ?? resolveLivePhotoAudioPath(widget.song));
      if (_liveCancelRequested) {
        if (mounted) showToast('已取消实况导出');
        return;
      }
      if (audioPath == null) {
        showToast('未找到对应音频，将生成无声实况');
      }
      final begin = await LivePhotoEncoderChannel.begin(
        width: width,
        height: height,
        fps: livePhotoFps,
        durationMs: window.durationMs,
        fileName: 'live_photo',
        audioPath: audioPath,
        audioStartMs: window.startMs,
        audioEndMs: window.endMs,
      );
      videoPath = begin.path;

      // 帧管道：pushFrame 不逐帧 await（Kotlin 侧单线程串行处理），最多 2 帧在途，
      // 让 Dart 抓下一帧与 Kotlin 转码并行。
      final pendingFrames = <Future<void>>[];
      for (var i = 0; i < frameCount; i++) {
        if (!mounted) break;
        if (_liveCancelRequested) {
          await LivePhotoEncoderChannel.cancel();
          videoPath = null;
          showToast('已取消实况导出');
          return;
        }
        final timeMs = window.startMs + (i * 1000 / livePhotoFps).round();
        _liveFrameTime.value = timeMs;
        await WidgetsBinding.instance.endOfFrame;
        final rgba = await captureCardRgba(
          _cardKey,
          pixelRatio: livePhotoPixelRatio,
        );
        pendingFrames.add(LivePhotoEncoderChannel.pushFrame(rgba)..ignore());
        if (pendingFrames.length >= 2) {
          await pendingFrames.removeAt(0);
        }
        progress.value = (i + 1) / frameCount;
      }
      for (final pending in pendingFrames) {
        await pending;
      }
      if (!mounted) {
        await LivePhotoEncoderChannel.cancel();
        return;
      }
      final finished = await LivePhotoEncoderChannel.finish();
      videoPath = finished.path;

      // 封面 = 现有静态卡片（animationTimeMs = null，与「保存」PNG 同一画面）。
      if (mounted) _liveFrameTime.value = null;
      await WidgetsBinding.instance.endOfFrame;
      final coverRgba = await captureCardRgba(
        _cardKey,
        pixelRatio: shape.pixelRatio.toDouble(),
      );
      final jpeg = livePhotoCoverJpegFromRgba(
        coverRgba,
        width: (shape.width * shape.pixelRatio).round(),
        height: (shape.height * shape.pixelRatio).round(),
      );
      final mp4 = await File(videoPath).readAsBytes();
      final bytes = buildMotionPhotoBytes(
        jpeg: jpeg,
        mp4: mp4,
        stillTimeUs: window.durationMs * 1000,
      );
      final fileName = livePhotoFileName(_songLabel);

      if (share) {
        await shareLivePhotoBytes(
          bytes,
          fileName: fileName,
          text: _songLabel,
          sharePositionOrigin: origin,
        );
        if (mounted) showToast('已打开系统分享');
      } else {
        await saveLivePhotoBytes(bytes, fileName: fileName);
        if (mounted) showToast('已保存实况照片到相册');
      }
    } catch (_) {
      await LivePhotoEncoderChannel.cancel().catchError((Object _) {});
      if (mounted) showToast('无法生成实况照片');
    } finally {
      final path = videoPath;
      if (path != null) {
        unawaited(File(path).delete().catchError((Object _) => File(path)));
      }
      if (dialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        _liveFrameTime.value = null;
        setState(() {
          _liveBusy = false;
        });
      }
    }
  }

  static Rect? _originOf(BuildContext? context) {
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, outer) {
        final landscape = outer.maxWidth > outer.maxHeight;
        final compact = landscape && outer.maxHeight < 520;
        // 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）：仅竖屏有顶栏；
        // 透明栏体 + 模糊背景层，内容整体让出顶栏高度。
        final bool frost =
            !landscape && !glassAppBarFloats() && frostAppBarFloats(context);
        final double topInset = frost ? glassTopContentInset(context) : 0;
        final Widget closeLeading = IconButton(
          tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).maybePop(),
        );
        return Scaffold(
          extendBodyBehindAppBar: frost,
          // 横屏把顶部高度让给控制列，关闭按钮放在左侧预览区顶部。
          appBar: landscape
              ? null
              : frost
                  ? glassAppBar(
                      context,
                      leading: closeLeading,
                      title: const Text('分享歌词'),
                    )
                  : AppBar(
                      leading: closeLeading,
                      title: const Text('分享歌词'),
                    ),
          body: SafeArea(
            top: landscape,
            child: Padding(
              padding: EdgeInsets.only(top: topInset),
              child: LayoutBuilder(
              builder: (context, constraints) {
                if (landscape) {
              // 横屏/桌面宽窗：左侧大预览 + 右侧控制列。
              final columnWidth = (constraints.maxWidth * 0.44).clamp(
                320.0,
                400.0,
              );
              return Row(
                children: [
                  Expanded(
                    child: Column(
                      children: [
                        SizedBox(
                          height: compact ? 40 : 48,
                          child: Row(
                            children: [
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: MaterialLocalizations.of(
                                  context,
                                ).closeButtonTooltip,
                                icon: const Icon(Icons.close),
                                onPressed: () =>
                                    Navigator.of(context).maybePop(),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                '分享歌词',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              AppSpacing.md,
                              0,
                              AppSpacing.md,
                              compact ? AppSpacing.sm : AppSpacing.md,
                            ),
                            child: _card(context),
                          ),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(
                    width: 1,
                    thickness: 1,
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.4,
                    ),
                  ),
                  SizedBox(
                    width: columnWidth,
                    child: Column(
                      children: [
                        _buildTabRow(
                          context,
                          horizontalPadding: compact
                              ? AppSpacing.sm
                              : AppSpacing.md,
                          compact: compact,
                        ),
                        Expanded(
                          // 切到样式时保留歌词列表的滚动位置。
                          child: IndexedStack(
                            index: _styling ? 1 : 0,
                            children: [
                              _lineList(),
                              _StylePane(
                                style: _style,
                                onChanged: _restyle,
                                compact: compact,
                                fontReady: _customFontFamily != null,
                                hasTranslation: _hasTranslation,
                                onPickFont: () =>
                                    unawaited(_pickCustomFont()),
                                onResetFont: _resetCustomFont,
                              ),
                            ],
                          ),
                        ),
                        _buildActionRow(
                          context,
                          horizontalPadding: compact
                              ? AppSpacing.sm
                              : AppSpacing.md,
                          compact: compact,
                        ),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Column(
              children: [
                Expanded(
                  flex: 6,
                  child: Padding(
                    // 宽幅卡片受宽度限制，左右留出间距避免贴边。
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                      horizontal: AppSpacing.md,
                    ),
                    child: _card(context),
                  ),
                ),
                _buildTabRow(context, horizontalPadding: AppSpacing.lg),
                Expanded(
                  flex: 4,
                  child: IndexedStack(
                    index: _styling ? 1 : 0,
                    children: [
                      _lineList(),
                      _StylePane(
                        style: _style,
                        onChanged: _restyle,
                        compact: false,
                        fontReady: _customFontFamily != null,
                        hasTranslation: _hasTranslation,
                        onPickFont: () => unawaited(_pickCustomFont()),
                        onResetFont: _resetCustomFont,
                      ),
                    ],
                  ),
                ),
                _buildActionRow(context, horizontalPadding: AppSpacing.md),
              ],
            );
          },
          ),
        ),
      ),
    );
      },
    );
  }

  Widget _buildTabRow(
    BuildContext context, {
    required double horizontalPadding,
    bool compact = false,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        compact ? AppSpacing.xs : AppSpacing.sm,
        horizontalPadding,
        compact ? AppSpacing.xs : AppSpacing.sm,
      ),
      child: Row(
        children: [
          Expanded(
            child: SegmentedButton<bool>(
              key: const ValueKey<String>('lyrics_share_pane_tabs'),
              showSelectedIcon: false,
              expandedInsets: EdgeInsets.zero,
              segments: const [
                ButtonSegment(
                  value: false,
                  label: Text('歌词'),
                  icon: Icon(Icons.lyrics_outlined),
                ),
                ButtonSegment(
                  value: true,
                  label: Text('样式'),
                  icon: Icon(Icons.palette_outlined),
                ),
              ],
              selected: {_styling},
              onSelectionChanged: (selection) =>
                  setState(() => _styling = selection.first),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          _SelectionCount(count: _selected.length),
        ],
      ),
    );
  }

  Widget _buildActionRow(
    BuildContext context, {
    required double horizontalPadding,
    bool compact = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        compact ? AppSpacing.xs : AppSpacing.sm,
        horizontalPadding,
        compact ? AppSpacing.sm : AppSpacing.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: FilledButton.tonalIcon(
              key: const ValueKey<String>('lyrics_share_save'),
              style: _actionStyle(theme, compact: compact),
              onPressed:
                  _selected.isEmpty || _busy || _liveBusy ? null : _save,
              icon: const Icon(Icons.download_outlined),
              label: const Text('保存'),
            ),
          ),
          if (widget.canShare) ...[
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: KeyedSubtree(
                key: _shareButtonKey,
                child: FilledButton.icon(
                  key: const ValueKey<String>('lyrics_share_submit'),
                  style: _actionStyle(theme, compact: compact),
                  onPressed:
                      _selected.isEmpty || _busy || _liveBusy ? null : _share,
                  icon: const Icon(Icons.ios_share),
                  label: const Text('分享'),
                ),
              ),
            ),
          ],
          if (supportsLivePhotoShare) ...[
            const SizedBox(width: AppSpacing.sm),
            IconButton.filledTonal(
              key: const ValueKey<String>('lyrics_share_live'),
              tooltip: '实况照片',
              onPressed: _selected.isEmpty || _busy || _liveBusy
                  ? null
                  : _openLivePhotoSheet,
              icon: const Icon(Icons.motion_photos_on),
            ),
          ],
        ],
      ),
    );
  }

  static ButtonStyle _actionStyle(ThemeData theme, {bool compact = false}) =>
      ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(64, compact ? 48 : 56)),
        textStyle: WidgetStatePropertyAll(theme.textTheme.titleMedium),
      );

  /// 按目标比例缩放展示的卡片，导出时仍按卡片逻辑尺寸捕获。
  Widget _card(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final card = Center(
      child: AspectRatio(
        aspectRatio: _style.shape.width / _style.shape.height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            boxShadow: [
              BoxShadow(
                color: colors.shadow.withValues(alpha: 0.22),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(28),
            child: FittedBox(
              child: RepaintBoundary(
                key: _cardKey,
                child: ValueListenableBuilder<int?>(
                  valueListenable: _liveFrameTime,
                  builder: (context, liveTimeMs, _) => LyricsShareCard(
                    title: _title,
                    artist: _artist,
                    artUri: widget.song.artworkUri,
                    lines: _quoted,
                    background: _style.background,
                    backgroundBlur: _style.backgroundBlur,
                    depthFocus: _style.depthFocus,
                    shape: _style.shape,
                    textScale: _style.textScale,
                    align: _style.align,
                    textOpacity: _style.opacity,
                    textWeight: _style.fontWeight,
                    lineGap: _style.lineGap,
                    showTranslation: _style.showTranslation,
                    fontFamily: _customFontFamily,
                    coverColor: _coverColor,
                    palette: _cardPalette,
                    keyLineIndex: _keyLineOrdinal,
                    onLineTap: _toggleKeyLineAtOrdinal,
                    placeholder: '最多选择 $lyricsShareMaxLines 行',
                    animationTimeMs: liveTimeMs,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (_style.background != LyricsCardBackground.depth) return card;
    return LayoutBuilder(
      builder: (context, constraints) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: (details) {
          final width = constraints.maxWidth <= 0 ? 300.0 : constraints.maxWidth;
          _restyle(
            _style.copyWith(
              depthFocus: _style.depthFocus + details.delta.dx / width,
            ),
          );
        },
        child: card,
      ),
    );
  }

  Widget _lineList() => LayoutBuilder(
    builder: (context, constraints) => ListView.builder(
      key: const ValueKey<String>('lyrics_share_lines_list'),
      controller: _list ??= ScrollController(
        initialScrollOffset: _initialOffset(constraints.maxHeight),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      itemCount: widget.candidates.length,
      itemBuilder: (context, index) {
        final row = _LineChoice(
          key: ValueKey<String>('lyrics_share_line_$index'),
          line: widget.candidates[index],
          selected: _selected.contains(index),
          isKeyLine: _keyLine == index,
          keyButtonKey: ValueKey<String>('lyrics_share_key_$index'),
          first: index == 0,
          last: index == widget.candidates.length - 1,
          onTap: () => _toggle(index),
          onToggleKey: () => _toggleKeyLine(index),
        );
        if (index == _initialSelectedRow) {
          return KeyedSubtree(key: _initialRow, child: row);
        }
        return row;
      },
    ),
  );
}

/// 已选歌词行数胶囊。
class _SelectionCount extends StatelessWidget {
  const _SelectionCount({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = count > 0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      container: true,
      label: '已选 $count/$lyricsShareMaxLines 行',
      excludeSemantics: true,
      child: AnimatedContainer(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: ShapeDecoration(
          color: active
              ? colors.primaryContainer
              : colors.surfaceContainerHigh,
          shape: const StadiumBorder(),
        ),
        child: Text(
          '$count/$lyricsShareMaxLines',
          style: theme.textTheme.labelLarge?.copyWith(
            color: active
                ? colors.onPrimaryContainer
                : colors.onSurfaceVariant,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
    );
  }
}

/// 单行歌词选择项：分段列表样式，选中后整行变成圆角 tonal 色块。
class _LineChoice extends StatelessWidget {
  const _LineChoice({
    super.key,
    required this.line,
    required this.selected,
    required this.isKeyLine,
    required this.keyButtonKey,
    required this.first,
    required this.last,
    required this.onTap,
    required this.onToggleKey,
  });

  final LyricsShareLine line;
  final bool selected;
  final bool isKeyLine;
  final Key keyButtonKey;
  final bool first;
  final bool last;
  final VoidCallback onTap;
  final VoidCallback onToggleKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    const outer = Radius.circular(20);
    const inner = Radius.circular(6);
    final radius = selected
        ? const BorderRadius.all(outer)
        : BorderRadius.vertical(
            top: first ? outer : inner,
            bottom: last ? outer : inner,
          );
    final reshape = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 320);
    final check = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final translation = line.translation;
    final row = MergeSemantics(
      child: Semantics(
        container: true,
        checked: selected,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 10, selected ? 48 : 16, 10),
                child: Row(
                  children: [
                    AnimatedContainer(
                      duration: check,
                      curve: Curves.easeOutCubic,
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: selected ? colors.primary : null,
                        borderRadius: BorderRadius.circular(selected ? 8 : 12),
                        border: selected
                            ? null
                            : Border.all(color: colors.outline, width: 2),
                      ),
                      child: selected
                          ? Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: colors.onPrimary,
                            )
                          : null,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            line.text,
                            textDirection: strongTextDirection(line.text),
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: selected
                                  ? colors.onSecondaryContainer
                                  : colors.onSurface,
                            ),
                          ),
                          if (translation != null) ...[
                            const SizedBox(height: 2),
                            Text(
                              translation,
                              textDirection: strongTextDirection(translation),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: (selected
                                        ? colors.onSecondaryContainer
                                        : colors.onSurfaceVariant)
                                    .withValues(alpha: 0.8),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 2),
      child: AnimatedContainer(
        duration: reshape,
        curve: Curves.easeOutCubic,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: selected
              ? colors.secondaryContainer
              : colors.surfaceContainerLow,
          borderRadius: radius,
        ),
        child: Stack(
          children: [
            row,
            if (selected)
              Positioned(
                right: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: IconButton(
                    key: keyButtonKey,
                    tooltip: isKeyLine ? '取消重点句' : '设为重点句',
                    onPressed: onToggleKey,
                    icon: Icon(
                      isKeyLine
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: isKeyLine
                          ? colors.primary
                          : colors.onSecondaryContainer.withValues(alpha: 0.7),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 样式面板：背景、形状、文字大小/对齐/透明度/字重/字体。
class _StylePane extends StatelessWidget {
  const _StylePane({
    required this.style,
    required this.onChanged,
    this.compact = false,
    this.fontReady = false,
    this.hasTranslation = false,
    required this.onPickFont,
    required this.onResetFont,
  });

  final LyricsCardStyle style;
  final ValueChanged<LyricsCardStyle> onChanged;
  final bool compact;
  final bool fontReady;

  /// 当前已选歌词是否带译文（决定「显示译文」开关是否可用）。
  final bool hasTranslation;
  final VoidCallback onPickFont;
  final VoidCallback onResetFont;

  @override
  Widget build(BuildContext context) {
    final label = Theme.of(context).textTheme.titleSmall?.copyWith(
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    final segmentStyle = compact
        ? const ButtonStyle(
            visualDensity: VisualDensity.compact,
            minimumSize: WidgetStatePropertyAll(Size(0, 36)),
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 6),
            ),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;
    Widget group(String title, Widget choice, {String? trailing}) => Padding(
      padding: EdgeInsets.only(
        bottom: compact ? AppSpacing.sm : AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: compact ? AppSpacing.xs : AppSpacing.sm,
              end: compact ? AppSpacing.xs : AppSpacing.sm,
              bottom: compact ? AppSpacing.xs : AppSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(child: Text(title, style: label)),
                if (trailing != null)
                  Text(
                    trailing,
                    style: label?.copyWith(fontWeight: FontWeight.w700),
                  ),
              ],
            ),
          ),
          choice,
        ],
      ),
    );
    final background = ShareCardBackgroundPicker(
      value: style.background,
      compact: compact,
      onChanged: (value) => onChanged(style.copyWith(background: value)),
    );
    final shape = SegmentedButton<LyricsCardShape>(
      key: const ValueKey<String>('lyrics_share_shape'),
      showSelectedIcon: false,
      expandedInsets: EdgeInsets.zero,
      style: segmentStyle,
      segments: const [
        ButtonSegment(
          value: LyricsCardShape.story,
          label: Text('限时动态'),
          icon: Icon(Icons.crop_portrait),
        ),
        ButtonSegment(
          value: LyricsCardShape.square,
          label: Text('方形'),
          icon: Icon(Icons.crop_square),
        ),
        ButtonSegment(
          value: LyricsCardShape.wide,
          label: Text('宽幅'),
          icon: Icon(Icons.crop_landscape),
        ),
      ],
      selected: {style.shape},
      onSelectionChanged: (value) =>
          onChanged(style.copyWith(shape: value.first)),
    );
    final textScalePercent = '${(style.textScale * 100).round()}%';
    final textScale = A11ySlider(
      key: const ValueKey<String>('lyrics_share_text_size'),
      semanticLabel: '歌词文字大小',
      label: textScalePercent,
      min: LyricsCardStyle.minTextScale,
      max: LyricsCardStyle.maxTextScale,
      value: LyricsCardStyle.normalizeTextScale(style.textScale),
      onChanged: (value) => onChanged(style.copyWith(textScale: value)),
    );
    final blur = SegmentedButton<LyricsCardBlur>(
      key: const ValueKey<String>('lyrics_share_blur'),
      showSelectedIcon: false,
      expandedInsets: EdgeInsets.zero,
      style: segmentStyle,
      segments: const [
        ButtonSegment(value: LyricsCardBlur.light, label: Text('轻')),
        ButtonSegment(value: LyricsCardBlur.mid, label: Text('中')),
        ButtonSegment(value: LyricsCardBlur.heavy, label: Text('重')),
      ],
      selected: {style.backgroundBlur},
      onSelectionChanged: (value) =>
          onChanged(style.copyWith(backgroundBlur: value.first)),
    );
    final depthPercent = '${(LyricsCardStyle.normalizeDepthFocus(style.depthFocus) * 100).round()}%';
    final depthFocus = A11ySlider(
      key: const ValueKey<String>('lyrics_share_depth_focus'),
      semanticLabel: '景深取景位置',
      label: depthPercent,
      min: 0,
      max: 1,
      value: LyricsCardStyle.normalizeDepthFocus(style.depthFocus),
      onChanged: (value) => onChanged(style.copyWith(depthFocus: value)),
    );
    final lineGap = SegmentedButton<LyricsCardLineGap>(
      key: const ValueKey<String>('lyrics_share_line_gap'),
      showSelectedIcon: false,
      expandedInsets: EdgeInsets.zero,
      style: segmentStyle,
      segments: const [
        ButtonSegment(value: LyricsCardLineGap.tight, label: Text('紧凑')),
        ButtonSegment(value: LyricsCardLineGap.normal, label: Text('标准')),
        ButtonSegment(value: LyricsCardLineGap.loose, label: Text('宽松')),
      ],
      selected: {style.lineGap},
      onSelectionChanged: (value) =>
          onChanged(style.copyWith(lineGap: value.first)),
    );
    final translation = SwitchListTile(
      key: const ValueKey<String>('lyrics_share_translation'),
      contentPadding: EdgeInsets.symmetric(
        horizontal: compact ? 4 : 8,
        vertical: 0,
      ),
      dense: true,
      visualDensity: compact ? VisualDensity.compact : null,
      title: Text(
        '显示译文',
        style: Theme.of(context).textTheme.bodyMedium,
      ),
      subtitle: hasTranslation ? null : const Text('当前歌词无译文'),
      value: hasTranslation && style.showTranslation,
      onChanged: hasTranslation
          ? (value) => onChanged(style.copyWith(showTranslation: value))
          : null,
    );
    final align = SegmentedButton<LyricsCardAlign>(
      key: const ValueKey<String>('lyrics_share_align'),
      showSelectedIcon: false,
      expandedInsets: EdgeInsets.zero,
      style: segmentStyle,
      segments: const [
        ButtonSegment(
          value: LyricsCardAlign.start,
          label: Text('侧边'),
          icon: Icon(Icons.format_align_left),
        ),
        ButtonSegment(
          value: LyricsCardAlign.center,
          label: Text('居中'),
          icon: Icon(Icons.format_align_center),
        ),
      ],
      selected: {style.align},
      onSelectionChanged: (value) =>
          onChanged(style.copyWith(align: value.first)),
    );
    final opacityPercent = '${(style.opacity * 100).round()}%';
    final weightLabel = _fontWeightLabel(style.fontWeight);
    final opacity = A11ySlider(
      key: const ValueKey<String>('lyrics_share_opacity'),
      semanticLabel: '歌词透明度',
      label: opacityPercent,
      min: LyricsCardStyle.minOpacity,
      max: LyricsCardStyle.maxOpacity,
      divisions:
          ((LyricsCardStyle.maxOpacity - LyricsCardStyle.minOpacity) * 20)
              .round(),
      value: LyricsCardStyle.normalizeOpacity(style.opacity),
      onChanged: (value) => onChanged(style.copyWith(opacity: value)),
    );
    final weight = A11ySlider(
      key: const ValueKey<String>('lyrics_share_weight'),
      semanticLabel: '歌词字重',
      label: weightLabel,
      min: LyricsCardStyle.minFontWeight.toDouble(),
      max: LyricsCardStyle.maxFontWeight.toDouble(),
      divisions:
          (LyricsCardStyle.maxFontWeight - LyricsCardStyle.minFontWeight) ~/ 100,
      value: LyricsCardStyle.normalizeFontWeight(style.fontWeight).toDouble(),
      onChanged: (value) => onChanged(style.copyWith(fontWeight: value.round())),
    );
    final fontControl = Row(
      children: [
        Expanded(
          child: OutlinedButton.icon(
            key: const ValueKey<String>('lyrics_share_font_pick'),
            style: compact
                ? OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  )
                : null,
            onPressed: onPickFont,
            icon: const Icon(Icons.font_download_outlined, size: 18),
            label: Text(
              style.hasCustomFont ? '更换自定义字体' : '选择自定义字体',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        if (style.hasCustomFont) ...[
          const SizedBox(width: AppSpacing.xs),
          TextButton(
            key: const ValueKey<String>('lyrics_share_font_reset'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: onResetFont,
            child: const Text('恢复默认'),
          ),
        ],
      ],
    );
    final fontStatus = style.hasCustomFont
        ? (fontReady ? '自定义' : '未加载')
        : '跟随应用';
    if (compact) {
      // 矮横屏把文字大小与对齐方式并排，其余样式分组向下滚动，
      // 避免标题被列表底边裁掉一半。
      return ListView(
        key: const ValueKey<String>('lyrics_share_style_list'),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.sm,
          0,
          AppSpacing.sm,
          AppSpacing.xs,
        ),
        children: [
          group('背景', background),
          group('形状', shape),
          if (style.background == LyricsCardBackground.artwork)
            group('背景模糊', blur),
          if (style.background == LyricsCardBackground.depth)
            group('取景', depthFocus, trailing: depthPercent),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: group(
                  '文字大小',
                  textScale,
                  trailing: textScalePercent,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: group('对齐方式', align)),
            ],
          ),
          group('行距', lineGap),
          group('译文', translation),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: group('透明度', opacity, trailing: opacityPercent),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: group('字重', weight, trailing: weightLabel),
              ),
            ],
          ),
          group('字体', fontControl, trailing: fontStatus),
        ],
      );
    }
    return ListView(
      key: const ValueKey<String>('lyrics_share_style_list'),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      children: [
        group('背景', background),
        group('形状', shape),
        if (style.background == LyricsCardBackground.artwork)
          group('背景模糊', blur),
        if (style.background == LyricsCardBackground.depth)
          group('取景', depthFocus, trailing: depthPercent),
        group('文字大小', textScale, trailing: textScalePercent),
        group('对齐方式', align),
        group('行距', lineGap),
        group('译文', translation),
        group('透明度', opacity, trailing: opacityPercent),
        group('字重', weight, trailing: weightLabel),
        group('字体', fontControl, trailing: fontStatus),
      ],
    );
  }
}

String _fontWeightLabel(int value) {
  switch (value) {
    case 300:
      return '细体';
    case 400:
      return '常规';
    case 500:
      return '中等';
    case 600:
      return '半粗';
    case 700:
      return '粗体';
    case 800:
      return '特粗';
    case 900:
      return '黑体';
    default:
      return '$value';
  }
}

/// 背景选择：五个圆角渐变色块，选中项从圆形变形成更大的圆角方块。
class ShareCardBackgroundPicker extends StatelessWidget {
  const ShareCardBackgroundPicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.compact = false,
  });

  final LyricsCardBackground value;
  final ValueChanged<LyricsCardBackground> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final labels = _backgroundLabels;
    final swatches = _backgroundSwatches(colors);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final morph = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 200);
    return Container(
      height: compact ? 44 : 64,
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 6),
      decoration: ShapeDecoration(
        color: colors.surfaceContainerHigh,
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          for (final option in LyricsCardBackground.values)
            Expanded(
              child: Semantics(
                key: ValueKey<String>('lyrics_share_bg_${option.name}'),
                container: true,
                button: true,
                selected: option == value,
                inMutuallyExclusiveGroup: true,
                label: labels[option],
                child: Tooltip(
                  message: labels[option],
                  excludeFromSemantics: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(option),
                    child: SizedBox(
                      height: compact ? 36 : 52,
                      child: Center(
                        child: AnimatedContainer(
                          duration: morph,
                          curve: Curves.easeOutCubic,
                          width: option == value
                              ? (compact ? 32 : 38)
                              : (compact ? 24 : 30),
                          height: option == value
                              ? (compact ? 32 : 38)
                              : (compact ? 24 : 30),
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              option == value ? 14 : 17,
                            ),
                            gradient: swatches[option],
                            border: Border.all(
                              color: option == value
                                  ? colors.primary
                                  : colors.outlineVariant,
                              width: option == value ? 2.5 : 1,
                            ),
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              onTap: () => onChanged(option),
                              child: Center(
                                child: option == value
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 20,
                                        color:
                                            option ==
                                                        LyricsCardBackground.light ||
                                                    option ==
                                                        LyricsCardBackground.quiet
                                            ? const Color(0xFF111111)
                                            : Colors.white,
                                      )
                                    : option == LyricsCardBackground.artwork
                                    ? const Icon(
                                        Icons.image_outlined,
                                        size: 16,
                                        color: Colors.white,
                                      )
                                    : option == LyricsCardBackground.shapes
                                    ? const Icon(
                                        Icons.category_outlined,
                                        size: 16,
                                        color: Colors.white,
                                      )
                                    : null,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

const Map<LyricsCardBackground, String> _backgroundLabels = {
  LyricsCardBackground.artwork: '封面模糊',
  LyricsCardBackground.color: '封面取色',
  LyricsCardBackground.classic: '经典',
  LyricsCardBackground.depth: '景深',
  LyricsCardBackground.quiet: '留白',
  LyricsCardBackground.dark: '深色',
  LyricsCardBackground.light: '浅色',
  LyricsCardBackground.shapes: '多边形',
};

Map<LyricsCardBackground, LinearGradient> _backgroundSwatches(
  ColorScheme colors,
) => {
  LyricsCardBackground.artwork: const LinearGradient(
    colors: [Color(0xFF8E6BBF), Color(0xFF2C5E8C)],
  ),
  LyricsCardBackground.color: LinearGradient(
    colors: [colors.primary, colors.primaryContainer],
  ),
  LyricsCardBackground.classic: const LinearGradient(
    colors: [Color(0xFF5B5A66), Color(0xFFDCD5C9)],
  ),
  LyricsCardBackground.depth: const LinearGradient(
    colors: [Color(0xFF2C7A8C), Color(0xFF12222E)],
  ),
  LyricsCardBackground.quiet: const LinearGradient(
    colors: [Color(0xFFFBF8F1), Color(0xFFE7DFCF)],
  ),
  LyricsCardBackground.dark: const LinearGradient(
    colors: [Color(0xFF2A2A2A), Color(0xFF0E0E0E)],
  ),
  LyricsCardBackground.light: const LinearGradient(
    colors: [Color(0xFFFFFFFF), Color(0xFFE8E4DC)],
  ),
  LyricsCardBackground.shapes: LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      Color.lerp(colors.primary, Colors.black, 0.35)!,
      Color.lerp(colors.tertiary, Colors.black, 0.72)!,
    ],
  ),
};