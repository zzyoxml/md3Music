import 'package:cached_network_image/cached_network_image.dart';
import 'package:dpad/dpad.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';

/// TV 详情页左侧 MD3E 主视觉栏（歌单 / 专辑 / 发现页详情共用）。
///
/// 面板为实色 surfaceContainer（不使用渐变背景或渐变装饰图）；主封面与
/// 最多 3 首歌曲小封面直接以 m3e_core 原生 [Shapes] 裁切，无封面时用实色
/// 占位 + 音符图标。顶部承载返回钮与可选工具栏（顶栏操作按钮），底部由
/// 调用方注入「播放全部 / 随机播放」等操作。封面区域全部是装饰：不进语义树、
/// 不接收焦点；左栏内容可纵向滚动，1.3× 字号与长标题不溢出。
class TvDetailHeroRail extends StatelessWidget {
  const TvDetailHeroRail({
    super.key,
    this.keyPrefix = 'tv-playlist',
    required this.title,
    required this.kicker,
    required this.metadata,
    required this.onBack,
    this.artworkUri,
    this.songArtworkUris = const [],
    this.mainShape = Shapes.c4SidedCookie,
    this.toolbar,
    this.actions,
    this.description,
    this.descriptionLabel = '介绍',
    this.descriptionDebugLabel,
    this.details,
  });

  /// 测试 / 调试用稳定 key 前缀；默认保持歌单页既有的 `tv-playlist` 口径。
  final String keyPrefix;
  final String title;
  final String kicker;
  final String metadata;
  final VoidCallback onBack;
  final String? artworkUri;
  final List<String?> songArtworkUris;

  /// 主封面与最多 3 首歌曲封面都使用等大的 M3E 原生 [Shapes]。
  /// 第 2~4 张固定使用 flower / sunny / circle 形状。
  final Shapes mainShape;

  /// 顶栏操作按钮区（放在返回 / 标题之下），由调用方提供可聚焦控件。
  final Widget? toolbar;

  /// 主操作区（播放全部 / 随机播放等），由调用方提供可聚焦控件。
  final Widget? actions;

  /// 可选的附加信息区（如专辑发行时间 / 语言等元数据），显示在简介之上。
  final Widget? details;

  /// 可聚焦的折叠介绍卡片（歌单/专辑介绍、歌手介绍、听书简介）。
  /// 为空时不占位；展开状态由 [TvDetailDescriptionCard] 自己维护。
  final String? description;
  final String descriptionLabel;
  final String? descriptionDebugLabel;

  static const List<Shapes> _miniShapes = <Shapes>[
    Shapes.flower,
    Shapes.sunny,
    Shapes.circle,
  ];

  /// 四张封面（主封面 + 最多 3 张歌曲封面）统一的边长：等大同高。
  static const double _artworkSize = 136;

  /// 四张封面统一顶边（等大同高）。
  static const double _artworkTop = 18;

  /// 叠层透明度梯度：主封面不透明，越靠后越透明，用透明度强化层级。
  static const List<double> _layerOpacities = <double>[1.0, 0.8, 0.6, 0.4];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // 前 3 首歌曲封面：有图显示图，无图保留实色形状占位，保持左栏节奏稳定。
    final normalizedUris = [
      for (final uri in songArtworkUris.take(3))
        (uri == null || uri.trim().isEmpty) ? null : uri.trim(),
    ];
    final mainUrl = (artworkUri == null || artworkUri!.trim().isEmpty)
        ? null
        : artworkUri!.trim();
    return DecoratedBox(
      key: ValueKey('$keyPrefix-hero-rail'),
      decoration: BoxDecoration(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.24),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(32),
        child: SingleChildScrollView(
          primary: false,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Semantics(
                    container: true,
                    button: true,
                    label: '返回',
                    onTap: onBack,
                    child: ExcludeSemantics(
                      child: IconButton.filledTonal(
                        key: ValueKey('$keyPrefix-rail-back'),
                        tooltip: '返回',
                        onPressed: onBack,
                        icon: const Icon(Icons.arrow_back),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(44, 44),
                          fixedSize: const Size(44, 44),
                          padding: EdgeInsets.zero,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          kicker,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.0,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (toolbar != null) ...[
                const SizedBox(height: 10),
                toolbar!,
              ],
              const SizedBox(height: 10),
              ExcludeSemantics(
                child: IgnorePointer(
                  child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 四张等大且同顶对齐，沿水平方向依次向右错开叠放；第一张
                    // 画在最上层，越靠后的越在下层（类似扑克牌理牌）。
                    final double step =
                        ((constraints.maxWidth - _artworkSize) / 3).clamp(
                          36.0,
                          64.0,
                        );
                    return SizedBox(
                      height: 172,
                      width: double.infinity,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // 先画后面的（底层），最后画主封面使其位于最上层。
                          for (int i = normalizedUris.length - 1; i >= 0; i--)
                            Positioned(
                              left: step * (i + 1),
                              top: _artworkTop,
                              child: _ShapedArtwork(
                                key: ValueKey('$keyPrefix-rail-mini-$i'),
                                url: normalizedUris[i],
                                size: _artworkSize,
                                shape: _miniShapes[i],
                                opacity: _layerOpacities[i + 1],
                              ),
                            ),
                          Positioned(
                            left: 0,
                            top: _artworkTop,
                            child: _ShapedArtwork(
                              key: ValueKey('$keyPrefix-rail-artwork'),
                              url: mainUrl,
                              size: _artworkSize,
                              shape: mainShape,
                              opacity: _layerOpacities.first,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: tt.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  height: 1.2,
                ),
              ),
              if (metadata.trim().isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  metadata,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: tt.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.45,
                  ),
                ),
              ],
              if (details != null) ...[
                const SizedBox(height: 8),
                details!,
              ],
              if (description != null && description!.trim().isNotEmpty) ...[
                const SizedBox(height: 10),
                TvDetailDescriptionCard(
                  key: ValueKey('$keyPrefix-description'),
                  label: descriptionLabel,
                  text: description!.trim(),
                  debugLabel:
                      descriptionDebugLabel ?? '$keyPrefix-description',
                ),
              ],
              if (actions != null) ...[
                const SizedBox(height: 12),
                actions!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// TV 详情页统一双栏骨架：左侧主视觉栏 + 右侧原内容区。
///
/// 歌单 / 专辑 / 歌手 / 听书 / 发现页详情共用；只负责 rail 宽度（屏宽 1/3，
/// 300~340dp）与两栏间距，左右各自滚动互不干扰。
class TvDetailSplitLayout extends StatelessWidget {
  const TvDetailSplitLayout({
    super.key,
    required this.rail,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.railPadding = const EdgeInsets.fromLTRB(16, 16, 0, 16),
    this.contentPadding = EdgeInsets.zero,
  });

  final Widget rail;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry railPadding;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width =
            constraints.maxWidth.isFinite ? constraints.maxWidth : 960.0;
        final railWidth = (width / 3).clamp(300.0, 340.0);
        return Padding(
          padding: padding,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: railPadding,
                child: SizedBox(width: railWidth, child: rail),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Padding(padding: contentPadding, child: child),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// TV 详情左栏可聚焦介绍卡：OK 展开/收起，收起时最多两行。
///
/// 歌单/专辑/歌手/听书共用，替代右栏里不能落焦的 GestureDetector 介绍卡。
class TvDetailDescriptionCard extends StatefulWidget {
  const TvDetailDescriptionCard({
    super.key,
    required this.label,
    required this.text,
    this.debugLabel,
  });

  final String label;
  final String text;
  final String? debugLabel;

  @override
  State<TvDetailDescriptionCard> createState() =>
      _TvDetailDescriptionCardState();
}

class _TvDetailDescriptionCardState extends State<TvDetailDescriptionCard> {
  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return DpadFocusable(
      debugLabel: widget.debugLabel ?? 'tv/detail-description',
      semanticLabel: '${widget.label}，${_expanded ? '已展开' : '已收起'}',
      onSelect: _toggle,
      builder: (context, state, child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggle,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: state.focused ? cs.primary : Colors.transparent,
              width: 2,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.info_outline,
                    size: 16,
                    color: cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelLarge?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Icon(
                      Icons.keyboard_arrow_down,
                      size: 20,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              AnimatedSize(
                duration: const Duration(milliseconds: 250),
                curve: Curves.easeInOut,
                alignment: Alignment.topCenter,
                clipBehavior: Clip.hardEdge,
                child: Text(
                  widget.text,
                  maxLines: _expanded ? null : 2,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                  style: tt.bodyMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    height: 1.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

/// 带 M3E 形状裁切的封面：实色占位，无任何渐变图像。
class _ShapedArtwork extends StatelessWidget {
  const _ShapedArtwork({
    super.key,
    required this.url,
    required this.size,
    required this.shape,
    required this.opacity,
  });

  final String? url;
  final double size;
  final Shapes shape;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: cs.primaryContainer,
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          size: size * 0.36,
          color: cs.primary,
        ),
      ),
    );
    final image = url == null
        ? placeholder
        : CachedNetworkImage(
            imageUrl: url!,
            width: size,
            height: size,
            memCacheWidth: (size * 2).round(),
            memCacheHeight: (size * 2).round(),
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            fit: BoxFit.cover,
            placeholder: (_, _) => placeholder,
            errorWidget: (_, _, _) => placeholder,
          );
    return Opacity(
      opacity: opacity,
      child: PhysicalShape(
        clipper: M3EClipper(shape),
        // PhysicalShape 默认 Clip.none：只画形状阴影而不裁子节点，真机上会
        // 看起来还是矩形封面；必须显式开启裁剪。
        clipBehavior: Clip.antiAlias,
        color: cs.primaryContainer,
        elevation: 8,
        shadowColor: Colors.black.withValues(alpha: 0.38),
        child: SizedBox(width: size, height: size, child: image),
      ),
    );
  }
}

/// 详情左栏主操作按钮（播放全部 / 随机播放）：TV D-pad 单停点 + 读屏单节点。
class TvDetailActionButton extends StatelessWidget {
  const TvDetailActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelect,
    this.primary = true,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onSelect;
  final bool primary;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final enabled = onSelect != null;
    final bg = primary ? cs.primary : cs.secondaryContainer;
    final fg = primary ? cs.onPrimary : cs.onSecondaryContainer;
    return DpadFocusable(
      enabled: enabled,
      autofocus: autofocus,
      focusNode: focusNode,
      debugLabel: debugLabel ?? 'tv/detail-action-$label',
      semanticLabel: label,
      onSelect: onSelect,
      builder: (context, state, child) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: enabled ? bg : cs.onSurface.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: state.focused ? cs.onSurface : Colors.transparent,
            width: 2,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 18,
              color: enabled ? fg : cs.onSurface.withValues(alpha: 0.38),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.labelLarge?.copyWith(
                  color: enabled ? fg : cs.onSurface.withValues(alpha: 0.38),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}

/// 详情左栏顶栏工具按钮（搜索 / 评论 / 收藏 / 定位 / 相似歌单等）。
class TvDetailIconButton extends StatelessWidget {
  const TvDetailIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onSelect,
    this.selected = false,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onSelect;
  final bool selected;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final enabled = onSelect != null;
    return DpadFocusable(
      enabled: enabled,
      autofocus: autofocus,
      focusNode: focusNode,
      debugLabel: debugLabel ?? 'tv/detail-tool-$tooltip',
      semanticLabel: tooltip,
      onSelect: onSelect,
      builder: (context, state, child) => Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: selected
                ? cs.primaryContainer
                : cs.surfaceContainerHighest.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: state.focused ? cs.primary : Colors.transparent,
              width: 2,
            ),
          ),
          child: Icon(
            icon,
            size: 20,
            color: !enabled
                ? cs.onSurface.withValues(alpha: 0.32)
                : selected
                    ? cs.onPrimaryContainer
                    : cs.onSurface,
          ),
        ),
      ),
      child: const SizedBox.shrink(),
    );
  }
}