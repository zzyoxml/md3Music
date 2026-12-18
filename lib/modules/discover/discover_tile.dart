import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import '../../widgets/app_animation.dart';
import '../../widgets/smart_artwork_image.dart';
import 'discover_card_shape.dart';
import 'discover_sections.dart';

/// 发现页 Launcher 化后的共享控件：
/// - [DiscoverEditController]：编辑态/拖动会话的状态机（不碰渲染与手势坐标）；
/// - [DiscoverPlaceholder]：拖动时的目标占位框；
/// - [DiscoverEditTile]：编辑态里每个模块的简化编辑块（拖动 + 管理按钮）；
/// - [DiscoverFloatingCard]：拖动时跟随手指的浮起卡片；
/// - [DiscoverMiniCard]：紧凑档（1×1 / 2×1 / 2×2）内容模板。
///
/// 约定：新增 Semantics 一律 `container: true`；只有图标的按钮都带 tooltip；
/// 整卡不给 onTap 与内层按钮合并（内层按钮各自是独立语义节点）。

/// 编辑态控制器：草稿配置、拖动中的模块与候选顺序。
///
/// 真正的坐标命中与浮起动画由网格层（discover_grid.dart）负责，这里只保存
/// 与渲染无关的状态，方便单测。
class DiscoverEditController extends ChangeNotifier {
  DiscoverEditController({required DiscoverSectionConfig config})
      : _config = config,
        _draft = config;

  DiscoverSectionConfig _config;
  DiscoverSectionConfig _draft;
  bool _editing = false;
  DiscoverSection? _dragging;
  DiscoverSectionConfig? _candidate;

  /// 已保存的配置。
  DiscoverSectionConfig get config => _config;

  /// 编辑态草稿（未进入编辑态时与 [config] 相同）。
  DiscoverSectionConfig get draft => _draft;

  bool get editing => _editing;

  /// 正在拖动的模块（null = 没在拖）。
  DiscoverSection? get dragging => _dragging;

  /// 拖动中的候选配置；未拖动时为 null。
  DiscoverSectionConfig? get candidate => _candidate;

  /// 当前应该按哪份配置渲染。
  DiscoverSectionConfig get activeConfig => _candidate ?? _draft;

  void enterEditing() {
    if (_editing) return;
    _editing = true;
    _draft = _config;
    notifyListeners();
  }

  /// 退出编辑态；未提交的候选丢弃，草稿里已提交的修改保留为 [config]。
  void exitEditing() {
    if (!_editing) return;
    _editing = false;
    _dragging = null;
    _candidate = null;
    _config = _draft;
    notifyListeners();
  }

  /// 外部（保存/管理面板/撤销）更新配置。
  void syncConfig(DiscoverSectionConfig next) {
    if (_same(_config, next) && _same(_draft, next)) return;
    _config = next;
    if (_dragging == null) _draft = next;
    notifyListeners();
  }

  /// 直接提交草稿修改（改尺寸 / 隐藏 / 撤销 / 排序按钮）。
  void applyDraft(DiscoverSectionConfig next) {
    if (_same(_draft, next)) return;
    _draft = next;
    _config = next;
    notifyListeners();
  }

  void startDrag(DiscoverSection section) {
    if (!_editing) return;
    _dragging = section;
    _candidate = _draft;
    notifyListeners();
  }

  /// 拖动中更新候选顺序。
  void updateCandidate(DiscoverSectionConfig next) {
    if (_dragging == null) return;
    if (_same(_candidate ?? _draft, next)) return;
    _candidate = next;
    notifyListeners();
  }

  /// 结束拖动。[commit] 为 true 且候选有效时提交候选顺序，否则回弹（丢弃候选）。
  void endDrag({required bool commit}) {
    if (_dragging == null) return;
    final candidate = _candidate;
    _dragging = null;
    _candidate = null;
    if (commit && candidate != null && !_same(candidate, _draft)) {
      _draft = candidate;
      _config = candidate;
    }
    notifyListeners();
  }

  static bool _same(DiscoverSectionConfig a, DiscoverSectionConfig b) {
    if (identical(a, b)) return true;
    if (a.order.length != b.order.length) return false;
    for (var i = 0; i < a.order.length; i++) {
      if (a.order[i] != b.order[i]) return false;
    }
    if (a.hidden.length != b.hidden.length) return false;
    for (final s in a.hidden) {
      if (!b.hidden.contains(s)) return false;
    }
    if (a.sizes.length != b.sizes.length) return false;
    for (final e in a.sizes.entries) {
      if (b.sizes[e.key] != e.value) return false;
    }
    if (a.cardUiSections.length != b.cardUiSections.length) return false;
    for (final s in a.cardUiSections) {
      if (!b.cardUiSections.contains(s)) return false;
    }
    if (a.shapes.length != b.shapes.length) return false;
    for (final e in a.shapes.entries) {
      if (b.shapes[e.key] != e.value) return false;
    }
    return true;
  }
}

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

/// 编辑态模块块：图标 + 名称 + 当前档位（在安全区内居中）。
///
/// 手势：整块长按由网格层统一识别并拾起拖动（见 discover_grid.dart）；
/// 右上角 ⋯ 打开管理面板；非整行档右下角的弧线把手由网格层处理，用于拖动
/// 调整卡片长宽比（宽高独立变化，松手按档位吸附）。1×1 紧凑编辑块没有角落
/// 按钮：整块点按即打开管理面板。
class DiscoverEditTile extends StatelessWidget {
  const DiscoverEditTile({
    super.key,
    required this.section,
    required this.size,
    required this.onMore,
    this.shape = DiscoverCardShape.rounded,
    this.rotation = 0,
    this.showResizeHandle = true,
    this.handleKey,
    this.moreKey,
    this.onNextSize,
    this.onPreviousSize,
  });

  final DiscoverSection section;
  final DiscoverSectionSize size;
  final VoidCallback onMore;

  /// 模块外形（MD3E shapes）；默认圆角。
  final DiscoverCardShape shape;

  /// 外形旋转角度（0/90/180/270，顺时针）；内容保持正向。
  final int rotation;

  /// 是否在右下角显示调整长宽比的把手（整行档/私人 FM 不显示）。
  final bool showResizeHandle;

  /// 调整长宽比把手的热区 key（网格层据此判断指针是否按在把手上）。
  final GlobalKey? handleKey;

  /// 管理按钮的热区 key（网格层据此排除长按误拾起）。
  final GlobalKey? moreKey;

  /// 右下角把手给 TalkBack 用的步进动作（增大 / 缩小一档）；指针拖拽由网格层
  /// 原始 Listener 统一识别（命中把手热区），避免两套手势重复触发。
  final VoidCallback? onNextSize;
  final VoidCallback? onPreviousSize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final h = constraints.maxHeight;
      // 1×1 或很窄/很矮的槽位不放右上管理 ⋯（整块点按进入管理面板）；
      // 竖 1×2 虽然窄但够高，仍放得下右上 ⋯ 与右下把手。
      final cornerButtons = size != DiscoverSectionSize.compact &&
          size != DiscoverSectionSize.full &&
          w >= 72 &&
          h >= 72 &&
          (w >= 120 || h >= 120);
      final showResize = showResizeHandle &&
          size != DiscoverSectionSize.full &&
          w >= 72 &&
          h >= 72;
      final Widget face = _DiscoverEditFace(
        section: section,
        size: size,
        shape: shape,
        rotation: rotation,
        radius: discoverTileRadius(size),
        reserveTrailing: cornerButtons ? _kCornerButtonSize : 0,
      );
      final Widget card;
      if (cornerButtons) {
        card = face;
      } else {
        // 整块可点：打开管理面板（外形、尺寸、隐藏都能在这里改）。
        card = Semantics(
          container: true,
          button: true,
          label: '管理${section.label}，外形${shape.label}，长按拖动排序',
          child: GestureDetector(
            key: ValueKey('discover-edit-${section.name}'),
            behavior: HitTestBehavior.opaque,
            onTap: onMore,
            child: ExcludeSemantics(child: face),
          ),
        );
      }
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          card,
          if (cornerButtons)
            Positioned(top: 0, right: 0, child: _manageButton(cs)),
          if (showResize)
            Positioned(
              bottom: 0,
              right: 0,
              child: KeyedSubtree(
                key: ValueKey('discover-resize-handle-${section.name}'),
                child: DiscoverResizeCornerHandle(
                  key: handleKey,
                  section: section,
                  size: size,
                  onNext: onNextSize,
                  onPrevious: onPreviousSize,
                ),
              ),
            ),
        ],
      );
    });
  }

  Widget _manageButton(ColorScheme cs) {
    final button = Semantics(
      container: true,
      button: true,
      label: '管理${section.label}',
      child: Tooltip(
        message: '管理${section.label}：尺寸、外形、隐藏',
        child: GestureDetector(
          key: ValueKey('discover-more-${section.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: onMore,
          child: SizedBox(
            width: _kCornerButtonSize,
            height: _kCornerButtonSize,
            child: Center(
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLowest,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.more_horiz, size: 20, color: cs.onSurface),
              ),
            ),
          ),
        ),
      ),
    );
    // 网格层用 moreKey 热区排除「长按管理按钮误拾起」；没有传时仍按组件自身 key。
    return moreKey == null ? button : KeyedSubtree(key: moreKey, child: button);
  }
}

/// 编辑块/浮起卡片上角落按钮（管理 ⋯、外形把手）的 48dp 热区边长。
const double _kCornerButtonSize = 48;

/// 编辑块与浮起卡片共用的「面」：同底色、同轮廓、同安全区居中排版。
///
/// 内容只排在轮廓的居中内接矩形（[discoverShapeSafeInsets]）内，标题与按钮
/// 不会落进异形的缺口；[reserveTrailing] 给右上管理按钮与右下外形把手让位
/// （只为 `rounded` 预留——异形的缺口本身已经让出了角落）。
class _DiscoverEditFace extends StatelessWidget {
  const _DiscoverEditFace({
    required this.section,
    required this.size,
    required this.shape,
    required this.radius,
    required this.reserveTrailing,
    this.rotation = 0,
    this.elevation = 0,
  });

  final DiscoverSection section;
  final DiscoverSectionSize size;
  final DiscoverCardShape shape;
  final double radius;
  final double reserveTrailing;
  final int rotation;
  final double elevation;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final onColor = cs.onSecondaryContainer;
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final h = constraints.maxHeight;
      final safe = discoverShapeSafeInsets(shape, constraints.biggest, rotation: rotation);
      final tiny = size == DiscoverSectionSize.compact || w < 120 || h < 96;
      // 异形轮廓的缺口已让出角落，不再重复预留按钮位。
      final trailing =
          shape == DiscoverCardShape.rounded ? reserveTrailing : 0.0;
      final innerW = math.max(0.0, w - safe.horizontal - trailing);
      final innerH = math.max(0.0, h - safe.vertical);
      final scaler = MediaQuery.textScalerOf(context);
      final titleStyle = (tiny ? tt.labelSmall : tt.titleSmall)?.copyWith(
        color: onColor,
        fontWeight: FontWeight.w700,
      );
      final labelStyle = tt.bodySmall?.copyWith(
        color: onColor.withValues(alpha: 0.8),
      );
      final iconSize = tiny ? 20.0 : 26.0;
      final titleLine =
          scaler.scale(titleStyle?.fontSize ?? (tiny ? 11 : 14)) * 1.45;
      final labelLine = scaler.scale(labelStyle?.fontSize ?? 12) * 1.45;
      var showSizeLabel = !tiny && innerH >= 124;
      var showIcon = innerH >=
          iconSize + 4 + titleLine + (showSizeLabel ? 2 + labelLine : 0);
      if (!showIcon && showSizeLabel) {
        showSizeLabel = innerH >= titleLine + 2 + labelLine;
      }
      final titleMaxLines = tiny ? 2 : 1;
      final Widget content = SizedBox(
        width: innerW,
        height: innerH,
        child: Column(
          mainAxisSize: MainAxisSize.max,
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (showIcon) ...[
              Icon(section.icon, color: onColor, size: iconSize),
              const SizedBox(height: 4),
            ],
            Flexible(
              child: Text(
                section.label,
                maxLines: titleMaxLines,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: titleStyle,
              ),
            ),
            if (showSizeLabel) ...[
              const SizedBox(height: 2),
              Text(
                size.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: labelStyle,
              ),
            ],
          ],
        ),
      );
      final inner = Padding(
        padding: EdgeInsets.only(
          left: safe.left,
          top: safe.top,
          right: safe.right + trailing,
          bottom: safe.bottom,
        ),
        child: Center(child: content),
      );
      if (elevation > 0) {
        // 浮起卡片：Material 轮廓与落位面同形，带阴影。
        return Material(
          color: cs.secondaryContainer,
          elevation: elevation,
          shadowColor: cs.shadow,
          shape: shape == DiscoverCardShape.rounded
              ? RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(radius))
              : DiscoverShapeBorder(shape, rotation: rotation),
          clipBehavior: Clip.antiAlias,
          child: inner,
        );
      }
      return DecoratedBox(
        decoration: discoverCardDecoration(
          shape: shape,
          radius: radius,
          color: cs.secondaryContainer,
          rotation: rotation,
        ),
        child: discoverCardClip(
          shape: shape,
          radius: radius,
          rotation: rotation,
          child: inner,
        ),
      );
    });
  }
}

/// 右下角的弧线把手：按住拖动调整模块卡片的长宽比（宽高独立跟手变化），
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

/// 整行模块在编辑态下的拖动条：胶囊外形 + 「拖动排序」文字，明确可按住拖动。
class DiscoverDragHandle extends StatelessWidget {
  const DiscoverDragHandle({
    super.key,
    required this.section,
  });

  final DiscoverSection section;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const label = '拖动排序';
    return Semantics(
      container: true,
      label: '按住拖动排序${section.label}',
      excludeSemantics: true,
      child: Tooltip(
        message: '按住拖动排序',
        child: Container(
          key: ValueKey('discover-drag-${section.name}'),
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: cs.secondaryContainer,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.drag_indicator,
                  size: 18, color: cs.onSecondaryContainer),
              const SizedBox(width: 4),
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: cs.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 跟随手指的浮起卡片（Overlay 内渲染，IgnorePointer 不参与命中）。
///
/// 与落位时的编辑块使用同一个面（[_DiscoverEditFace]）：同底色、同轮廓、
/// 同安全区居中排版，只多一层阴影，拾起瞬间视觉上不跳变。
class DiscoverFloatingCard extends StatelessWidget {
  const DiscoverFloatingCard({
    super.key,
    required this.section,
    required this.size,
    this.shape = DiscoverCardShape.rounded,
    this.rotation = 0,
  });

  final DiscoverSection section;
  final DiscoverSectionSize size;

  /// 模块外形；浮起卡片与落位卡片同形，拖动时外形不跳变。
  final DiscoverCardShape shape;

  /// 外形旋转角度（0/90/180/270）。
  final int rotation;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final h = constraints.maxHeight;
      final cornerButtons = size != DiscoverSectionSize.compact &&
          size != DiscoverSectionSize.full &&
          w >= 72 &&
          h >= 72 &&
          (w >= 120 || h >= 120);
      return IgnorePointer(
        child: _DiscoverEditFace(
          section: section,
          size: size,
          shape: shape,
          rotation: rotation,
          radius: discoverTileRadius(size),
          reserveTrailing: cornerButtons ? _kCornerButtonSize : 0,
          elevation: 8,
        ),
      );
    });
  }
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
                        size: 22, color: cs.onSurfaceVariant),
                    const SizedBox(height: 6),
                  ],
                  Text(
                    emptyText!,
                    textAlign: TextAlign.center,
                    maxLines: compactEmpty ? 2 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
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
        );
      }
      return _buildBody(context, effective, cs, tt);
    });
  }

  /// 异形卡片的运行态内容：封面照旧铺满整卡（外层已按形状裁剪），文字与播放
  /// 按钮只排在轮廓的中心内接矩形里并居中，不再贴角被裁。
  Widget _buildShapedBody(
    BuildContext context,
    DiscoverSectionSize effective,
    ColorScheme cs,
    TextTheme tt,
    DiscoverCardShape shape,
    Size cardSize,
    int rotation,
  ) {
    final compact = effective == DiscoverSectionSize.compact;
    final wide = effective == DiscoverSectionSize.wide;
    final safe = discoverShapeSafeInsets(shape, cardSize, rotation: rotation);
    final Widget artwork = artworkUri != null
        ? SmartArtworkImage(
            artworkUri: artworkUri,
            songId: songId,
            size: double.infinity,
            borderRadius: 0,
          )
        : DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  cs.surfaceContainerHighest,
                  cs.secondaryContainer,
                ],
              ),
            ),
            child: Center(
              child: Icon(icon ?? Icons.music_note,
                  color: cs.onSurfaceVariant, size: 34),
            ),
          );
    // 异形卡片下方压着封面图与 scrim，文字统一用白色，浅色主题下也保证可读。
    const onContent = Colors.white;
    final subColor = onContent.withValues(alpha: 0.82);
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
      children: [artwork, scrim, body],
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
  Widget _buildBody(BuildContext context, DiscoverSectionSize effective,
      ColorScheme cs, TextTheme tt) {
    final compact = effective == DiscoverSectionSize.compact;
    final wide = effective == DiscoverSectionSize.wide;
    final Widget art;
    if (artworkUri != null) {
      art = SmartArtworkImage(
        artworkUri: artworkUri,
        songId: songId,
        size: compact ? double.infinity : 64,
        borderRadius: 0,
      );
    } else {
      art = ColoredBox(
        color: cs.surfaceContainerHighest,
        child: Center(
          child: Icon(icon ?? Icons.music_note, color: cs.onSurfaceVariant, size: 26),
        ),
      );
    }

    final Widget content;
    if (compact) {
      content = Stack(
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
            left: 10,
            right: onPlay != null ? 40 : 10,
            bottom: 10,
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.labelLarge?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (onPlay != null)
            Positioned(
              right: 6,
              bottom: 6,
              child: _MiniPlayButton(
                playing: playing,
                onTap: onPlay!,
                label: '播放$title',
                filled: true,
              ),
            ),
        ],
      );
    } else if (wide) {
      content = Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(width: 56, height: 56, child: art),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ],
              ),
            ),
            if (onPlay != null) ...[
              const SizedBox(width: 6),
              _MiniPlayButton(
                playing: playing,
                onTap: onPlay!,
                label: '播放$title',
              ),
            ],
          ],
        ),
      );
    } else {
      // large 2×2
      content = Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: artworkUri != null
                        ? SmartArtworkImage(
                            artworkUri: artworkUri,
                            songId: songId,
                            size: double.infinity,
                            borderRadius: 0,
                          )
                        : art,
                  ),
                  if (badge != null)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: cs.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          badge!,
                          style: tt.labelSmall?.copyWith(color: cs.onPrimary),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty)
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
                if (onPlay != null) ...[
                  const SizedBox(width: 6),
                  _MiniPlayButton(
                    playing: playing,
                    onTap: onPlay!,
                    label: '播放$title',
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    }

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
  });

  final bool playing;
  final VoidCallback onTap;
  final String label;
  final bool filled;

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
          width: 36,
          height: 36,
          child: Icon(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            size: 20,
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
