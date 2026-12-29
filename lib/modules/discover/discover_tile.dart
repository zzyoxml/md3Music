import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../core/theme/motion_constants.dart';
import '../../widgets/app_animation.dart';
import '../../widgets/smart_artwork_image.dart';
import 'discover_card_shape.dart';
import 'discover_sections.dart';

/// 发现页 Launcher 化后的共享控件：
/// - [DiscoverCardShell]：模块卡片的壳（底色 + 外形裁剪），槽位与浮起预览共用；
/// - [DiscoverEditVeil]：编辑态盖在真实内容上的半透明覆盖层；
/// - [DiscoverFloatingSurface]：拖动 / 调尺寸时跟随指针的浮起预览的底；
/// - [DiscoverPlaceholder]：拖动时槽位里的占位框；
/// - [DiscoverResizeCornerHandle]：右下角调整长宽比的圆角把手；
/// - [DiscoverMiniCard]：紧凑档（1×1 / 2×1 / 2×2）内容模板。
///
/// 约定：新增 Semantics 一律 `container: true`；只有图标的按钮都带 tooltip；
/// 整卡不给 onTap 与内层按钮合并（内层按钮各自是独立语义节点）。

/// 模块档位对应的圆角（MD3E 形状节奏：紧凑小圆角、整行沿用现有样式）。
double discoverTileRadius(DiscoverSectionSize size) => switch (size) {
      DiscoverSectionSize.compact => 20,
      DiscoverSectionSize.wide => 24,
      DiscoverSectionSize.tall => 24,
      DiscoverSectionSize.large => 28,
      DiscoverSectionSize.full => 20,
    };

/// 拖动/改尺寸时的目标占位框，不进入语义树。
///
/// 与运行态卡片、编辑块、浮起卡片使用同一形状轮廓（[DiscoverCardShape]），
/// 拖动过程中外形不跳变。
class DiscoverPlaceholder extends StatelessWidget {
  const DiscoverPlaceholder({
    super.key,
    required this.radius,
    this.shape = DiscoverCardShape.rounded,
    this.rotation = 0,
  });

  final double radius;
  final DiscoverCardShape shape;

  /// 外形旋转角度（0/90/180/270）。
  final int rotation;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = cs.primaryContainer.withValues(alpha: 0.55);
    final native = shape.shapesEnum;
    final Decoration decoration;
    if (native == null) {
      decoration = BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: cs.primary, width: 1.5),
      );
    } else {
      decoration = ShapeDecoration(
        color: color,
        shape: DiscoverShapeBorder(
          shape,
          rotation: rotation,
          side: BorderSide(color: cs.primary, width: 1.5),
        ),
      );
    }
    return ExcludeSemantics(
      child: DecoratedBox(
        key: const ValueKey('discover-placeholder'),
        decoration: decoration,
      ),
    );
  }
}

/// 编辑块/浮起卡片上角落按钮（管理 ⋯、外形把手）的 48dp 热区边长。
const double _kCornerButtonSize = 48;

/// 模块族 → 卡片配色角色（MD3E「rich colors」· P1-2）：
/// - 每日推荐 / 私人 FM → `primaryContainer` 族；
/// - 新歌速递 / 刷歌推荐 → `secondaryContainer` 族；
/// - 概念新歌速递 / 概念卡片 → `tertiaryContainer` 族；
/// - 其余与整行模块回落表面色（现有观感不变）。
///
/// 只作用于非整行卡片壳 / 空态 / 无封面兜底的占位色；卡片内的封面图与压在图上的
/// 白色文字（scrim）保持现状。
DiscoverCardTone discoverCardToneFor(DiscoverSection section) {
  if (section == DiscoverSection.personalFm ||
      section == DiscoverSection.daily) {
    return DiscoverCardTone.primary;
  }
  if (section == DiscoverSection.newSongs ||
      section == DiscoverSection.homeDiscover) {
    return DiscoverCardTone.secondary;
  }
  if (section == DiscoverSection.conceptNewSong ||
      isConceptCardSection(section)) {
    return DiscoverCardTone.tertiary;
  }
  return DiscoverCardTone.surface;
}

/// 模块卡片的壳：主题色底 + 模块外形裁剪 + [DiscoverSlotShape]。
///
/// 格子槽位与浮起预览共用同一层壳，拾起瞬间外观不变。非整行档使用该模块的
/// MD3E 外形（[DiscoverCardShape]）：容器底色走 [discoverCardDecoration]，
/// 内容走 [discoverCardClip]；`rounded` 时仍是圆角矩形。
///
/// 外形 / 旋转切换走 MD3E 形状形变（[discoverCardMorphPath] +
/// [M3ExpressiveMotion.shapeMorphCurve]）；静止态（含减弱动效）逐像素沿用原
/// SVG 外形路径，不改变既有观感。
class DiscoverCardShell extends StatefulWidget {
  const DiscoverCardShell({
    super.key,
    required this.shape,
    required this.radius,
    required this.child,
    this.rotation = 0,
    this.tone = DiscoverCardTone.surface,
  });

  final DiscoverCardShape shape;
  final double radius;

  /// 外形旋转角度（0/90/180/270，顺时针）；内容保持正向。
  final int rotation;

  /// 模块族配色角色（容器底色；默认表面色保持旧观感）。
  final DiscoverCardTone tone;

  final Widget child;

  @override
  State<DiscoverCardShell> createState() => _DiscoverCardShellState();
}

class _DiscoverCardShellState extends State<DiscoverCardShell>
    with SingleTickerProviderStateMixin {
  /// 形变时长：必须与 [M3ExpressiveMotion.shapeMorphCurve] 的 seconds 一致（450ms）。
  static const Duration _kMorphDuration = Duration(milliseconds: 450);

  late final AnimationController _morph = AnimationController(
    vsync: this,
    duration: _kMorphDuration,
    value: 1.0,
  )..addStatusListener(_onMorphStatus);
  // 具体类型写 CurvedAnimation：dispose 时需要释放它（静态类型为 Animation 时没有 dispose）。
  late final CurvedAnimation _morphT = CurvedAnimation(
    parent: _morph,
    curve: M3ExpressiveMotion.shapeMorphCurve,
  );
  bool _morphing = false;
  bool _reduceMotion = false;
  DiscoverCardShape? _fromShape;
  int _fromRotation = 0;

  void _onMorphStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _morphing && mounted) {
      // 形变结束：切回精确 SVG 外形路径（静止态结构）。
      setState(() => _morphing = false);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_reduceMotion && _morphing) {
      // 中途开启减弱动态效果：直接落终态。
      _morphing = false;
      _morph.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(DiscoverCardShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shape == oldWidget.shape &&
        widget.rotation == oldWidget.rotation) {
      return;
    }
    if (_reduceMotion) {
      // 减弱动态效果：直接落终态（下一次 build 走精确静态路径）。
      _morphing = false;
      _morph.value = 1.0;
      return;
    }
    // 起点取上一个目标态：连续点选时从上一目标继续变形，不回到中途帧。
    _fromShape = oldWidget.shape;
    _fromRotation = oldWidget.rotation;
    _morphing = true;
    _morph.forward(from: 0.0);
  }

  @override
  void dispose() {
    _morphT.dispose();
    _morph.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final DiscoverCardToneColors tone = discoverCardToneColors(
      Theme.of(context).colorScheme,
      widget.tone,
    );
    final Widget content = DiscoverSlotShape(
      shape: widget.shape,
      rotation: widget.rotation,
      tone: widget.tone,
      child: widget.child,
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size size = constraints.biggest;
        return AnimatedBuilder(
          animation: _morphT,
          child: content,
          builder: (BuildContext context, Widget? child) {
            final Widget body = child!;
            final Path? morphPath =
                !_morphing || _fromShape == null || !size.isFinite
                ? null
                : discoverCardMorphPath(
                    fromShape: _fromShape!,
                    fromRotation: _fromRotation,
                    toShape: widget.shape,
                    toRotation: widget.rotation,
                    size: size,
                    radius: widget.radius,
                    progress: _morphT.value,
                  );
            if (morphPath != null) {
              return ClipPath(
                clipper: _DiscoverMorphClipper(morphPath),
                child: ColoredBox(color: tone.container, child: body),
              );
            }
            // 静止态（含减弱动效）：原实现逐像素不变。
            return DecoratedBox(
              decoration: discoverCardDecoration(
                shape: widget.shape,
                radius: widget.radius,
                color: tone.container,
                rotation: widget.rotation,
              ),
              child: discoverCardClip(
                shape: widget.shape,
                radius: widget.radius,
                rotation: widget.rotation,
                child: body,
              ),
            );
          },
        );
      },
    );
  }
}

/// 形变帧的裁剪器：路径每帧由 [discoverCardMorphPath] 现算（Morph 对象已缓存）。
class _DiscoverMorphClipper extends CustomClipper<Path> {
  const _DiscoverMorphClipper(this.path);

  final Path path;

  @override
  Path getClip(Size size) => path;

  @override
  bool shouldReclip(_DiscoverMorphClipper oldClipper) =>
      !identical(oldClipper.path, path);
}

/// 编辑态盖在真实内容上的半透明覆盖层。
///
/// 只负责把内容蒙灰、点出「现在是编辑态」，**不带手势**：长按拖拽仍由页面
/// 外层 Listener 统一识别（真实内容自身在编辑态被 IgnorePointer 屏蔽）。
/// 不进语义树；[visible] 供进出编辑态的淡入淡出取值。
class DiscoverEditVeil extends StatelessWidget {
  const DiscoverEditVeil({super.key, this.opacity = 1});

  final double opacity;

  @override
  Widget build(BuildContext context) {
    final Color color = Theme.of(context).colorScheme.scrim;
    return ExcludeSemantics(
      child: ColoredBox(color: color.withValues(alpha: 0.34 * opacity)),
    );
  }
}

/// 浮起预览的底：带阴影、与落位卡片同形（整行档为圆角矩形），不参与命中
/// 与语义。内部由网格层放入与槽位同一份真实内容。
class DiscoverFloatingSurface extends StatelessWidget {
  const DiscoverFloatingSurface({
    super.key,
    required this.radius,
    this.shape = DiscoverCardShape.rounded,
    this.rotation = 0,
    required this.child,
  });

  final double radius;
  final DiscoverCardShape shape;
  final int rotation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: Material(
          color: Colors.transparent,
          elevation: 8,
          shadowColor: Theme.of(context).colorScheme.shadow,
          shape: shape == DiscoverCardShape.rounded
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius))
              : DiscoverShapeBorder(shape, rotation: rotation),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    );
  }
}

/// 右下角的圆角把手：按住拖动调整模块卡片的大小（宽高独立跟手变化），
/// 松手按最近的档位吸附并回弹。
///
/// 只负责绘制与语义动作（TalkBack 步进档位）；指针会话由网格层的原始
/// Listener 统一处理（见 discover_grid.dart 的 handlePointerDown/Move/Up），
/// 这样拖动中布局变化也不会丢手势。
class DiscoverResizeCornerHandle extends StatelessWidget {
  const DiscoverResizeCornerHandle({
    super.key,
    required this.section,
    required this.size,
    this.onNext,
    this.onPrevious,
  });

  final DiscoverSection section;
  final DiscoverSectionSize size;
  final VoidCallback? onNext;
  final VoidCallback? onPrevious;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final stroke = dark ? Colors.white : cs.onSecondaryContainer;
    final label = '调整${section.label}长宽比，当前${size.label}';
    return Semantics(
      container: true,
      button: true,
      label: label,
      onIncrease: onNext,
      onDecrease: onPrevious,
      excludeSemantics: true,
      child: Tooltip(
        message: '按住右下角拖动调整大小',
        child: SizedBox(
          width: _kCornerButtonSize,
          height: _kCornerButtonSize,
          child: CustomPaint(
            painter: _ResizeCornerHandlePainter(
              color: stroke,
              shadow: cs.shadow,
            ),
          ),
        ),
      ),
    );
  }
}

class _ResizeCornerHandlePainter extends CustomPainter {
  const _ResizeCornerHandlePainter({required this.color, required this.shadow});

  final Color color;
  final Color shadow;

  @override
  void paint(Canvas canvas, Size size) {
    // 在 48 的盒子里画一段朝右下角收拢的圆头弧线（颜色随明暗主题取反）。
    final path = Path()
      ..moveTo(size.width - 14, size.height - 30)
      ..quadraticBezierTo(
        size.width - 13,
        size.height - 16,
        size.width - 26,
        size.height - 14,
      );
    final shadowPaint = Paint()
      ..color = shadow.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3);
    canvas.drawPath(path.shift(const Offset(0, 1)), shadowPaint);
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.6
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _ResizeCornerHandlePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.shadow != shadow;
}

/// 紧凑档（1×1 / 2×1 / 2×2）内容模板。
///
/// 宽度不足 240dp 时，2×1 / 2×2 自动退化为 1×1 的封面叠字布局，保证手机
/// 半宽下文字可读。所有文案单行/两行省略，不溢出。
class DiscoverMiniCard extends StatelessWidget {
  const DiscoverMiniCard({
    super.key,
    required this.title,
    this.subtitle,
    this.artworkUri,
    this.songId,
    this.onTap,
    this.onPlay,
    this.playing = false,
    this.size = DiscoverSectionSize.compact,
    this.icon,
    this.badge,
    this.loading = false,
    this.emptyText,
    this.semanticLabel,
  });

  final String title;
  final String? subtitle;
  final String? artworkUri;
  final String? songId;
  final VoidCallback? onTap;
  final VoidCallback? onPlay;
  final bool playing;
  final DiscoverSectionSize size;
  final IconData? icon;
  final String? badge;
  final bool loading;
  final String? emptyText;
  final String? semanticLabel;

  @override
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final shape = DiscoverSlotShape.shapeOf(context);
    final rotation = DiscoverSlotShape.rotationOf(context);
    final tone = DiscoverSlotShape.toneOf(context);
    final toneColors = discoverCardToneColors(cs, tone);
    if (loading) {
      return LayoutBuilder(builder: (context, constraints) {
        final safe = discoverShapeSafeInsets(shape, constraints.biggest, rotation: rotation);
        return Padding(
          padding: EdgeInsets.only(
            left: 12 + safe.left,
            right: 12 + safe.right,
            top: 12 + safe.top,
            bottom: 12 + safe.bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: const ShimmerLoading(
                    width: double.infinity,
                    height: double.infinity,
                    radius: 16,
                    diagonal: true,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const ShimmerLoading(
                  width: 96, height: 12, radius: 6, diagonal: true),
            ],
          ),
        );
      });
    }
    if (emptyText != null) {
      return LayoutBuilder(builder: (context, constraints) {
        final safe = discoverShapeSafeInsets(shape, constraints.biggest, rotation: rotation);
        final availH = constraints.maxHeight - safe.vertical;
        final availW = constraints.maxWidth - safe.horizontal;
        // 1×1 异形安全区很小：放不下图标+两行字时只居中显示提示文字，不溢出。
        final compactEmpty = availH < 78 || availW < 96;
        return Semantics(
          container: true,
          label: '$title：$emptyText',
          child: Center(
            child: Padding(
              padding: EdgeInsets.only(
                left: safe.left + (compactEmpty ? 2 : 10),
                right: safe.right + (compactEmpty ? 2 : 10),
                top: safe.top + (compactEmpty ? 2 : 10),
                bottom: safe.bottom + (compactEmpty ? 2 : 10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!compactEmpty) ...[
                    Icon(icon ?? Icons.music_note_outlined,
                        size: 22, color: toneColors.onContainerMuted),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    emptyText!,
                    textAlign: TextAlign.center,
                    maxLines: compactEmpty ? 2 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(
                      color: toneColors.onContainerMuted,
                      fontSize: compactEmpty ? 11 : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      });
    }
    return LayoutBuilder(builder: (context, constraints) {
      final narrow = constraints.maxWidth < 240;
      final effective = narrow &&
              (size == DiscoverSectionSize.wide ||
                  size == DiscoverSectionSize.large)
          ? DiscoverSectionSize.compact
          : size;
      if (shape != DiscoverCardShape.rounded) {
        return _buildShapedBody(
          context,
          effective,
          cs,
          tt,
          shape,
          constraints.biggest,
          rotation,
          tone,
          toneColors,
        );
      }
      // 圆角网格卡片统一按安卓手机的覆盖样式渲染：封面满铺，底部标题 + 播放钮；
      // 桌面大卡片按尺寸放大标题、边距与按钮，不再切成白底列表行。
      return _buildBody(context, cs, tt, constraints.biggest, tone, toneColors);
    });
  }

  /// 异形卡片的运行态内容：封面照旧铺满整卡（外层已按形状裁剪），文字与播放
  /// 按钮只排在轮廓的中心内接矩形里并居中，不再贴角被裁。
  ///
  /// 配色角色（P1-2）：有封面时文字仍走 scrim + 白色（现状不变）；无封面兜底
  /// 用模块族的 `container` 底 + 成对 `onContainer` 前景。
  Widget _buildShapedBody(
    BuildContext context,
    DiscoverSectionSize effective,
    ColorScheme cs,
    TextTheme tt,
    DiscoverCardShape shape,
    Size cardSize,
    int rotation,
    DiscoverCardTone tone,
    DiscoverCardToneColors toneColors,
  ) {
    final compact = effective == DiscoverSectionSize.compact;
    final wide = effective == DiscoverSectionSize.wide;
    final safe = discoverShapeSafeInsets(shape, cardSize, rotation: rotation);
    final bool hasArtwork = artworkUri != null;
    final Widget artwork = hasArtwork
        ? SmartArtworkImage(
            artworkUri: artworkUri,
            songId: songId,
            size: double.infinity,
            borderRadius: 0,
          )
        : DecoratedBox(
            decoration: BoxDecoration(
              gradient: tone == DiscoverCardTone.surface
                  ? LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        cs.surfaceContainerHighest,
                        cs.secondaryContainer,
                      ],
                    )
                  : LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [toneColors.container, toneColors.container],
                    ),
            ),
            child: Center(
              child: Icon(
                icon ?? Icons.music_note,
                color: hasArtwork
                    ? cs.onSurfaceVariant
                    : toneColors.onContainerMuted,
                size: 34,
              ),
            ),
          );
    // 有封面图时下方压着 scrim，文字统一用白色（浅色主题下也保证可读）；
    // 无封面兜底时走成对 onContainer 前景。
    final Color onContent = hasArtwork ? Colors.white : toneColors.onContainer;
    final Color subColor = onContent.withValues(alpha: 0.82);
    final Widget scrim = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            cs.scrim.withValues(alpha: 0.05),
            cs.scrim.withValues(alpha: 0.55),
          ],
        ),
      ),
    );
    // 内容安全区的实际尺寸（扣除内边距后的内接矩形）。
    const pad = 2.0;
    final availW = math.max(0.0, cardSize.width - safe.horizontal - pad * 2);
    final availH = math.max(0.0, cardSize.height - safe.vertical - pad * 2);
    final titleStyle = (compact ? tt.labelLarge : tt.titleSmall)?.copyWith(
      color: onContent,
      fontWeight: FontWeight.w700,
    );
    final subStyle = tt.bodySmall?.copyWith(color: subColor);
    final scaler = MediaQuery.textScalerOf(context);
    final titleLine = scaler.scale(titleStyle?.fontSize ?? 14) * 1.42;
    final subLine = scaler.scale(subStyle?.fontSize ?? 12) * 1.42;
    const button = 36.0;
    const gap = 8.0;

    final Widget? play = onPlay == null
        ? null
        : _MiniPlayButton(
            playing: playing,
            onTap: onPlay!,
            label: '播放$title',
            filled: true,
          );

    Widget sized(Widget child) => SizedBox(
          width: availW,
          height: availH,
          child: Center(child: child),
        );

    final Widget body;
    if (compact) {
      // 1×1（或窄卡片）：标题（最多两行）+ 播放钮竖排居中；放不下两样时只留标题。
      final twoLine = availH >= titleLine * 2 + 2 + 4 + button;
      final oneLineWithButton = availH >= titleLine + 4 + button;
      final showButton = play != null && (oneLineWithButton || twoLine);
      final showSubtitle = subtitle != null &&
          subtitle!.isNotEmpty &&
          availH >= titleLine * 2 + 4 + subLine + (showButton ? 4 + button : 0);
      body = sized(Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            title,
            maxLines: twoLine ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: titleStyle,
          ),
          if (showSubtitle) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: subStyle,
            ),
          ],
          if (showButton) ...[
            const SizedBox(height: 4),
            play,
          ],
        ],
      ));
    } else if (wide) {
      // 2×1：安全区里横向居中：文字列 + 播放钮。
      body = sized(Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(
                  title,
                  maxLines: availH >= titleLine * 2 + 2 + subLine ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: titleStyle,
                ),
                if (subtitle != null &&
                    subtitle!.isNotEmpty &&
                    availH >= titleLine + 2 + subLine)
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: subStyle,
                  ),
              ],
            ),
          ),
          if (play != null && availW >= button + gap + 24) ...[
            const SizedBox(width: gap),
            play,
          ],
        ],
      ));
    } else {
      // 2×2：安全区里竖向居中：标题、副标题、播放钮。
      final canSubtitle =
          subtitle != null && subtitle!.isNotEmpty && availH >= titleLine + 2 + subLine;
      final canPlay = play != null &&
          availH >= titleLine + (canSubtitle ? 2 + subLine : 0) + 4 + button;
      body = sized(Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: titleStyle,
          ),
          if (canSubtitle) ...[
            const SizedBox(height: 2),
            Text(
              subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: subStyle,
            ),
          ],
          if (canPlay) ...[
            const SizedBox(height: 4),
            play,
          ],
        ],
      ));
    }

    final content = Stack(
      fit: StackFit.expand,
      children: [artwork, if (hasArtwork) scrim, body],
    );
    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: content,
    );
    return Semantics(
      container: true,
      label: semanticLabel ?? title,
      child: tappable,
    );
  }
  Widget _buildBody(
    BuildContext context,
    ColorScheme cs,
    TextTheme tt,
    Size cardSize,
    DiscoverCardTone tone,
    DiscoverCardToneColors toneColors,
  ) {
    final shortest = cardSize.shortestSide;
    // 尺寸相关的排版全部按 shortestSide **连续**插值（无极）：拖动把手改大小时
    // 文字字号与播放钮直径随尺寸连续增减，不再在 160/480 处按档位硬切
    // （2026-12 用户反馈「拖动改尺寸时文本和按钮一档一档变化」）。
    // 锚点取各档的典型边长：1×1 ≈ 88、2×2 ≈ 188、桌面超大 480+ —— 静止在各档位
    // 时与旧观感一致（1×1→labelLarge 14 / 钮 36，2×2→headlineSmall 24 / 钮 44）。
    double lerp1(double a, double b, double t) => a + (b - a) * t;
    final double tSmall = ((shortest - 88.0) / 100.0).clamp(0.0, 1.0);
    final double tLarge = ((shortest - 188.0) / (480.0 - 188.0)).clamp(0.0, 1.0);
    final double baseFont = tt.labelLarge?.fontSize ?? 14.0;
    final double midFont = tt.headlineSmall?.fontSize ?? 24.0;
    final double bigFont = tt.headlineMedium?.fontSize ?? 28.0;
    final double titleFont = shortest <= 188
        ? lerp1(baseFont, midFont, tSmall)
        : lerp1(midFont, bigFont, tLarge);
    final pad = (shortest * 0.08).clamp(10.0, 32.0);
    final double playDiameter = shortest <= 88
        ? 36.0
        : shortest <= 188
            ? lerp1(36.0, 44.0, tSmall)
            : (shortest * 0.14).clamp(44.0, 72.0);
    final Widget art;
    if (artworkUri != null) {
      art = SmartArtworkImage(
        artworkUri: artworkUri,
        songId: songId,
        size: double.infinity,
        borderRadius: 0,
      );
    } else {
      art = ColoredBox(
        // 配色角色（P1-2）：无封面兜底用模块族的 container 底 + 成对前景；
        // 表面档维持现行 surfaceContainerHighest / onSurfaceVariant。
        color: tone == DiscoverCardTone.surface
            ? cs.surfaceContainerHighest
            : toneColors.container,
        child: Center(
          child: Icon(
            icon ?? Icons.music_note,
            color: toneColors.onContainerMuted,
            size: 26,
          ),
        ),
      );
    }
    final titleStyle = (tt.headlineSmall ?? tt.labelLarge)?.copyWith(
      fontSize: titleFont,
      color: Colors.white,
      fontWeight: FontWeight.w700,
    );
    final content = Stack(
      fit: StackFit.expand,
      children: [
        art,
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, cs.scrim.withValues(alpha: 0.6)],
            ),
          ),
        ),
        Positioned(
          left: pad,
          right: onPlay != null ? pad + playDiameter + 8 : pad,
          bottom: pad,
          child: Text(
            title,
            // 恒允许两行：1→2 行的行数切换也是阈值跳变，去掉才能无极。
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: titleStyle,
          ),
        ),
        if (onPlay != null)
          Positioned(
            right: pad * 0.6,
            bottom: pad * 0.6,
            child: _MiniPlayButton(
              playing: playing,
              onTap: onPlay!,
              label: '播放$title',
              filled: true,
              diameter: playDiameter,
            ),
          ),
      ],
    );
    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: content,
    );
    return Semantics(
      container: true,
      label: semanticLabel ?? title,
      child: tappable,
    );
  }
}

class _MiniPlayButton extends StatelessWidget {
  const _MiniPlayButton({
    required this.playing,
    required this.onTap,
    required this.label,
    this.filled = false,
    this.diameter = 36,
  });

  final bool playing;
  final VoidCallback onTap;
  final String label;
  final bool filled;
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final button = Material(
      color: filled ? cs.primary : cs.primaryContainer,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: diameter,
          height: diameter,
          child: Icon(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: diameter * 0.55,
            color: filled ? cs.onPrimary : cs.onPrimaryContainer,
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      button: true,
      label: label,
      child: Tooltip(message: label, child: button),
    );
  }
}
