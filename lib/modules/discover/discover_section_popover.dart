import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../../core/glass/glass_style.dart';
import '../../core/layout/bottom_chrome_frost.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/ios_motion.dart';
import '../../core/utils/app_haptics.dart';
import '../../providers/theme_provider.dart';
import '../../widgets/glass/glass_controls.dart';
import 'discover_card_shape.dart';
import 'discover_sections.dart';

/// 悬浮窗依附的锚点（全局坐标）。
@immutable
class DiscoverPopoverAnchor {
  const DiscoverPopoverAnchor({
    required this.target,
    required this.button,
    this.above = false,
    this.visibleBottom,
  });

  /// 保持清晰、不被模糊的矩形（被操作的模块 / 页尾按钮区）。
  final Rect target;

  /// 悬浮窗从哪个按钮旁长出。
  final Rect button;

  /// 放在按钮上方（页尾「添加」）还是下方（模块右上 ⋯）。
  final bool above;

  /// 发现页可视内容区底边的全局 Y（迷你播放条 / 底栏顶边）。
  ///
  /// 悬浮窗挂在 rootNavigator 上，自带 `MediaQuery.padding.bottom` 只有系统
  /// 手势条，不含底部播放条与导航栏；不拿它兜底，面板下半截会钻进播放条下面被截断。
  /// null 时退回屏幕高度 - `MediaQuery.padding.bottom`（单测无播放条场景）。
  final double? visibleBottom;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DiscoverPopoverAnchor &&
          other.target == target &&
          other.button == button &&
          other.above == above &&
          other.visibleBottom == visibleBottom;

  @override
  int get hashCode => Object.hash(target, button, above, visibleBottom);
}

/// 编辑态锚点悬浮窗的路由：整页模糊、只留 [anchor] 的目标矩形清晰，
/// 悬浮窗从按钮旁以 iOS `snappy` 弹出。
///
/// 面板玻璃**恒为标准档**（同底部弹层）：`GlassPopupStandardScope` 挂在本路由
/// 最外层，`glassPillStyleOf` 在 scope 内求值，极致 / 自定义档只作用于常驻界面，
/// 弹层不会因自定义参数变得过透、透出 navbar 与 miniplayer。
///
/// [anchor] 由网格层在悬浮窗打开期间回填：模块改档位会让布局重排，挖孔与
/// 窗口位置都要跟着锚点走。点空白处 / 返回键关闭。
class DiscoverPopoverRoute<T> extends PopupRoute<T> {
  DiscoverPopoverRoute({
    required this.builder,
    required this.glass,
    required this.frost,
    this.prismTheme,
  });

  /// 锚点（全局坐标）。路由自己持有并随路由销毁：页面先于悬浮窗被销毁时，
  /// 这里不会留下悬空的监听。
  final ValueNotifier<DiscoverPopoverAnchor?> anchor =
      ValueNotifier<DiscoverPopoverAnchor?>(null);

  final WidgetBuilder builder;

  /// 液态玻璃档：面板用 prism 玻璃，配色在**调用方 context** 取好带进来
  /// （route 的 context 不在 prism.Theme 内，就地取会回落库的默认浅色）。
  final bool glass;

  /// 模糊档（界面质感 = 模糊）：面板改用与顶栏同款的毛玻璃（高斯模糊 + 半透明
  /// 表面色），不再是实色 Material。
  final bool frost;

  final prism.ThemeData? prismTheme;

  @override
  void dispose() {
    anchor.dispose();
    super.dispose();
  }

  @override
  Duration get transitionDuration => const Duration(milliseconds: 450);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 250);

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => null;

  @override
  String get barrierLabel => '关闭';

  @override
  bool get opaque => false;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    Widget page = DiscoverPopoverFrame(
      anchor: anchor,
      animation: animation,
      glass: glass,
      frost: frost,
      child: Builder(builder: builder),
    );
    final theme = prismTheme;
    if (glass && theme != null) {
      // 与底部弹层同一套包装：标准档作用域挂在最外层（pane 与内容里的
      // glassPillStyleOf 一并命中），再给弹层玻璃的标准配色与层级。
      page = GlassPopupStandardScope(
        child: prism.ElevatedSurfaceTheme(
          child: prism.Theme(data: theme, child: page),
        ),
      );
    }
    return page;
  }
}

/// 悬浮窗最大宽度（「中等尺寸」）。
const double _kMaxWidth = 320;

/// 距屏缘 / 锚点按钮的留白。
const double _kMargin = 12;
const double _kGap = 10;



/// 整页模糊强度（σ）。固定值，不随弹出弹簧逐帧变化。
const double _kBlurSigma = 16;

/// 悬浮窗贴靠结果：定位与缩放原点共用同一份结果。
@immutable
class _PopoverPlacement {
  const _PopoverPlacement({
    required this.left,
    required this.top,
    required this.above,
    required this.side,
  });

  final double left;
  final double top;
  final bool above;

  /// `'above'` / `'below'` / `'right'`，用于缩放原点与方向滞回。
  final String side;
}

/// 弹层方向解析。
///
/// 模块卡片 ⋯（[preferAbove] = false）的核心目标是**绝不遮挡被编辑的卡片本体**
/// （[target]）：`⋯` 按钮本身在卡片内部右上角，按按钮上下贴边会正好盖在卡片上。
/// 因此所有方向都以卡片外沿为准：
/// 1. 卡片上方放得下 → 整张卡片上方（底边在卡片顶边之上）；
/// 2. 上方放不下但卡片右侧够宽 → 卡片右侧（左缘在卡片右缘之外）；
/// 3. 右侧放不下 → 整张卡片下方（顶边在卡片底边之下）；
/// 4. 卡片太大导致上/下放不下自然高度时，getConstraintsForChild 已把面板高度
///    钳到「上下较宽裕一侧的空隙」，配合上面的 1/3 分支，面板在该侧内部滚动，
///    仍然零重叠；底边始终受 [safeBottomLocal]（播放条上沿）约束。
///
/// 页尾「添加」（[preferAbove] = true）保持按按钮上/下解析。
_PopoverPlacement _resolvePopoverPlacement({
  required Rect? button,
  required Rect? target,
  required double width,
  required double panelHeight,
  required Size viewport,
  required EdgeInsets padding,
  required double? safeBottomLocal,
  required bool preferAbove,
  required String? previousSide,
}) {
  final double safeTop = padding.top + _kMargin;
  final double safeBottom = math.max(
    safeTop,
    math.min(viewport.height - padding.bottom,
            safeBottomLocal ?? double.infinity) -
        _kMargin,
  );
  final double safeHeight = math.max(0, safeBottom - safeTop);
  final double maxLeft =
      math.max(_kMargin, viewport.width - _kMargin - width);
  final double left = button == null
      ? ((viewport.width - width) / 2).clamp(_kMargin, maxLeft)
      : (button.right - width).clamp(_kMargin, maxLeft);

  if (button == null) {
    final double top = safeTop +
        math.max(0, safeHeight - math.min(panelHeight, safeHeight)) / 2;
    return _PopoverPlacement(left: left, top: top, above: false, side: 'below');
  }

  const double eps = 0.5;

  if (preferAbove) {
    final double roomAboveBtn = math.max(0, button.top - _kGap - safeTop);
    final double roomBelowBtn = math.max(0, safeBottom - (button.bottom + _kGap));
    final bool fitsAboveBtn = roomAboveBtn + eps >= panelHeight;
    final bool fitsBelowBtn = roomBelowBtn + eps >= panelHeight;
    final bool? previousAbove =
        previousSide == null ? null : previousSide == 'above';
    final bool above;
    if (fitsAboveBtn && fitsBelowBtn) {
      above = previousAbove ?? true;
    } else if (fitsAboveBtn) {
      above = true;
    } else if (fitsBelowBtn) {
      above = false;
    } else {
      above = roomAboveBtn >= roomBelowBtn;
    }
    final double top = above
        ? button.top - _kGap - panelHeight
        : button.bottom + _kGap;
    return _PopoverPlacement(
      left: left,
      top: top.clamp(safeTop, math.max(safeTop, safeBottom - panelHeight)),
      above: above,
      side: above ? 'above' : 'below',
    );
  }

  final Rect card = target ?? button;
  final double roomAboveCard = math.max(0, card.top - _kGap - safeTop);
  final double roomBelowCard = math.max(0, safeBottom - (card.bottom + _kGap));
  final double rightLeft =
      math.max(card.right, button.right) + _kGap;
  final double roomRight = (viewport.width - _kMargin) - rightLeft;
  final double leftLeft = card.left - _kGap - width;
  final double roomLeft = leftLeft - _kMargin;

  // 1) 整张卡片上方放得下：面板底边贴在卡片顶边上方，完全不碰卡片。
  if (roomAboveCard + eps >= panelHeight) {
    return _PopoverPlacement(
      left: left,
      top: card.top - _kGap - panelHeight,
      above: true,
      side: 'above',
    );
  }

  // 2) 卡片右侧横向够宽：放在卡片右边，天然不覆盖卡片。
  if (roomRight + eps >= width && panelHeight <= safeHeight + eps) {
    final double top = (card.center.dy - panelHeight / 2)
        .clamp(safeTop, math.max(safeTop, safeBottom - panelHeight));
    return _PopoverPlacement(
      left: rightLeft,
      top: top,
      above: false,
      side: 'right',
    );
  }

  // 3) 左侧够宽（仅宽屏左右空隙大时可达）：放卡片左边。
  if (roomLeft + eps >= width && roomBelowCard + eps < panelHeight) {
    final double top = (card.center.dy - panelHeight / 2)
        .clamp(safeTop, math.max(safeTop, safeBottom - panelHeight));
    return _PopoverPlacement(
      left: leftLeft,
      top: top,
      above: false,
      side: 'right',
    );
  }

  // 4) 整张卡片下方（含高度被限制在下方空隙后的内部滚动兜底）。
  //    窄屏（canPlaceSide=false）下 child maxHeight 已限制为 max(上方, 下方) 空隙，
  //    步骤 1 不满足时必有 roomBelowCard >= panelHeight，落在卡片底边之下；
  //    上方更宽裕时走步骤 1。夹紧仅为极端安全网。
  final double top = (card.bottom + _kGap)
      .clamp(safeTop, math.max(safeTop, safeBottom - panelHeight));
  return _PopoverPlacement(left: left, top: top, above: false, side: 'below');
}

class _PopoverSideTracker {
  String? side;
}

/// 弹出：从按钮处轻微带回弹地放大；模糊与淡入走无过冲的 smooth。
final Curve _kPopCurve = IosMotion.curve(IosMotion.snappy, seconds: 0.45);
final Curve _kFadeCurve = IosMotion.curve(IosMotion.smooth, seconds: 0.3);

/// 悬浮窗的整页层：模糊层（挖孔）+ 悬浮窗本体。
///
/// 界面质感三档各有做法：
/// - 液态玻璃：整页模糊 + 挖孔，面板是标准档 prism 玻璃；
/// - 模糊：整页模糊 + 挖孔，面板是与顶栏同款的毛玻璃（`BackdropFilter` +
///   `resolveBottomChromeFrostTint`）；
/// - 经典：**不做整页模糊**（低端机省掉全屏 `BackdropFilter`），只留一层薄遮罩，
///   面板是实色 Material。
class DiscoverPopoverFrame extends StatefulWidget {
  const DiscoverPopoverFrame({
    super.key,
    required this.anchor,
    required this.animation,
    required this.glass,
    required this.frost,
    required this.child,
  });

  final ValueListenable<DiscoverPopoverAnchor?> anchor;
  final Animation<double> animation;
  final bool glass;
  final bool frost;
  final Widget child;

  @override
  State<DiscoverPopoverFrame> createState() => _DiscoverPopoverFrameState();
}

class _DiscoverPopoverFrameState extends State<DiscoverPopoverFrame> {
  final _PopoverSideTracker _sideTracker = _PopoverSideTracker();
  final GlobalKey _panelKey = GlobalKey();
  String? _placedSide;
  Rect? _panelGlobalRect;
  bool _syncScheduled = false;

  /// 壁纸开关；隔离单测可能没挂 ThemeProvider，容错退回普通模式
  /// （与 `TopBarFrostLayer` 同一处理）。
  bool _useBackgroundImage(BuildContext context) {
    try {
      return context.watch<ThemeProvider>().useBackgroundImage;
    } on ProviderNotFoundException {
      return false;
    }
  }

  /// 布局阶段在 delegate 里选出真实方向（依赖子内容测出的高度），
/// 帧末回填给缩放层与模糊挖孔；静止时缩放为 1，方向修正不会造成可见跳动。
  void _syncAfterLayout() {
    if (_syncScheduled) return;
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      if (!mounted) return;
      final side = _sideTracker.side;
      final box = _panelKey.currentContext?.findRenderObject();
      final Rect? panelRect = box is RenderBox && box.attached && box.hasSize
          ? box.localToGlobal(Offset.zero) & box.size
          : _panelGlobalRect;
      if ((side != null && side != _placedSide) ||
          (panelRect != null && panelRect != _panelGlobalRect)) {
        setState(() {
          if (side != null) _placedSide = side;
          _panelGlobalRect = panelRect;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    final bool useBackgroundImage =
        widget.frost ? _useBackgroundImage(context) : false;
    final Color frostTint = resolveBottomChromeFrostTint(
      cs,
      useBackgroundImage: useBackgroundImage,
    );
    // 减弱动态效果：不播弹出与模糊的过渡，直接落终态。
    final bool reduce = mq.disableAnimations;
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[widget.animation, widget.anchor]),
      builder: (context, _) {
        // 锚点是全局坐标；路由层不一定从屏幕原点起算，换算到本层。
        final RenderBox? box = context.findRenderObject() as RenderBox?;
        final DiscoverPopoverAnchor? a = widget.anchor.value;
        Rect? target;
        Rect? button;
        double? safeBottomLocal;
        if (a != null && box != null && box.attached) {
          target = box.globalToLocal(a.target.topLeft) & a.target.size;
          button = box.globalToLocal(a.button.topLeft) & a.button.size;
          if (a.visibleBottom != null) {
            safeBottomLocal =
                box.globalToLocal(Offset(0, a.visibleBottom!)).dy;
          }
          _syncAfterLayout();
        }
        final double t = widget.animation.value.clamp(0.0, 1.0);
        // 缩放仍用 iOS snappy；表面显现只用无过冲行程，避免模糊强度来回跳。
        final double fade =
            reduce ? 1 : _kFadeCurve.transform((t / 0.66).clamp(0.0, 1.0));
        final double pop = reduce ? 1 : _kPopCurve.transform(t);
        final double popVisible = pop.clamp(0.0, 1.0);

        final double width = math.min(_kMaxWidth, mq.size.width - _kMargin * 2);
        // 窗口右缘与按钮右缘对齐；缩放原点取窗口靠按钮一侧的边缘中点。
        final double cardLeft = button == null
            ? _kMargin
            : (button.right - width)
                .clamp(_kMargin, mq.size.width - _kMargin - width);
        final String placedSide =
            _placedSide ?? (a?.above ?? false ? 'above' : 'below');
        final bool above = placedSide == 'above';
        final double anchorX = button == null
            ? 1
            : ((button.center.dx - cardLeft) / width).clamp(0.08, 0.92);
        final Alignment panelAlignment = switch (placedSide) {
          'right' => const Alignment(-1, 0),
          _ => Alignment(anchorX * 2 - 1, above ? 1 : -1),
        };
        final BorderRadius radius = BorderRadius.circular(AppRadius.xl);

        // —— 悬浮窗本体（按档位换表面）——
        final Widget surface;
        final Widget faded;
        if (widget.glass) {
          // 玻璃面板不能包 Opacity（会把它判成离屏、采不到背景），
          // 淡入交给 prism 专门提供的 LiquidGlassFade。
          surface = prism.LiquidGlass(
            style: glassPillStyleOf(context),
            borderRadius: radius,
            // prism 玻璃不是 Material：弹层内容里的 ChoiceChip / M3E 按钮按
            // Material 找 ink 宿主（「No Material widget found」），补一层透明的。
            child: Material(
              type: MaterialType.transparency,
              child: widget.child,
            ),
          );
          faded = prism.LiquidGlassFade(
            opacity: AlwaysStoppedAnimation<double>(popVisible),
            child: surface,
          );
        } else if (widget.frost) {
          // 模糊档只保留卡片外一层 BackdropFilter：面板覆盖到的区域也从挖孔里
          // 排除，让同一层模糊同时垫在面板下面。面板自己不再挂第二层滤镜，
          // 避免两层 BackdropFilter 在开合/缩放时互相重采样造成闪烁抽搐。
          final int tintAlpha =
              (frostTint.a * fade.clamp(0.0, 1.0) * 255).round();
          surface = Material(
            color: Colors.transparent,
            elevation: 6,
            shadowColor: cs.shadow,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: RepaintBoundary(
              child: ColoredBox(
                color: frostTint.withAlpha(tintAlpha),
                child: Material(
                  type: MaterialType.transparency,
                  child: Opacity(
                    opacity: fade.clamp(0.0, 1.0),
                    child: widget.child,
                  ),
                ),
              ),
            ),
          );
          faded = surface;
        } else {
          surface = Material(
            color: cs.surfaceContainerHigh,
            elevation: 6,
            shadowColor: cs.shadow,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: widget.child,
          );
          faded = Opacity(opacity: popVisible, child: surface);
        }

        // —— 卡片外：玻璃 / 模糊档整页模糊（挖孔只留锚点清晰）；经典档不模糊 ——
        final bool blurOutside = widget.glass || widget.frost;
        final Widget outside;
        if (blurOutside) {
          // 恢复渐进模糊：σ 随无过冲 fade 平滑加深，不再固定值硬切。
          final Widget blur = BackdropFilter(
            filter: ImageFilter.blur(
              sigmaX: _kBlurSigma * fade,
              sigmaY: _kBlurSigma * fade,
            ),
            child: ColoredBox(color: cs.scrim.withValues(alpha: 0.12 * fade)),
          );
          Rect? blurAgain;
          if (widget.frost && target != null && box != null && _panelGlobalRect != null) {
            final panel =
                box.globalToLocal(_panelGlobalRect!.topLeft) & _panelGlobalRect!.size;
            final overlap = panel.intersect(target);
            if (!overlap.isEmpty) blurAgain = overlap;
          }
          outside = IgnorePointer(
            child: target == null
                ? blur
                : ClipPath(
                    // even-odd：整屏减去目标矩形 = 只模糊「该组件外」的内容；
                    // 模糊档再把面板覆盖到的那部分目标加回去，由同一层模糊垫底。
                    clipper: _KeepClearClipper(target.inflate(4), blurAgain: blurAgain),
                    clipBehavior: Clip.antiAlias,
                    child: blur,
                  ),
          );
        } else {
          // 经典档：只铺一层薄遮罩，低端机不再承担整屏 BackdropFilter。
          outside = IgnorePointer(
            child: ColoredBox(color: cs.scrim.withValues(alpha: 0.12 * fade)),
          );
        }

        final Widget panel = KeyedSubtree(
          key: _panelKey,
          child: Transform.scale(
            scale: 0.72 + 0.28 * pop,
            alignment: panelAlignment,
            child: faded,
          ),
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              // 遮罩/模糊层不参与命中：点空白要落到路由遮罩上关闭悬浮窗
              // （ColoredBox 的渲染对象对命中是不透明的，会吞掉点按）。
              child: outside,
            ),
            Positioned.fill(
              child: CustomSingleChildLayout(
                delegate: _PopoverLayoutDelegate(
                  button: button,
                  target: target,
                  preferAbove: a?.above ?? false,
                  width: width,
                  padding: mq.padding,
                  safeBottomLocal: safeBottomLocal,
                  sideTracker: _sideTracker,
                ),
                child: panel,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 整屏减去一个圆角矩形（even-odd 填充）；模糊档可再把面板覆盖区域加回去，
/// 让面板下方的背景也由同一层 BackdropFilter 变模糊。
class _KeepClearClipper extends CustomClipper<Path> {
  const _KeepClearClipper(this.hole, {this.blurAgain});

  final Rect hole;
  final Rect? blurAgain;

  @override
  Path getClip(Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(hole, Radius.circular(AppRadius.xl)));
    if (blurAgain != null && !blurAgain!.isEmpty) {
      path.addRect(blurAgain!);
    }
    return path;
  }

  @override
  bool shouldReclip(_KeepClearClipper oldClipper) =>
      oldClipper.hole != hole || oldClipper.blurAgain != blurAgain;
}

/// 把悬浮窗贴着锚点按钮放：按内容真实高度决定上下方，右缘对齐。
class _PopoverLayoutDelegate extends SingleChildLayoutDelegate {
  const _PopoverLayoutDelegate({
    required this.button,
    required this.target,
    required this.preferAbove,
    required this.width,
    required this.padding,
    required this.safeBottomLocal,
    required this.sideTracker,
  });

  final Rect? button;
  final Rect? target;
  final bool preferAbove;
  final double width;
  final EdgeInsets padding;
  final double? safeBottomLocal;
  final _PopoverSideTracker sideTracker;

  double get _safeTop => padding.top + _kMargin;

  double _safeBottom(Size size) => math.max(
        _safeTop,
        math.min(size.height - padding.bottom,
                safeBottomLocal ?? double.infinity) -
            _kMargin,
      );

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final Size size = constraints.biggest;
    final double safeTop = _safeTop;
    final double safeBottom = _safeBottom(size);
    final double safeHeight = math.max(0, safeBottom - safeTop);
    double room;
    if (button == null) {
      room = safeHeight;
    } else if (preferAbove) {
      final double roomAboveBtn = math.max(0, button!.top - _kGap - safeTop);
      final double roomBelowBtn =
          math.max(0, safeBottom - (button!.bottom + _kGap));
      room = math.max(roomAboveBtn, roomBelowBtn).clamp(0.0, safeHeight);
    } else {
      final Rect card = target ?? button!;
      final double roomAboveCard = math.max(0, card.top - _kGap - safeTop);
      final double roomBelowCard = math.max(0, safeBottom - (card.bottom + _kGap));
      final double rightLeft = math.max(card.right, button!.right) + _kGap;
      final double roomRight = (size.width - _kMargin) - rightLeft;
      final double roomLeft = (card.left - _kGap - width) - _kMargin;
      final bool canPlaceSide = roomRight >= width || roomLeft >= width;
      // 左右能放侧边栏时给满高度让面板自然展开；否则只给「卡片上方 / 下方」
      // 空隙更大的一侧高度，保证弹窗即使内部滚动也绝不压到卡片本体。
      room = canPlaceSide
          ? safeHeight
          : math
              .max(roomAboveCard, roomBelowCard)
              .clamp(0.0, safeHeight);
    }
    return BoxConstraints(maxWidth: width, maxHeight: math.max(0, room));
  }

  @override
  Size getSize(BoxConstraints constraints) => constraints.biggest;

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final placement = _resolvePopoverPlacement(
      button: button,
      target: target,
      width: childSize.width,
      panelHeight: childSize.height,
      viewport: size,
      padding: padding,
      safeBottomLocal: safeBottomLocal,
      preferAbove: preferAbove,
      previousSide: sideTracker.side,
    );
    sideTracker.side = placement.side;
    return Offset(placement.left, placement.top);
  }

  @override
  bool shouldRelayout(_PopoverLayoutDelegate oldDelegate) =>
      oldDelegate.button != button ||
      oldDelegate.target != target ||
      oldDelegate.preferAbove != preferAbove ||
      oldDelegate.width != width ||
      oldDelegate.padding != padding ||
      oldDelegate.safeBottomLocal != safeBottomLocal;
}

/// 模块悬浮窗内容：尺寸、外形（含旋转）、卡片 UI、前后移动、隐藏。
///
/// 所有操作都可通过点击完成（TalkBack 无需拖拽）。每次操作立即回调到网格层
/// （不依赖 Navigator.pop 返回结果），与改版前的管理面板同口径。
class DiscoverSectionPopoverBody extends StatefulWidget {
  const DiscoverSectionPopoverBody({
    super.key,
    required this.section,
    required this.config,
    required this.onChanged,
    required this.onHide,
  });

  final DiscoverSection section;
  final DiscoverSectionConfig config;
  final ValueChanged<DiscoverSectionConfig> onChanged;
  final VoidCallback onHide;

  @override
  State<DiscoverSectionPopoverBody> createState() =>
      _DiscoverSectionPopoverBodyState();
}

class _DiscoverSectionPopoverBodyState
    extends State<DiscoverSectionPopoverBody> {
  late DiscoverSectionConfig _config = widget.config;

  DiscoverSection get _section => widget.section;

  DiscoverSection? get _prevVisible {
    final vis = _config.visible;
    final i = vis.indexOf(_section);
    if (i <= 0) return null;
    return vis[i - 1];
  }

  DiscoverSection? get _nextVisible {
    final vis = _config.visible;
    final i = vis.indexOf(_section);
    if (i < 0 || i >= vis.length - 1) return null;
    return vis[i + 1];
  }

  void _apply(DiscoverSectionConfig next) {
    if (mounted) setState(() => _config = next);
    widget.onChanged(next);
  }

  void _moveToOrderIndex(DiscoverSection target) {
    final from = _config.order.indexOf(_section);
    final to = _config.order.indexOf(target);
    if (from < 0 || to < 0) return;
    _apply(_config.moveTo(from, to));
  }

  void _close() => Navigator.of(context).maybePop();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final currentSize = _config.sizeOf(_section);
    final cardOn = _config.cardUiFor(_section);
    final currentShape = _config.shapeOf(_section);
    final isFm = _section == DiscoverSection.personalFm;
    final shapeSelectable = _config.shapeSelectableFor(_section);
    final currentRotation = _config.rotationOf(_section);
    final canRotate = _config.canRotateShape(_section);
    final nextRotation = (currentRotation + 90) % 360;
    final shapeTitle = isFm
        ? '歌曲封面外形'
        : (shapeSelectable ? '外形' : '外形（整行固定圆角矩形）');
    final labelStyle = tt.labelLarge?.copyWith(color: cs.onSurfaceVariant);
    final helperStyle = tt.bodySmall?.copyWith(color: cs.onSurfaceVariant);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(_section.icon, color: cs.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text('管理${_section.label}', style: tt.titleMedium),
              ),
            ],
          ),
          if (isFm)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '固定整行，仅可上下移动位置或隐藏；外形作用于卡片内的歌曲封面',
                style: helperStyle,
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: Text('尺寸', style: labelStyle),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final size in _section.allowedSizes)
                  ChoiceChip(
                    key: ValueKey('discover-size-${_section.name}-${size.name}'),
                    label: Text(size.label),
                    selected: size == currentSize,
                    onSelected: (_) => _apply(_config.withSize(_section, size)),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: Text(shapeTitle, style: labelStyle)),
              if (!shapeSelectable)
                Text('选小档后可改', style: helperStyle)
              else
                Tooltip(
                  message: '旋转外形，当前 $currentRotation°，点按转到 $nextRotation°',
                  child: Semantics(
                    container: true,
                    button: true,
                    enabled: canRotate,
                    label: '旋转${_section.label}外形，当前 $currentRotation°',
                    child: TextButton.icon(
                      key: ValueKey('discover-shape-rotate-${_section.name}'),
                      onPressed: canRotate
                          ? () => _apply(_config.withRotation(_section, nextRotation))
                          : null,
                      icon: const Icon(Icons.rotate_right, size: 18),
                      label: Text(
                        canRotate ? '旋转 $currentRotation°' : '旋转不可用',
                        style: tt.labelMedium,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (!shapeSelectable)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '整行档位固定为圆角矩形；切回小档后外形按钮恢复可用',
                style: helperStyle,
              ),
            )
          else if (!canRotate)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '圆角矩形旋转无变化；换成其它外形后可旋转',
                style: helperStyle,
              ),
            )
          else
            const SizedBox(height: 4),
          _ShapeStrip(
            section: _section,
            current: currentShape,
            rotation: currentRotation,
            enabled: shapeSelectable,
            onSelected: (shape) => _apply(_config.withShape(_section, shape)),
          ),
          const SizedBox(height: 8),
          if (_section.supportsCardUi)
            AppSwitchTile(
              key: ValueKey('discover-menu-card-ui-${_section.name}'),
              contentPadding: EdgeInsets.zero,
              title: const Text('卡片 UI'),
              subtitle: const Text('整行档使用轮播 / 大卡形态'),
              value: cardOn,
              onChanged: (v) => _apply(_config.withSectionCardUi(_section, v)),
            ),
          // 拖拽排序的无障碍等价动作。
          Row(
            children: [
              Expanded(
                child: TextButton.icon(
                  key: ValueKey('discover-menu-move-up-${_section.name}'),
                  onPressed:
                      _prevVisible == null ? null : () => _moveToOrderIndex(_prevVisible!),
                  icon: const Icon(Icons.keyboard_arrow_up, size: 18),
                  label: const Text('向前移动'),
                ),
              ),
              Expanded(
                child: TextButton.icon(
                  key: ValueKey('discover-menu-move-down-${_section.name}'),
                  onPressed:
                      _nextVisible == null ? null : () => _moveToOrderIndex(_nextVisible!),
                  icon: const Icon(Icons.keyboard_arrow_down, size: 18),
                  label: const Text('向后移动'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: M3ETextButton(
                  key: const ValueKey('discover-menu-hide'),
                  onPressed: () {
                    widget.onHide();
                    _close();
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.visibility_off_outlined, color: cs.error),
                      const Gap(AppSpacing.sm),
                      Text('隐藏此模块', style: TextStyle(color: cs.error)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: M3EFilledButton(
                  key: const ValueKey('discover-menu-done'),
                  onPressed: _close,
                  child: const Text('完成'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 「添加」悬浮窗内容：列出被隐藏的模块，点按恢复显示。
class DiscoverAddModulePopoverBody extends StatefulWidget {
  const DiscoverAddModulePopoverBody({
    super.key,
    required this.config,
    required this.onChanged,
  });

  final DiscoverSectionConfig config;
  final ValueChanged<DiscoverSectionConfig> onChanged;

  @override
  State<DiscoverAddModulePopoverBody> createState() =>
      _DiscoverAddModulePopoverBodyState();
}

class _DiscoverAddModulePopoverBodyState
    extends State<DiscoverAddModulePopoverBody> {
  late DiscoverSectionConfig _config = widget.config;

  void _restore(DiscoverSection section) {
    final next = _config.restore(section);
    setState(() => _config = next);
    AppHaptics.lightImpact(HapticCategory.control);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hidden = _config.hiddenComponents;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Text('添加组件', style: Theme.of(context).textTheme.titleMedium),
          ),
          if (hidden.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  '暂无可添加的组件',
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            )
          else
            for (final section in hidden)
              ListTile(
                key: ValueKey('discover-add-item-${section.name}'),
                leading: Icon(section.icon, color: cs.primary),
                title: Text(section.label),
                subtitle: const Text('已隐藏，点按添加回发现页'),
                trailing: Icon(Icons.add, color: cs.primary),
                onTap: () => _restore(section),
              ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: M3EFilledButton(
              key: const ValueKey('discover-add-done'),
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('完成'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 外形选择网格：每项「形状在上、文字在下」紧凑卡片，多行 Wrap 自动换行。
///
/// 320dp 面板内可用宽 288dp：每项宽 52 + 间距 6，正好每行 5 项，10 个外形排成
/// 两行全部完整展示。旧版单行横向滚动会在视口右缘把「饼干」等文字拦腰切半；
/// 改 Wrap 后不再有任何文字被横向裁切，也无需横向拖动。
///
/// 整行档位（非 FM）下整体禁用（变灰、不可点）——此时该模块外形已回落为圆角。
class _ShapeStrip extends StatelessWidget {
  const _ShapeStrip({
    required this.section,
    required this.current,
    required this.enabled,
    required this.onSelected,
    this.rotation = 0,
  });

  final DiscoverSection section;
  final DiscoverCardShape current;
  final bool enabled;
  final ValueChanged<DiscoverCardShape> onSelected;

  /// 当前外形的旋转角度：只作用于选中项的缩略图，直观看到旋转后的轮廓。
  final int rotation;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        child: Padding(
          key: ValueKey('discover-shape-strip-${section.name}'),
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Wrap(
            spacing: 6,
            runSpacing: 8,
            children: [
              for (final shape in DiscoverCardShape.values)
                _ShapeStripOption(
                  section: section,
                  shape: shape,
                  selected: shape == current,
                  rotation: shape == current ? rotation : 0,
                  enabled: enabled,
                  onTap: () => onSelected(shape),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ShapeStripOption extends StatelessWidget {
  const _ShapeStripOption({
    required this.section,
    required this.shape,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.rotation = 0,
  });

  final DiscoverSection section;
  final DiscoverCardShape shape;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final int rotation;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = enabled ? shape.label : '${shape.label}，整行档位不可选';
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        key: ValueKey('discover-shape-${section.name}-${shape.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 52,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: selected ? cs.secondaryContainer : Colors.transparent,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: selected ? cs.primary : cs.outlineVariant.withValues(alpha: 0.4),
                    width: selected ? 1.6 : 1,
                  ),
                ),
                alignment: Alignment.center,
                child: DiscoverShapeSwatch(
                  shape: shape,
                  size: 28,
                  selected: selected,
                  rotation: rotation,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                shape.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: tt.labelSmall?.copyWith(
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
