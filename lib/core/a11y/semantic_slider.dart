// 读屏（TalkBack）滑块语义包装器。
//
// ## 为什么需要它
//
// `M3ESlider`（m3e_core 1.1.6）自身**零 Semantics** —— 标准构建下整条滑轨
// 对读屏是不存在的：读不出是什么、读不出当前值、也没有任何增减动作。
// 而 Flutter 原生 `Slider` 自带完整滑块语义（`config.isSlider = true` +
// `onIncrease/onDecrease` + value 三件套），TV 构建走的 `RemoteSlider` 内部
// 正是原生 Slider，所以**只有标准构建缺这一层**。
//
// 本包装器只服务「自绘/第三方滑块」：给子树补 `slider: true` + label + value +
// 增减动作，让读屏的上下滑手势能真正改变数值。
//
// ## 两条硬纪律
//
// 1. **必须同时接 `onIncrease`/`onDecrease`。** 只标 `slider: true` 而不给动作，
//    读屏会念「可调」却怎么划都不动 —— 比不加语义更糟（用户会以为是自己操作错）。
// 2. **不要包在已有原生语义的滑块外面。** TV 分支的 `RemoteSlider`、原生
//    `Slider` 自身已带滑块语义，再包一层会撞成两个语义节点，读屏重复播报。
//    调用方必须守着「只在 M3ESlider 分支包」这条口径。
//
// ## 为什么 Actions 而不是重复实现回调
//
// 增减走调用方给的同一个 `onChanged`/`onChangeEnd`（与拖动拖到底再松手完全等价），
// 不新增第二套写盘路径。步长按量程比例推算，见 [SemanticSlider.step]。
import 'package:flutter/widgets.dart';

/// 给任意滑块子树补读屏语义。
///
/// [label] 是控件名（如「界面背景模糊」），[valueText] 是当前值的已格式化文案
/// （如「50%」/「+200ms」）。[value]/[min]/[max] 用于推算步长与播报目标值。
class SemanticSlider extends StatelessWidget {
  const SemanticSlider({
    super.key,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.enabled = true,
    this.onChanged,
    this.onChangeEnd,
    required this.child,
  });

  /// 控件名，读屏在数值之前念它。
  final String label;

  /// 当前值的已格式化文案（调用方算好，与界面上显示的完全一致）。
  final String valueText;

  final double value;
  final double min;
  final double max;

  /// 离散档位数；有值时刻度按档播报。
  final int? divisions;

  final bool enabled;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  final Widget child;

  bool get _interactive => enabled && onChanged != null;

  /// 单次增减步长：量程的 1/20（全程约 20 次手势走满），与 TV 音量条 / 伴唱
  /// 的 5% 同一口径。有 [divisions] 时不小于一档，避免「手势走两步、值只动一格」。
  double get _step {
    final double span = (max - min).abs();
    if (span <= 0) return 0;
    double s = span / 20;
    final int? d = divisions;
    if (d != null && d > 0) {
      final double perDivision = span / d;
      if (perDivision > 0 && s < perDivision) s = perDivision;
    }
    return s;
  }

  double _clamp(double v) => v.clamp(min, max).toDouble();

  /// 增减目标的播报文案。[valueText] 只对应「当前值」，换值后没法凭空格式化，
  /// 故退化成朴素数值读法 —— 宁可读得朴素，也不能把旧值念成新值。
  String _targetText(double v) {
    final double c = _clamp(v);
    if (divisions != null) return '${c.round()}';
    // 量程 ≤10 的多为 0..1 比例类（音量/透明度/强度）：按百分比播报
    if ((max - min).abs() <= 10) return '${(c * 100).round()}%';
    return c.toStringAsFixed(1);
  }

  void _nudge(double target) {
    final double next = _clamp(target);
    if ((next - value).abs() < 1e-9) return;
    onChanged?.call(next);
    onChangeEnd?.call(next);
  }

  @override
  Widget build(BuildContext context) {
    // `container: true` 是**必须**的，不是可选项。
    //
    // 不加它时这个节点不是语义边界，兄弟/祖先的文字会合并进来：实测在设置页，
    // 「标题」「当前值」两个 Text 与滑条被合并成**一个巨大的父节点**
    // （content-desc = "20 20% 4.0 猜你想找"，覆盖整页），Android 侧连一个
    // SeekBar 都收不到 —— 读屏既不能逐项浏览，也无法对它做上下滑调节。
    // 设成边界后，本节点单独持有 slider 角色/名字/值/增减动作。
    return Semantics(
      container: true,
      slider: true,
      label: label,
      value: valueText,
      enabled: enabled,
      increasedValue: _targetText(value + _step),
      decreasedValue: _targetText(value - _step),
      onIncrease: _interactive ? () => _nudge(value + _step) : null,
      onDecrease: _interactive ? () => _nudge(value - _step) : null,
      child: child,
    );
  }
}
