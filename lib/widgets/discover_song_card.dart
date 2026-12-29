import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';

import '../core/build_flags.dart';
import '../core/theme/app_dimens.dart';
import '../core/theme/motion_constants.dart';
import '../core/utils/app_haptics.dart';
import '../core/utils/artwork_color_extractor.dart';
import '../data/models/song.dart';
import '../providers/player_provider.dart';
import 'discover_carousel_autoplay.dart';
import 'playing_spectrum_indicator.dart';
import 'smart_artwork_image.dart';

/// 发现页推荐区块轮播的几何常量（M3 center-aligned hero 布局）。
///
/// 布局取自 m3.material.io 的 center-aligned hero 规格：居中主位卡占大部分
/// 宽度，左右两侧各露出一条窄卡。全部用 material_ui 的
/// `CarouselView.weighted` + flexWeights 实现，不自绘滚动或贴纸动画。
class DiscoverCarouselMetrics {
  const DiscoverCarouselMetrics._();

  /// 轮播总高（主位大卡高度）。
  static const double heroHeight = 300.0;

  /// 两侧窄卡相对主位卡的高度比例（参考图窄卡明显矮一截）。
  static const double sideCardHeightFactor = 0.82;

  /// flexWeights：两侧窄卡 : 主位大卡 : 两侧窄卡 = 1 : 5 : 1。
  static const List<int> flexWeights = <int>[1, 5, 1];

  /// 每页槽位占视口的比例 = 主卡宽度。
  ///
  /// 取 0.78：主卡占据大部分视口，两侧各留约 11% 让相邻卡露出。
  static const double sideWidthFactor = 0.14;

  /// 主位卡目标宽度占比（决定 PageView 的 viewportFraction）。
  static const double heroWidthFactor = 0.78;

  /// 大卡圆角（M3 hero 用 large 档）。
  static const double heroRadius = 24.0;

  /// 窄卡圆角。
  static const double sideRadius = 16.0;

  /// 末页继续左拉达到「松手查看更多」的拉伸阈值（dp）。
  ///
  /// 与 coverflow 下拉刷新阈值（80dp）同量级：够长到不像误触，
  /// 又不必拖满一屏才出提示。
  static const double seeMorePullThreshold = 96.0;

  /// 「松手查看更多」球的直径（dp）。球心锚定在屏幕右缘与末卡右缘的中点。
  static const double seeMoreBallSize = 56.0;
}

/// 发现页推荐区块的单张歌曲卡。
///
/// 两种形态：
/// - [DiscoverSongCard.hero]（主位大卡）：满幅封面 + 底部渐变 scrim +
///   叠放歌名/歌手 + 播放/收藏按钮；
/// - [DiscoverSongCard.side]（两侧窄卡）：窄条封面，无文字。
///
/// **卡片整体不响应起播**：点卡只做「切到这张」，起播必须点播放按钮
///（[onPlay]）；窄卡点击由轮播的 onTap 处理。
class DiscoverSongCard extends StatefulWidget {
  const DiscoverSongCard.hero({
    super.key,
    required this.song,
    required this.onPlay,
    required this.onFavoriteToggle,
    this.isFavorited = false,
    this.centerT = 1.0,
    this.favoriteActionBuilder,
    this.heroContentWidth,
  })  : isHero = true,
        onTap = null;

  const DiscoverSongCard.side({
    super.key,
    required this.song,
    this.centerT = 0.0,
  })  : isHero = false,
        onPlay = null,
        onFavoriteToggle = null,
        isFavorited = false,
        onTap = null,
        favoriteActionBuilder = null,
        heroContentWidth = null;

  final Song song;

  /// 主位大卡：点「播放」按钮才起播（卡面点击不播放）。
  final VoidCallback? onPlay;

  /// 主位大卡：点右侧收藏按钮切换收藏。
  final VoidCallback? onFavoriteToggle;

  final bool isFavorited;

  /// 主位大卡内容层的固定布局宽度。
  ///
  /// 滑动时卡片自身宽度在连续插值；文字/按钮若跟着拿变化的约束会逐帧重排。
  /// 由轮播按主位宽度算好后传入，内容层始终按同一宽度布局，只做透明度变化。
  /// null = 保持旧行为（按当前卡片宽度约束布局）。
  final double? heroContentWidth;

  /// 自定义右侧收藏段（可选）：专辑卡用它接入 [AlbumFavoriteButton]。
  /// 提供后不再渲染默认的心形按钮，但左侧「播放」段保持不变。
  final Widget Function(BuildContext context, VoidCallback onToggle)?
      favoriteActionBuilder;

  /// true = 主位大卡（带文字与按钮）；false = 两侧窄卡（纯图）。
  final bool isHero;

  /// 卡片离轮播中心的接近度：1 = 完全居中，0 = 完全侧位。
  ///
  /// 用于让**圆角随滚动连续插值**（主卡 24dp → 窄卡 16dp）。
  /// 若按 [isHero] 二选一，宽度在连续变化、圆角却会突然跳变，
  /// 滚动到中途时能明显看出「有遮罩/无遮罩时圆角不一样」。
  final double centerT;

  /// 保留字段位（当前卡面不接点击起播）。
  final VoidCallback? onTap;

  @override
  State<DiscoverSongCard> createState() => _DiscoverSongCardState();
}

class _DiscoverSongCardState extends State<DiscoverSongCard>
    with SingleTickerProviderStateMixin {
  /// 该封面的主色（驱动底部 scrim 与收藏态着色）；null = 尚未取到/取色失败。
  Color? _artworkColor;
  int _colorRequest = 0;

  /// 上一次的形态，用来检测「大卡 → 窄卡」这个需要淡出的方向。

  @override
  void initState() {
    super.initState();
    // 侧位卡不取色：_SideContent 不消费 _artworkColor，省掉 PaletteGenerator 解码
    if (widget.isHero) _loadArtworkColor();
  }

  @override
  void didUpdateWidget(covariant DiscoverSongCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 侧位卡不取色（同上）；hero↔side 切换时按新形态决定是否补取
    if (widget.isHero && !oldWidget.isHero && oldWidget.song.id != widget.song.id) {
      _loadArtworkColor();
    }
    // song 变了且仍是 hero：重新取色
    if (widget.isHero && oldWidget.song.id != widget.song.id) {
      _loadArtworkColor();
    }
  }

  /// 从封面提取主色（复用 ArtworkColorExtractor，自带缓存与失败兜底）。
  ///
  /// 异步落地时用请求序号防串号：连续切卡时只接受最后一次请求的结果。
  void _loadArtworkColor() {
    final request = ++_colorRequest;
    final uri = widget.song.artworkUri;
    if (uri == null || uri.isEmpty) {
      setState(() => _artworkColor = null);
      return;
    }
    unawaited(
      ArtworkColorExtractor.extract(uri, maxDecodeWidth: 96).then((color) {
        if (!mounted || request != _colorRequest) return;
        setState(() => _artworkColor = color);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    final playbackState = context.select<PlayerProvider, (bool, bool)>(
      (provider) {
        final isCurrent = provider.currentSong?.id == widget.song.id;
        return (isCurrent, isCurrent && provider.isPlaying);
      },
    );
    final isCurrentSong = playbackState.$1;
    final isPlaying = playbackState.$2;

    // 圆角随滚动连续插值（sideRadius → heroRadius），不再按 isHero 二选一。
    // 这样宽度变化与圆角变化同步，滚动中途不会出现「圆角突然跳一档」。
    const rSide = DiscoverCarouselMetrics.sideRadius;
    const rHero = DiscoverCarouselMetrics.heroRadius;
    final t = widget.centerT.clamp(0.0, 1.0);
    final radius = rSide + (rHero - rSide) * t;
    // 内容层在主位/侧位切换阈值（0.5）处透明度正好为 0，避免 hero 挂载或
    // 卸载的瞬间文字突现/突消；主位静止时保持完全不透明。
    final contentOpacity = ((t - 0.5) / 0.5).clamp(0.0, 1.0);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        // 播放中不做描边：卡面边缘保持无轮廓，播放态只由频谱标识表达
      ),
      clipBehavior: Clip.antiAlias,
      child: widget.isHero
          ? _HeroContent(
              song: widget.song,
              artworkColor: _artworkColor,
              isCurrentSong: isCurrentSong,
              isPlaying: isPlaying,
              isFavorited: widget.isFavorited,
              contentOpacity: contentOpacity,
              heroContentWidth: widget.heroContentWidth,
              onPlay: widget.onPlay!,
              onFavoriteToggle: widget.onFavoriteToggle!,
              favoriteActionBuilder: widget.favoriteActionBuilder,
            )
          : _SideContent(song: widget.song, isCurrentSong: isCurrentSong,
              colorScheme: colorScheme),
    );
  }
}

/// 主位大卡内容：满幅封面 + 底部取色 scrim + 叠层文字 + 播放/收藏。
class _HeroContent extends StatefulWidget {
  const _HeroContent({
    required this.song,
    required this.artworkColor,
    required this.isCurrentSong,
    required this.isPlaying,
    required this.isFavorited,
    required this.contentOpacity,
    required this.heroContentWidth,
    required this.onPlay,
    required this.onFavoriteToggle,
    this.favoriteActionBuilder,
  });

  final Song song;
  final Color? artworkColor;
  final bool isCurrentSong;
  final bool isPlaying;
  final bool isFavorited;
  final double contentOpacity;
  final double? heroContentWidth;

  final VoidCallback onPlay;
  final VoidCallback onFavoriteToggle;
  final Widget Function(BuildContext context, VoidCallback onToggle)?
      favoriteActionBuilder;

  @override
  State<_HeroContent> createState() => _HeroContentState();
}

class _HeroContentState extends State<_HeroContent>
    with SingleTickerProviderStateMixin {
  /// 遮罩基色的补间（取色到位/换歌时 420ms 插值，避免色值跳变）。
  late ColorTween _tween;
  late AnimationController _colorCtrl;

  @override
  void initState() {
    super.initState();
    _colorCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
      value: 1.0,
    );
    // 初值在 didChangeDependencies 里建：_targetScrim() 需要读 Theme
    _tween = ColorTween();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final target = _targetScrim();
    if (_tween.end == null) {
      _tween = ColorTween(begin: target, end: target);
    }
  }

  @override
  void dispose() {
    _colorCtrl.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _HeroContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = _targetScrim();
    final current = _tween.evaluate(_colorCtrl);
    if (next != current) {
      // 从「当前插值中的颜色」补间到新目标：连续切换也不会跳
      _tween = ColorTween(begin: current, end: next);
      _colorCtrl.forward(from: 0);
    }
  }

  /// 目标遮罩基色：优先用封面主色（更深的一档），没取到色时退回中性 scrim。
  Color _targetScrim() {
    final c = widget.artworkColor;
    if (c == null) return Theme.of(context).colorScheme.scrim;
    final hsl = HSLColor.fromColor(c);
    return hsl
        .withLightness((hsl.lightness * 0.22).clamp(0.0, 0.18))
        .withSaturation((hsl.saturation * 0.75).clamp(0.0, 1.0))
        .toColor();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final song = widget.song;
    final isCurrentSong = widget.isCurrentSong;
    final isPlaying = widget.isPlaying;
    final isFavorited = widget.isFavorited;
    final onPlay = widget.onPlay;
    final onFavoriteToggle = widget.onFavoriteToggle;
    final heroContentWidth = widget.heroContentWidth;
    final content = RepaintBoundary(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        // stretch 而非 start：让子级（含操作条）拿到**确定宽度**。
        // start 是松约束，Row+Expanded/LayoutBuilder 在这里都会拿到 0
        // （实测按钮被压成 2px）。文字本身仍靠 Text 自身左对齐。
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            song.displayName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.start,
            style: textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
              // 压图文字用纯白 + 阴影：不依赖主题亮度，浅色/深色封面都稳
              color: Colors.white,
              shadows: const [
                Shadow(
                    blurRadius: 6,
                    color: Colors.black54,
                    offset: Offset(0, 1)),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            song.artist,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.start,
            style: textTheme.labelLarge?.copyWith(
              color: Colors.white.withValues(alpha: 0.92),
              shadows: const [
                Shadow(
                    blurRadius: 4,
                    color: Colors.black54,
                    offset: Offset(0, 1)),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          // 主操作：播放（起播唯一入口）+ 收藏（直接切换），各占一半。
          // Column 已 stretch → 这里的宽度是确定的，Expanded 均分即可。
          _HeroActionBar(
            isFavorited: isFavorited,
            onPlay: onPlay,
            onFavoriteToggle: onFavoriteToggle,
            favoriteActionBuilder: widget.favoriteActionBuilder,
          ),
        ],
      ),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        SmartArtworkImage(
          artworkUri: song.artworkUri,
          fallbackFilePath: song.localPath,
          songId: song.id,
          size: double.infinity,
          borderRadius: 0,
        ),
        // 底部 scrim：颜色由 AnimatedBuilder 逐帧插值，出现/变色都平滑。
        Positioned.fill(
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _colorCtrl,
              builder: (context, _) {
                final base = _tween.evaluate(_colorCtrl) ?? colorScheme.scrim;
                return DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.transparent,
                        base.withValues(alpha: 0.28),
                        base.withValues(alpha: 0.72),
                        base.withValues(alpha: 0.94),
                      ],
                      stops: const [0.28, 0.50, 0.74, 1.0],
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (isCurrentSong)
          Positioned(
            left: AppSpacing.lg,
            top: AppSpacing.lg,
            child: PlayingSpectrumIndicator(
              color: colorScheme.onInverseSurface,
              size: 16,
              isPlaying: isPlaying,
            ),
          ),
        // 内容层（歌名 + 歌手 + 按钮）。
        //
        // 滑动时卡片宽度在连续插值：内容层改用主位时的固定布局宽度（而不是
        // 随当前宽度变化的 left/right 约束），文字折行与按钮分段因此不会
        // 逐帧重排；卡片变窄时由外层 Container 裁剪，只做透明度淡出。
        Positioned(
          left: AppSpacing.lg,
          right: heroContentWidth == null ? AppSpacing.lg : null,
          width: heroContentWidth,
          bottom: AppSpacing.lg,
          child: Opacity(
            opacity: widget.contentOpacity,
            child: content,
          ),
        ),
      ],
    );
  }
}

/// 大卡底部操作条：**两颗严格等宽的按钮**（播放 / 收藏），各占一半。
///
/// 为什么不用 [M3ESplitButton]：实测 m3e_core 1.1.6 的 split button
/// - `trailingAlignment.geometricCenter` 只改箭头内边距偏移，**不参与宽度分配**
///   （split_button.dart:463）；
/// - `customSize.width` 不被 `leadingCustomSize` 读取（336-483 行）。
/// 两段宽度由 token 固定，外部无法做到 1:1。
///
/// 宽度来源：父级 Column 已设为 `CrossAxisAlignment.stretch`，本组件拿到的
/// constraints.maxWidth 即卡片内容区真实宽度（实测大卡 252dp）。用
/// `Expanded` 均分即可精确 1:1，且不依赖视口推算（之前按视口算会溢出）。
/// 过渡帧可能给出极小宽度（实测 12dp），此时用 FittedBox 等比兜底，
/// 保证按钮始终可点、绝不溢出。
class _HeroActionBar extends StatelessWidget {
  const _HeroActionBar({
    required this.isFavorited,
    required this.onPlay,
    required this.onFavoriteToggle,
    this.favoriteActionBuilder,
  });

  final bool isFavorited;
  final VoidCallback onPlay;
  final VoidCallback onFavoriteToggle;
  final Widget Function(BuildContext context, VoidCallback onToggle)?
      favoriteActionBuilder;

  static const double _height = 48.0;
  static const double _gap = 8.0;

  /// 低于该宽度时整体等比缩小（防过渡帧/极窄布局把按钮压成 2dp）。
  static const double _minUsable = 96.0;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth.isFinite ? c.maxWidth : _minUsable;
          if (w >= _minUsable) return _buildRow(context);
          return FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: _minUsable,
              height: _height,
              child: _buildRow(context),
            ),
          );
        },
      ),
    );
  }

  /// 两段等宽按钮行（父级宽度已确定）。
  Widget _buildRow(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    Widget segment({
      required Widget child,
      required Color bg,
      required VoidCallback onPressed,
    }) {
      return Expanded(
        child: SizedBox(
          height: _height,
          child: DiscoverPressableSegment(
            background: bg,
            onPressed: onPressed,
            child: child,
          ),
        ),
      );
    }

    return Row(
      children: [
        // 左半：播放（起播唯一入口）
        segment(
          bg: colorScheme.primary,
          onPressed: onPlay,
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.play_arrow, size: 20),
              SizedBox(width: 4),
              Text('播放'),
            ],
          ),
        ),
        const SizedBox(width: _gap),
        // 右半：收藏（直接切换，不弹菜单）。专辑卡用自定义段接管收藏。
        if (favoriteActionBuilder != null)
          Expanded(
            child: SizedBox(
              height: _height,
              child: favoriteActionBuilder!(context, onFavoriteToggle),
            ),
          )
        else
          segment(
            bg: isFavorited
                ? colorScheme.primary
                : colorScheme.primary.withValues(alpha: 0.85),
            onPressed: onFavoriteToggle,
            child: Icon(
              isFavorited ? Icons.favorite : Icons.favorite_border,
              size: 22,
            ),
          ),
      ],
    );
  }
}
/// 带按压反馈的操作按钮段（播放 / 收藏）。
///
/// 反馈三层，参考深色模式控件的观感：
/// 1. **缩放**：按下 0.96、松手回弹（交互弹簧 kSpatialFast，P2-3：stiffness 800 /
///    阻尼比 0.6，按下与回弹同一根 350ms SpringCurve，松手自带轻微过冲）；
/// 2. **提亮**：按下时叠一层 onPrimary 12% 的白，暗色主题下尤其明显；
/// 3. **水波**：InkWell 自带 splash（用 clip 保持胶囊圆角）。
///
/// 不用 M3EFilledButton：它的按压只改圆角/内边距（m3e 的 pressedRadius
/// 形变），在纯色胶囊上没有「按下去」的体感，也不便叠加自定义缩放。
class DiscoverPressableSegment extends StatefulWidget {
  const DiscoverPressableSegment({
    super.key,
    required this.background,
    required this.onPressed,
    required this.child,
  });

  final Color background;
  final VoidCallback onPressed;
  final Widget child;

  @override
  State<DiscoverPressableSegment> createState() =>
      _DiscoverPressableSegmentState();
}

class _DiscoverPressableSegmentState extends State<DiscoverPressableSegment> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    const height = _HeroActionBar._height;
    final radius = BorderRadius.circular(height / 2);
    // 卡片按压走交互弹簧（P2-3）：kSpatialFast 350ms；减弱动态效果时直落终态。
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);

    return AnimatedScale(
      scale: _pressed ? 0.96 : 1.0,
      duration: reduceMotion
          ? Duration.zero
          : M3ExpressiveMotion.kSpatialFastDuration,
      curve: M3ExpressiveMotion.kSpatialFastCurve,
      child: Material(
        color: widget.background,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: radius,
          onTap: () {
            AppHaptics.click(HapticCategory.listItem);
            widget.onPressed();
          },
          onHighlightChanged: (v) {
            if (v != _pressed) setState(() => _pressed = v);
          },
          // 按压提亮：叠在 InkWell 的 highlightColor 上，深浅色都可见
          highlightColor: colorScheme.onPrimary.withValues(alpha: 0.12),
          splashColor: colorScheme.onPrimary.withValues(alpha: 0.16),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  color: colorScheme.onPrimary,
                  fontWeight: FontWeight.w500,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(color: colorScheme.onPrimary, size: 20),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 两侧窄卡内容：纯封面 + 轻压暗。
class _SideContent extends StatelessWidget {
  const _SideContent({
    required this.song,
    required this.isCurrentSong,
    required this.colorScheme,
  });

  final Song song;
  final bool isCurrentSong;
  final ColorScheme colorScheme;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        SmartArtworkImage(
          artworkUri: song.artworkUri,
          fallbackFilePath: song.localPath,
          songId: song.id,
          size: double.infinity,
          borderRadius: 0,
        ),
        if (!isCurrentSong)
          Positioned.fill(
            child: ColoredBox(
              color: colorScheme.surface.withValues(alpha: 0.25),
            ),
          ),
      ],
    );
  }
}

/// 发现页推荐区块的 center-aligned hero 轮播容器。
///
/// 交互对齐参考图：
/// - 左右滑动切换主位卡；
/// - **点窄卡 = 切到该卡**（不播放）；点主位卡不播放，必须点卡片内的
///   「播放」按钮（见 [DiscoverSongCard]）；
/// - 末页继续左拉：右缘出「松手查看更多」提示，达到阈值松手触发
///   [onSeeMore]（见 [_DiscoverSongCarouselState._onDragEnd]）；
/// - 卡下显示「当前/总数 · 操作提示」。
class DiscoverSongCarousel extends StatefulWidget {
  const DiscoverSongCarousel({
    super.key,
    required this.songs,
    required this.onPlay,
    this.onFavoriteToggle,
    this.favoriteActionBuilder,
    this.regionKey,
    this.onSeeMore,
    this.autoPlayCoordinator,
  });

  final List<Song> songs;

  /// 起播回调（仅由卡片内播放按钮触发）。
  final void Function(int index) onPlay;

  /// 收藏切换回调（index 为该曲在主位卡中的下标）。
  final void Function(int index)? onFavoriteToggle;

  /// 自定义主位卡右侧收藏段（可选），index 为主位卡下标。
  final Widget Function(
    BuildContext context,
    int index,
    VoidCallback onToggle,
  )? favoriteActionBuilder;

  final String? regionKey;

  /// 末页继续左拉达到阈值并松手时触发（打开「查看全部」详情页）。
  ///
  /// null = 不启用末页左拉提示（调用方不需要时留空）。
  final VoidCallback? onSeeMore;

  /// 发现页轮播自动切换协调器：传了就只允许「当前视口内第一个可见轮播」
  /// 自动切卡；null 保持独立轮播（组件单测/复用场景）。
  final DiscoverCarouselAutoPlayCoordinator? autoPlayCoordinator;

  @override
  State<DiscoverSongCarousel> createState() => _DiscoverSongCarouselState();
}

class _DiscoverSongCarouselState extends State<DiscoverSongCarousel>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  /// 自动轮播间隔：10 秒切一张。
  static const Duration _autoPlayInterval = Duration(seconds: 10);

  /// 自动轮播定时器（一次性，动画完成后续计下一个 10 秒）。
  Timer? _autoPlayTimer;

  /// 自动轮播代次：每次重启/取消都递增；旧的到点回调或动画完成回调
  /// 发现代次已变就放弃，避免用户操作与自动翻页互相穿插。
  int _autoPlayEpoch = 0;

  /// 用户是否正在拖拽（拖拽期间不自动切，避免和手势打架）。
  bool _isDragging = false;

  /// App 是否在前台。
  bool _appActive = true;

  /// TickerMode 是否启用（页面不可见/被覆盖时为 false）；缓存在依赖变化时
  /// 更新，避免在定时器回调里读上下文。
  bool _tickerModeEnabled = true;

  /// 分页控制器。
  ///
  /// `viewportFraction = heroWidthFactor`：**每页槽位就是主卡宽度**，
  /// 两侧留出的空档让相邻卡露出边缘。侧位卡在槽位内按比例缩小，
  /// 尺寸变化是**真实布局变化**（不是只看效果不改布局的 Transform），
  /// 所以圆角、文字、点击区域都跟着连续变化。
  late final PageController _page = PageController(
    viewportFraction: DiscoverCarouselMetrics.heroWidthFactor,
  );

  /// 当前主位卡索引（0 基，对应歌曲下标）。
  int _current = 0;

  /// 是否已做过首帧定位。
  bool _didInitialJump = false;

  /// 末页左拉提示的拉伸进度（0 = 收起，1 = 达到「松手查看更多」阈值）。
  ///
  /// 用 ValueNotifier 而不是 setState：拖拽逐帧只更新它，提示胶囊自己
  /// 订阅重建，不牵动 PageView 与整棵轮播子树。
  final ValueNotifier<double> _pullT = ValueNotifier<double>(0.0);

  /// 拉伸进度是否已达阈值：用于「跨过阈值」的一次性震动反馈
  ///（来回拖只会在上升沿震一次，避免逐帧连震）。
  bool _armed = false;

  /// 松手未达阈值时提示的淡出动画（跟手进度回落到 0）。
  late final AnimationController _hintSettle;

  /// 当前淡出补间（松手回落期间 [_hintSettle] 驱动 [_pullT] 递减）。
  Animation<double>? _hintFade;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.autoPlayCoordinator?.addListener(_onCoordinatorChanged);
    widget.autoPlayCoordinator?.attach(this, _measureRect);
    _hintSettle = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
      value: 0.0,
    );
    _hintSettle.addListener(() {
      final fade = _hintFade;
      if (fade != null) _pullT.value = fade.value;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    _tickerModeEnabled = enabled;
    _syncAutoPlay();
  }

  @override
  void didUpdateWidget(covariant DiscoverSongCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.autoPlayCoordinator != widget.autoPlayCoordinator) {
      oldWidget.autoPlayCoordinator?.removeListener(_onCoordinatorChanged);
      oldWidget.autoPlayCoordinator?.detach(this);
      widget.autoPlayCoordinator?.addListener(_onCoordinatorChanged);
      widget.autoPlayCoordinator?.attach(this, _measureRect);
      _syncAutoPlay();
    }
    if (oldWidget.songs.length != widget.songs.length) {
      _current = 0;
      // 曲目数量变了，页码可能越界，回第一页
      if (_page.hasClients) _page.jumpToPage(0);
      _restartAutoPlay();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _appActive) return;
    _appActive = active;
    _syncAutoPlay();
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    _syncAutoPlay();
  }

  /// 是否允许自动轮播。
  bool get _canAutoPlay =>
      widget.songs.length > 1 &&
      mounted &&
      _appActive &&
      !_isDragging &&
      _tickerModeEnabled &&
      !(widget.autoPlayCoordinator?.paused ?? false) &&
      (widget.autoPlayCoordinator == null ||
          widget.autoPlayCoordinator!.isActive(this));

  /// 测量自身在全局坐标下的矩形，供协调器判断是否在当前视口内。
  Rect? _measureRect() {
    if (!mounted) return null;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 门控状态变化（前台/拖拽/可见性/协调器归属）时同步计时器。
  /// 只有从「不允许」变成「允许」才启动新的 10 秒倒计时；门控保持允许时
  /// 不因无关依赖变化重置 CD。
  bool _autoPlayAllowedLast = false;
  void _syncAutoPlay() {
    final allowed = _canAutoPlay;
    if (allowed == _autoPlayAllowedLast) return;
    _autoPlayAllowedLast = allowed;
    if (allowed) {
      _restartAutoPlay();
    } else {
      _cancelAutoPlay();
    }
  }

  /// 取消当前倒计时并作废旧代次（旧动画完成回调/到点回调不再生效）。
  void _cancelAutoPlay() {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    _autoPlayEpoch++;
  }

  /// 重启自动轮播：取消旧的并重新计满 10 秒。
  void _restartAutoPlay() {
    _cancelAutoPlay();
    if (!_canAutoPlay) return;
    _scheduleAutoPlayTick(_autoPlayEpoch);
  }

  void _scheduleAutoPlayTick(int epoch) {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = Timer(_autoPlayInterval, () {
      _autoPlayTimer = null;
      if (epoch != _autoPlayEpoch || !_canAutoPlay || !_page.hasClients) {
        return;
      }
      // 到末尾循环回第一张
      final next = (_current + 1) % widget.songs.length;
      _autoAdvanceToPage(next, epoch);
    });
  }

  void _autoAdvanceToPage(int index, int epoch) {
    final animation = _page.animateToPage(
      index,
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOutCubic,
    );
    unawaited(animation.whenComplete(() {
      // 用户拖拽/切换可见性会让代次失效，此时不再续计下一个 10 秒。
      if (epoch != _autoPlayEpoch || !_canAutoPlay) return;
      _scheduleAutoPlayTick(epoch);
    }));
  }

  // ---- 末页左拉「松手查看更多」 ----

  /// 拖拽开始：收起提示并停掉淡出动画（松手后重新按拉伸量出）。
  void _onDragStart() {
    _hintSettle.stop();
    _armed = false;
    _pullT.value = 0.0;
  }

  /// 拖拽中：离开末页边界时按滚动增量回退进度（跟手回缩，不瞬移）。
  ///
  /// 钳制物理下越界时 pixels 不动、进度由 OverscrollNotification 累计；
  /// 用户反向（右滑）时 pixels 回落进范围、按增量逐帧扣减 —— 卡片平滑
  /// 缩回原位，而不是瞬间弹回（真机「左滑途中右滑瞬移」的修复）。
  void _onDragMove(ScrollUpdateNotification n) {
    final metrics = n.metrics;
    if (metrics.pixels >= metrics.maxScrollExtent) return;
    final delta = n.scrollDelta ?? 0; // <0 = 向右回拖
    if (delta < 0 && _pullT.value > 0) {
      _pullT.value =
          (_pullT.value + delta / DiscoverCarouselMetrics.seeMorePullThreshold)
              .clamp(0.0, 1.0);
    }
  }

  /// 越界拉伸：末页继续左拉时按位移累计成 0..1 进度（来回拖都跟手）。
  ///
  /// **按符号累计**（左拉 overscroll<0 加、右拉 overscroll>0 减）：
  /// 钳制物理下越界期间 pixels 不动、左右方向都由 OverscrollNotification
  /// 携带原始位移 —— 右滑能逐帧回退，卡片平滑缩回，不瞬移。
  /// 累计值同时驱动两件事：
  /// - 球的跟手缩放 / morph（见 _SeeMoreBall）；
  /// - 外层 Transform 把末卡真的左移同样的距离（「卡片跟手」）。
  ///
  /// 不按 dragDetails 过滤：本设备输入管道部分 Overscroll 通知的
  /// dragDetails 为 null（见 m3e_pull_to_refresh_fixed 的同款修复），
  /// 过滤掉会丢掉真实拖拽；滚轮在边界不派发任何通知，不会误触发。
  void _onOverscroll(OverscrollNotification n) {
    final metrics = n.metrics;
    if (metrics.pixels < metrics.maxScrollExtent) return;
    final t = _pullT.value +
        n.overscroll / DiscoverCarouselMetrics.seeMorePullThreshold;
    _pullT.value = t.clamp(0.0, 1.0);
    // 跨过阈值：震动一次（上升沿），球同步 morph 成十二边形（见 _SeeMoreBall）。
    final armed = _pullT.value >= 1.0;
    if (armed == _armed) return;
    _armed = armed;
    if (armed && widget.onSeeMore != null) {
      AppHaptics.click(HapticCategory.listItem);
    }
  }

  /// 拖拽结束：达到阈值松手 = 打开「查看更多」；未达 = 球回弹淡出。
  ///
  /// 震动已在跨过阈值时给过（见 [_onDragMove]），这里不再重复。
  /// 球在拖拽期间锚定在右缘跟手缩放（卡片跟着手指走），拖拽本身就是
  /// 可视时刻；松手后立即回弹，不额外停留。
  void _onDragEnd() {
    if (widget.onSeeMore == null) return;
    if (_pullT.value >= 1.0) {
      _pullT.value = 0.0;
      widget.onSeeMore!();
      return;
    }
    // easeOutCubic 缓动：卡片平滑回位（跟手进度随缓动回落），不瞬移
    _hintFade = Tween<double>(begin: _pullT.value, end: 0.0)
        .animate(CurvedAnimation(parent: _hintSettle, curve: Curves.easeOutCubic));
    _hintSettle.forward(from: 0.0);
  }

  @override
  void dispose() {
    widget.autoPlayCoordinator?.removeListener(_onCoordinatorChanged);
    widget.autoPlayCoordinator?.detach(this);
    _cancelAutoPlay();
    _hintSettle.dispose();
    _pullT.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _page.dispose();
    super.dispose();
  }

  /// 滑到指定页。
  void _goToPage(int index, {bool fromAutoPlay = false}) {
    if (!_page.hasClients) return;
    if (fromAutoPlay) {
      final epoch = _autoPlayEpoch;
      final animation = _page.animateToPage(
        index,
        // 自动轮播用稍长的动画更柔和；用户操作保持干脆。
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeOutCubic,
      );
      unawaited(animation.whenComplete(() {
        if (epoch != _autoPlayEpoch || !_canAutoPlay) return;
        _scheduleAutoPlayTick(epoch);
      }));
    } else {
      _restartAutoPlay();
      _page.animateToPage(
        index,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final songs = widget.songs;
    if (songs.isEmpty) return const SizedBox.shrink();

    _settleInitialIndex();

    // **用 PageView 实现「矩形连贯变化」**。
    //
    // 弃用 `CarouselView.weighted` 的原因：它靠 flexWeights 离散分配宽度，
    // 权重一变布局瞬间重排（284 ↔ 44 之间没有插值），无论怎么加淡入淡出，
    // 卡片矩形都是硬跳。
    //
    // 这里改用 PageView：
    // - `viewportFraction` 给侧位卡一个窄槽位，相邻页自然露出边缘；
    // - `page` 是**连续量**（整数=页、小数=页间进度），每张卡按
    //   `|index - page|` 逐帧插值宽 / 高 / 圆角 → 矩形连续变形；
    // - `PageScrollPhysics` 天然按页吸附，不会一划连跳好几张。
    //
    // 末页继续左拉的「卡片跟手」：钳制物理下 pixels 不动，由
    // OverscrollNotification 累计越界量，再在外层用 Transform 把 PageView
    // 平移同样的距离 —— 末卡真的跟着手指左移，松手回弹（Transform 随
    // 进度回落）。球锚定在「屏幕右缘与末卡右缘」的中点（见下方 Stack）。
    // RepaintBoundary：轮播逐帧变化时，只重绘这块区域，
    // 不牵连发现页其它区块（标题、按钮、其它推荐行）参与重绘。
    final carousel = RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final vw = constraints.maxWidth;
          if (widget.autoPlayCoordinator != null) {
            // 尺寸/约束变化（旋转、分栏、字体缩放等）后帧末重算归属。
            widget.autoPlayCoordinator!.scheduleUpdate();
          }
          // 主位内容层固定布局宽度：卡片宽度插值期间文字不重新折行。
          final heroContentWidth = math.max(
            0.0,
            vw * DiscoverCarouselMetrics.heroWidthFactor -
                2 * AppSpacing.xs -
                2 * AppSpacing.lg,
          );
          // 末卡右缘：视口居中 + hero 槽位半宽（viewportFraction 布局）
          final cardRight =
              vw / 2 + vw * DiscoverCarouselMetrics.heroWidthFactor / 2;
          final halfBall = DiscoverCarouselMetrics.seeMoreBallSize / 2;
          return SizedBox(
            height: DiscoverCarouselMetrics.heroHeight,
            // 监听用户拖拽：拖拽期间暂停自动轮播，松手后重新计时，
            // 避免「刚滑完就自动跳」或手势与自动翻页打架。
            // 同一组监听还负责末页左拉「松手查看更多」的跟手进度（见
            // _onDragStart / _onDragMove / _onOverscroll / _onDragEnd）。
            child: Stack(
              children: [
                NotificationListener<ScrollStartNotification>(
                  onNotification: (n) {
                    if (n.dragDetails != null) {
                      _isDragging = true;
                      _syncAutoPlay();
                      _onDragStart();
                    }
                    return false;
                  },
                  child: NotificationListener<ScrollUpdateNotification>(
                    onNotification: (n) {
                      _onDragMove(n);
                      return false;
                    },
                    child: NotificationListener<OverscrollNotification>(
                      onNotification: (n) {
                        _onOverscroll(n);
                        return false;
                      },
                      child: NotificationListener<ScrollEndNotification>(
                        onNotification: (n) {
                          if (_isDragging) {
                            _isDragging = false;
                            _syncAutoPlay();
                            _onDragEnd();
                          }
                          return false;
                        },
                      child: AnimatedBuilder(
                        // 跟手左移：累计的越界量（0..阈值）直接平移 PageView，
                        // 末卡真的跟着手指走（钳制物理下 pixels 不动，用 Transform 补）
                        animation: _pullT,
                        builder: (context, child) => Transform.translate(
                          offset: Offset(
                            -_pullT.value *
                                DiscoverCarouselMetrics.seeMorePullThreshold,
                            0,
                          ),
                          child: child,
                        ),
                        child: PageView.builder(
            controller: _page,
            physics: const PageScrollPhysics(),
            itemCount: songs.length,
            onPageChanged: (i) {
              if (i != _current) setState(() => _current = i);
            },
            itemBuilder: (context, index) {
          return AnimatedBuilder(
            animation: _page,
            builder: (context, _) {
              // 连续页面位置（未挂载时回落到当前主位）
              final double page =
                  (_page.hasClients && _page.position.hasContentDimensions)
                      ? (_page.page ?? _current.toDouble())
                      : _current.toDouble();
              // 0 = 正在中心；1 = 偏离一整页
              final delta = (index - page).abs().clamp(0.0, 1.0);
              final t = 1.0 - delta; // 1 → 中心，0 → 完全侧位

              // 槽位已是主卡宽度；侧位卡在槽位内**按比例缩小**，
              // 缩小是真实布局尺寸变化（FractionallySizedBox 会改子级约束），
              // 因此宽 / 高 / 圆角都随 t 连续变化，得到矩形的连贯过渡。
              const sideF = DiscoverCarouselMetrics.sideWidthFactor;
              final widthFactor = sideF + (1.0 - sideF) * t;
              const hSide = DiscoverCarouselMetrics.sideCardHeightFactor;
              final heightFactor = hSide + (1.0 - hSide) * t;

              // 过半才渲染主位内容，避免文字在窄槽里被挤压变形
              final isHero = index == _current && t >= 0.5;

              return Center(
                child: FractionallySizedBox(
                  widthFactor: widthFactor,
                  heightFactor: heightFactor,
                  child: _cardFor(
                    songs[index],
                    index,
                    isHero,
                    t,
                    heroContentWidth: heroContentWidth,
                  ),
                ),
              );
            },
          );
        },
                      ),
                      ),
                    ),
                  ),
                ),
                ),
                if (widget.onSeeMore != null)
                  AnimatedBuilder(
                    // 球心锚点随卡片平移实时重算：始终居中于屏幕右缘与
                    // 末卡右缘（跟手左移后）的中点
                    animation: _pullT,
                    builder: (context, _) {
                      // t=0 时不挂球子树：Opacity(opacity:0) 仍每帧 saveLayer
                      //（离屏渲染整棵球 + ClipPath 多边形路径），常驻会在
                      // 垂直滚动每一帧为看不见的球做层化合成。
                      if (_pullT.value <= 0) return const SizedBox.shrink();
                      final cardRightNow =
                          cardRight - _pullT.value * DiscoverCarouselMetrics.seeMorePullThreshold;
                      final centerXNow = (vw + cardRightNow) / 2;
                      return Positioned(
                        // 球右缘 = 球心 + 半径：right = vw - centerX - halfBall
                        right: (vw - centerXNow - halfBall)
                            .clamp(2.0, double.infinity),
                        top: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: _SeeMoreBall(progress: _pullT),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );

    if (kTvBuild) {
      return DpadRegion(
        memoryKey: widget.regionKey ?? 'discover-carousel',
        child: carousel,
      );
    }
    return carousel;
  }

  /// 首帧定位：PageView 从第 1 首开始即可。
  ///
  /// 不需要任何补偿：两侧邻居由 PageView 按 viewportFraction 自行露出，
  /// 不存在 `CarouselView.weighted` 那种「首项之前没有已布局节点」的缺陷。
  void _settleInitialIndex() {
    if (_didInitialJump) return;
    _didInitialJump = true;
    _current = 0;
  }

  /// 构建单张卡。宽高已由外层 `FractionallySizedBox` 连续插值决定，
  /// 这里只负责内容与点击。
  ///
  /// [centerT] = 离中心的接近度（1=居中、0=侧位），透传给卡片用于
  /// 圆角连续插值，保证圆角与宽度同步变化。
  Widget _cardFor(
    Song song,
    int index,
    bool isHero,
    double centerT, {
    double? heroContentWidth,
  }) {
    Widget content = isHero
        ? DiscoverSongCard.hero(
            key: ValueKey('card-${song.id}'),
            song: song,
            centerT: centerT,
            heroContentWidth: heroContentWidth,
            onPlay: () => widget.onPlay(index),
            onFavoriteToggle: () => widget.onFavoriteToggle?.call(index),
            favoriteActionBuilder: widget.favoriteActionBuilder == null
                ? null
                : (context, onToggle) =>
                    widget.favoriteActionBuilder!(context, index, onToggle),
          )
        : DiscoverSongCard.side(
            key: ValueKey('card-${song.id}'),
            song: song,
            centerT: centerT,
          );

    // 点非主位卡 = 翻到该卡（起播只走卡内「播放」按钮）。
    if (!isHero) {
      content = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            AppHaptics.click(HapticCategory.listItem);
            _goToPage(index);
          },
          child: content,
        ),
      );
    }

    Widget card = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      child: content,
    );
    if (kTvBuild) {
      card = DpadFocusable(
        key: ValueKey('discover-carousel-card-$index'),
        onSelect: () {
          if (index != _current) {
            _goToPage(index);
            return;
          }
          widget.onPlay(index);
        },
        child: card,
      );
    }
    return card;
  }
}

/// 末页继续左拉时「拉出」的球（MD3E 风格），锚定在屏幕右缘与末卡右缘的中点。
///
/// - 位置固定（不随手指移动）：球心 = (屏幕右缘 + 末卡右缘) / 2，垂直居中；
/// - 大小跟手动态缩放：scale 0.55 → 1.1，拉得越长球越大；
/// - 形变（用上 m3e shapes 引擎）：常态 = 圆角六边形球，跨过阈值瞬间 morph
///   成圆角十二边形球（边数翻倍、更接近圆），回落阈值以下再 morph 回去；
/// - 颜色随拉伸进度从 secondaryContainer 过渡到 primary（就绪态）；
/// - 只作提示展示：点击不接动作，动作由松手触发（见
///   [_DiscoverSongCarouselState._onDragEnd]），外层包 IgnorePointer。
class _SeeMoreBall extends StatefulWidget {
  const _SeeMoreBall({required this.progress});

  /// 拉伸进度（0..1），由轮播 State 的 ValueNotifier 驱动。
  final ValueListenable<double> progress;

  @override
  State<_SeeMoreBall> createState() => _SeeMoreBallState();
}

class _SeeMoreBallState extends State<_SeeMoreBall>
    with SingleTickerProviderStateMixin {
  /// 常态：圆角六边形球。
  late final RoundedPolygon _poly6 = RoundedPolygon.fromVerticesNum(
    6,
    rounding: const CornerRounding(radius: 0.42, smoothing: 0.5),
  );

  /// 就绪：圆角十二边形球（边数翻倍、轮廓更圆润）。
  late final RoundedPolygon _poly12 = RoundedPolygon.fromVerticesNum(
    12,
    rounding: const CornerRounding(radius: 0.42, smoothing: 0.5),
  );

  /// 6 → 12 边形的 morph 插值器（构造时完成曲线匹配，之后只按进度插值）。
  late final Morph _morph = Morph(_poly6, _poly12);

  /// 形变进度（0 = 六边形，1 = 十二边形）：跨过阈值 forward 到 1 停住，
  /// 回落阈值以下 reverse 回 0。
  late final AnimationController _shape = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: 0.0,
  );

  /// forward 段缓动（easeOutBack 微过冲，形态「啵」一下到位）。
  late final Animation<double> _shapeCurve =
      CurvedAnimation(parent: _shape, curve: Curves.easeOutBack);

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_onProgress);
  }

  /// 进度变化：跨过阈值（上升沿）morph 到十二边形；回落阈值以下 morph 回六边形。
  void _onProgress() {
    final armed = widget.progress.value >= 1.0;
    if (armed && _shape.value == 0.0 && !_shape.isAnimating) {
      _shape.forward();
    } else if (!armed && _shape.value > 0.0) {
      _shape.reverse();
    }
  }

  @override
  void dispose() {
    widget.progress.removeListener(_onProgress);
    _shape.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: Listenable.merge([widget.progress, _shape]),
      builder: (context, _) {
        final t = widget.progress.value.clamp(0.0, 1.0);
        final bg = Color.lerp(cs.secondaryContainer, cs.primary, t)!;
        final fg = Color.lerp(cs.onSecondaryContainer, cs.onPrimary, t)!;
        final ball = Container(
          width: DiscoverCarouselMetrics.seeMoreBallSize,
          height: DiscoverCarouselMetrics.seeMoreBallSize,
          decoration: BoxDecoration(color: bg),
          child: Icon(Icons.chevron_right, color: fg, size: 28),
        );
        return Opacity(
          // 一有拉伸就出现（0.25 起），拉满完全不透明
          opacity: t == 0.0 ? 0.0 : (0.25 + 0.75 * t),
          child: Transform.scale(
            // 跟手缩放：拉得越长球越大
            scale: 0.55 + 0.55 * t,
            child: ClipPath(
              clipper: _PolygonMorphClipper(_morph, _shapeCurve),
              child: ball,
            ),
          ),
        );
      },
    );
  }
}

/// 「松手查看更多」球的动态裁形：把 [Morph] 按进度插值出的路径
///（多边形自身坐标系，bounds ≈ (-1,-1)-(1,1)）缩放贴合到实际 size。
class _PolygonMorphClipper extends CustomClipper<Path> {
  _PolygonMorphClipper(this.morph, this.shape);

  /// 6 → 12 边形的 morph 插值器。
  final Morph morph;

  /// 形变进度（0 = 六边形，1 = 十二边形）。
  final Animation<double> shape;

  @override
  Path getClip(Size size) {
    final path = morph.toPath(progress: shape.value);
    // 单位圆 bounds(-1,-1)-(1,1) → (0,0)-(size)。
    //
    // **矩阵乘法顺序是这里唯一的坑**：multiply 是「左乘」，链式
    // `I..multiply(T)..multiply(S)` 才得到 T·S（先缩放、后平移）；
    // 写成 `I..multiply(S)..multiply(T)` 会得到 S·T —— 先平移再缩放，
    // 路径被甩到盒外，整球裁成空白（真机「球不可见」多轮的根因，
    // widget 树断言测不出来，必须钉路径 bounds）。
    final matrix = Matrix4.identity()
      ..multiply(
        Matrix4.translationValues(size.width / 2, size.height / 2, 0),
      )
      ..multiply(Matrix4.diagonal3Values(size.width / 2, size.height / 2, 1));
    return Path.from(path).transform(matrix.storage);
  }

  @override
  bool shouldReclip(_PolygonMorphClipper old) =>
      old.shape.value != shape.value;
}
