import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:material_ui/material_ui.dart';

/// 从按下到波纹铺满的默认总时长。
///
/// = 系统长按识别（[kLongPressTimeout] 500ms）+ 识别后再按 1500ms。
/// LaunchPad 的卡片与页面都读这一个常量，保证「波纹铺满」与「动作落地」
/// 落在同一时刻；改时长只改这里。
const Duration kLongPressRippleTotal = Duration(milliseconds: 2000);

/// 判定为「单击」的已播时长上限（= 系统长按阈值）。
///
/// [InkWell] 的 `confirm()` 在**单击完成**和**长按识别**两种时机都会被调用，
/// 回调本身不区分二者，只能靠「波纹已经播了多久」判断。
const Duration _tapCutoff = kLongPressTimeout;

/// 单击确认后把波纹快速推到终点的时长。
const Duration _tapSettle = Duration(milliseconds: 160);

/// 淡出时长（波纹消失）。
const Duration _fadeOutDuration = Duration(milliseconds: 220);

/// 松手后回缩时长。
///
/// 要明显快于扩散（2s），让「松手 → 收回」读作一次干脆的撤销，
/// 而不是又一段进度。180ms 与点到即止的界面反馈同量级。
const Duration _retractDuration = Duration(milliseconds: 180);

/// 回缩完成后再淡出的尾巴长度（半径已收干净，只剩透明度在退）。
const Duration _fadeOutTail = Duration(milliseconds: 80);

/// 淡入时长：按下即显形，不要拖。
const Duration _fadeInDuration = Duration(milliseconds: 60);

/// 测试用探针：非 null 时，每绘制一帧就把当前波纹半径回报一次。
///
/// 只读、不参与任何决策 —— 存在的意义是让测试能断言「波纹在长按识别后
/// 仍在继续增长」，而不是靠复刻一份实现逻辑来自我验证。
/// 生产路径恒为 null（零开销）。
@visibleForTesting
void Function(double radius)? probeLongPressRippleRadii;

/// 当前是否有手指压在某张 LaunchPad 卡片上（由卡片的手势回调写入）。
///
/// 存在的理由：长按识别时 ink 宿主会调 `cancel()`（tap 判负），而真正松手
/// 之后它**不会**再回调 —— 光靠 `cancel()` 分不清「长按识别」与「松手」。
/// 卡片在指针抬起/取消时把本标志置 false，波纹据此判断 `cancel()` 该不该
/// 收尾。用它而不是时间判断，是因为 widget 测试的假时钟不推进
/// `DateTime.now()` / `Stopwatch`，时间判据在测试里无法验证。
final ValueNotifier<bool> kLaunchPadCardPressed = ValueNotifier<bool>(false);

/// 长按进度波纹：把 ink 的扩散节奏拉长到与长按总时长一致，
/// 让「波纹铺满卡片」这件事本身读作进度条。
///
/// **为什么需要自建 factory**：material_ui 自带的 `InkRipple` 把扩散时长
/// 写成了私有常量（`_kRadiusDuration = 225ms`、未确认态 1s），既不可配置、
/// 也没有「扩散完成」回调，无法表达 2s 的长按进度。
/// `InteractiveInkFeatureFactory` / `InteractiveInkFeature` 是库的公开扩展点
/// （`InkSparkle` / `InkRipple` 自己就是这么实现的），因此在这里自定义节奏。
///
/// **它是绘制，不是覆盖层**：波纹由 `Material` 的 ink 宿主（`_RenderInkFeatures`）
/// 在本卡片的绘制阶段画出，没有任何 `OverlayEntry`、不参与命中测试。
/// 这一点是硬要求 —— 早前的自绘按压波插在根 Overlay 上且吞掉全屏触摸，
/// 曾导致「点已固定板块后整页点不动」，不得回退到那种做法。
///
/// 使用方：`_launchpad_card.dart`（LaunchPad 网格卡片）。
@immutable
class LongPressRippleFactory extends InteractiveInkFeatureFactory {
  const LongPressRippleFactory({
    this.growDuration = kLongPressRippleTotal,
    this.cutoff = _tapCutoff,
  });

  /// 从按下到铺满的总时长。
  final Duration growDuration;

  /// 已播时长超过它才认作长按；短于它按单击快速收尾。
  final Duration cutoff;

  @override
  InteractiveInkFeature create({
    required MaterialInkController controller,
    required RenderBox referenceBox,
    required Offset position,
    required Color color,
    required TextDirection textDirection,
    bool containedInkWell = false,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    ShapeBorder? customBorder,
    double? radius,
    VoidCallback? onRemoved,
  }) {
    return _LongPressRipple(
      controller: controller,
      referenceBox: referenceBox,
      position: position,
      color: color,
      textDirection: textDirection,
      containedInkWell: containedInkWell,
      rectCallback: rectCallback,
      borderRadius: borderRadius,
      customBorder: customBorder,
      radius: radius,
      onRemoved: onRemoved,
      growDuration: growDuration,
      cutoff: cutoff,
    );
  }
}

class _LongPressRipple extends InteractiveInkFeature {
  _LongPressRipple({
    required super.controller,
    required super.referenceBox,
    required super.color,
    required this._position,
    required this.textDirection,
    required bool containedInkWell,
    RectCallback? rectCallback,
    BorderRadius? borderRadius,
    super.customBorder,
    double? radius,
    super.onRemoved,
    required this.growDuration,
    required this.cutoff,
  }) : _borderRadius = borderRadius ?? BorderRadius.zero,
       _targetRadius = _resolveTargetRadius(
         referenceBox,
         containedInkWell,
         rectCallback,
         radius,
       ),
       _clipCallback = _resolveClip(referenceBox, containedInkWell, rectCallback) {
    // 按下即起演，不等 confirm —— 这样「按住多久 = 波纹扩散多远」才成立。
    _fadeIn = AnimationController(duration: _fadeInDuration, vsync: controller.vsync)
      ..addListener(controller.markNeedsPaint)
      ..forward();

    _grow = AnimationController(duration: growDuration, vsync: controller.vsync)
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener(_handleGrowStatus)
      ..forward();

    _fade = AnimationController(
      duration: _fadeOutDuration,
      vsync: controller.vsync,
      value: 1.0, // 1 = 完全不透明；淡出时降到 0。
    )
      ..addListener(controller.markNeedsPaint)
      ..addStatusListener(_handleFadeStatus);

    // 长按识别之后 ink 宿主不再回调 cancel（`_currentSplash` 已被置空），
    // 所以松手收尾必须自己盯「手指是否还按着」。
    kLaunchPadCardPressed.addListener(_handlePressedChanged);

    controller.addInkFeature(this);
  }

  /// 波纹最浓时的不透明度（0..1）。
  ///
  /// 取 0.22：与常态水波纹同量级。长按波纹会持续两秒，太浓会糊住图标与文字。
  static const double _peakOpacity = 0.22;

  final Offset _position;
  final BorderRadius _borderRadius;
  final double _targetRadius;
  final RectCallback? _clipCallback;
  final TextDirection textDirection;

  /// 从按下到铺满的总时长（用于区分单击 / 长按）。
  final Duration growDuration;

  /// 已播时长超过它才认作长按。
  final Duration cutoff;

  late final AnimationController _fadeIn;
  late final AnimationController _grow;
  late final AnimationController _fade;

  /// 已释放标记：回缩可能由 notifier 回调触发，必须避免在 dispose 之后动控制器。
  bool _disposed = false;

  static RectCallback? _resolveClip(
    RenderBox referenceBox,
    bool containedInkWell,
    RectCallback? rectCallback,
  ) {
    if (rectCallback != null) return rectCallback;
    if (containedInkWell) return () => Offset.zero & referenceBox.size;
    return null;
  }

  static double _resolveTargetRadius(
    RenderBox referenceBox,
    bool containedInkWell,
    RectCallback? rectCallback,
    double? radius,
  ) {
    if (radius != null) return radius;
    final Size size =
        rectCallback != null ? rectCallback().size : referenceBox.size;
    final double d1 = size.bottomRight(Offset.zero).distance;
    final double d2 =
        (size.topRight(Offset.zero) - size.bottomLeft(Offset.zero)).distance;
    return math.max(d1, d2) / 2.0;
  }

  /// 按下已过去的时长（按 [_grow] 的进度折算）。
  Duration get _elapsed => growDuration * _grow.value;

  /// 用户输入被确认：单击则快速收尾，长按则让它自然铺满后淡出。
  ///
  /// 判据只有「已播时长」——[InkWell] 在单击完成与长按识别两处都会调
  /// `confirm()`，回调本身给不出区分信息。
  @override
  void confirm() {
    if (_elapsed < cutoff) {
      // 单击：缩短剩余行程，避免松手后还拖着一个慢慢长大的圈。
      _grow.animateTo(1.0, duration: _tapSettle);
    }
    // 长按：控制器本就按 growDuration 在走，不动它 —— 动作落地的那一刻
    // 波纹正好铺满，随即由 [_handleGrowStatus] 收尾淡出。
  }

  /// 松手 / 被滚动等手势接管时由 ink 宿主调用 —— **但长按识别也会走到这里**。
  ///
  /// 实测调用序（探针）：`[create, cancel, onLongPress, onLongPressUp]`，
  /// 且 `cancel` 落在约 376ms（长按识别点）。原因：手指静止按住到
  /// [kLongPressTimeout] 时，长按手势赢下竞技场，tap 判负触发
  /// `onTapCancel` → `handleTapCancel` → `_currentSplash.cancel()`。
  /// 此时手指还压在卡片上、长按正要开始计时，波纹**必须继续扩散**。
  ///
  /// 判据是 [kLaunchPadCardPressed]（手指是否还压着），**不是**时间：
  /// - 已调用 `cancel()` 但指针仍按着 → 这是长按识别，继续扩散；
  /// - 指针已抬起 → 真的松手（或滚动接管），立即回缩。
  ///
  /// 不用时间判断的原因：widget 测试的假时钟不推进 `DateTime.now()` /
  /// `Stopwatch`，时间判据在测试里既验不了、也容易在真机上因帧抖动误判。
  @override
  void cancel() {
    // 指针仍压着 → 这是长按识别触发的一次 cancel（tap 判负），不能停表。
    if (kLaunchPadCardPressed.value) return;
    _retract();
  }

  /// 立即回缩并淡出（松手 / 被滚动接管）。
  ///
  /// **必须真的缩回去**，不能只是原地淡出：长按识别之后 ink 宿主已把
  /// `_currentSplash` 置空，松手时不会再回调 [cancel]，所以收尾只能由本类
  /// 自己盯着 [kLaunchPadCardPressed] 完成（见构造函数里的监听）。
  /// 若只是停表淡出，波纹会停在一个很大的半径上凭空消失，观感像
  /// 「手松了圈还在那儿」。
  ///
  /// 回缩用 [Curve_easeInCubic] 这类「先慢后快」的曲线：收得越到后面越快，
  /// 读作「被吸回指尖」，而不是匀速缩小。
  void _retract() {
    if (_disposed) return;
    _grow.stop();
    _grow.animateBack(0.0, duration: _retractDuration, curve: Curves.easeInCubic);
    // 淡出比回缩长一点：半径先收干净再彻底透明，避免「缩到一半就消失」。
    _startFadeOut(_retractDuration + _fadeOutTail);
  }

  /// 监听「手指是否还按着」：一旦抬起就回缩。
  ///
  /// 这条路径覆盖长按识别之后的松手 —— 那时 ink 宿主已不再回调 [cancel]。
  void _handlePressedChanged() {
    if (kLaunchPadCardPressed.value) return; // 仍在按，继续扩散
    _retract();
  }

  void _handleGrowStatus(AnimationStatus status) {
    if (status.isCompleted) {
      // 铺满（长按到点）。动作此刻落地，随后自行淡出。
      _startFadeOut(_fadeOutDuration);
    }
  }

  void _startFadeOut(Duration duration) {
    if (_fade.isAnimating && _fade.status == AnimationStatus.reverse) return;
    _fade.animateTo(0.0, duration: duration);
  }

  void _handleFadeStatus(AnimationStatus status) {
    if (status.isDismissed) {
      dispose();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    kLaunchPadCardPressed.removeListener(_handlePressedChanged);
    _fadeIn.dispose();
    _grow.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  void paintFeature(Canvas canvas, Matrix4 transform) {
    final double shown = Curves.easeOut.transform(_fadeIn.value.clamp(0.0, 1.0)) *
        Curves.easeIn.transform(_fade.value.clamp(0.0, 1.0));
    final int alpha = (shown * _peakOpacity * 255).round();
    if (alpha <= 0) return;

    // 扩散曲线：起点很小（触点处一个点），终点铺满整卡 ——
    // 「从指尖长满整张卡片」，末端用 easeOutCubic 让收尾更慢、更容易读作快满了。
    // 扩散曲线**必须是线性**：这条波纹读作「进度条」，半径要匀速长到最后
    // 一刻，用户才看得出「还差多少」。
    //
    // 早期版本用 easeOutCubic，实测 400ms 就到 49%、800ms 到 78%，
    // 剩下 1.2 秒几乎静止 —— 体感正是「波纹扩散一下就停了 / 被打断」。
    // 进度语义不能用 easeOut（它是给「一次性入场动画」用的缓动）。
    final double grown = _grow.value;
    final double radius = _targetRadius * (0.06 + 0.94 * grown);
    probeLongPressRippleRadii?.call(radius);

    final Rect? rect = _clipCallback?.call();
    // 与 InkRipple 同一套观感：波纹向盒子中心收拢，而不是钉在触点上。
    final Offset center = Offset.lerp(
      _position,
      rect != null ? rect.center : referenceBox.size.center(Offset.zero),
      Curves.ease.transform(_grow.value),
    )!;

    paintInkCircle(
      canvas: canvas,
      transform: transform,
      paint: Paint()..color = color.withAlpha(alpha),
      center: center,
      radius: radius,
      textDirection: textDirection,
      customBorder: customBorder,
      borderRadius: _borderRadius,
      clipCallback: _clipCallback,
    );
  }
}
