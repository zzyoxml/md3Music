// `M3ESlider` + 读屏语义。
//
// ## 为什么需要它
//
// `M3ESlider`（m3e_core 1.1.6）**自身零 Semantics**：标准构建下整条滑轨对
// TalkBack 不存在 —— 读不出是什么、读不出当前值、也没有任何增减动作。
// Flutter 原生 `Slider` 自带完整滑块语义，TV 构建走的 `RemoteSlider` 内部正是
// 原生 Slider，所以缺的只有 M3ESlider 这一路。
//
// 本类只是把 [SemanticSlider] 的语义层和 `M3ESlider` 的样式层拼在一起，
// **参数与 `M3ESlider` 完全一致**，迁移时把类名一换、补一个 [semanticLabel]
// 即可，不改变任何视觉与交互。
//
// ## 与 [SemanticSlider] 的分工
//
// - [SemanticSlider]：给**任意**滑块子树补语义（原生 Slider、自绘轨道等）。
// - 本类：`M3ESlider` 的专用快捷方式，省掉手写那层 `child:`。
//
// 两者都不该套在已有原生滑块语义的控件外（TV 的 `RemoteSlider`、原生
// `Slider`）：重复的 slider 语义会撞成两个节点，读屏重复播报。
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;

import 'semantic_slider.dart';

/// [M3ESlider] 的读屏可用版本：多一个 [semanticLabel]，其余参数一一对应。
class A11ySlider extends StatelessWidget {
  const A11ySlider({
    super.key,
    required this.semanticLabel,
    required this.value,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
    this.decoration,
    this.orientation = Axis.horizontal,
    this.motion = M3EMotion.expressiveSpatialFast,
    this.label,
    this.icon,
    this.trailingIcon = true,
    this.iconSize,
  });

  /// 读屏在数值之前念的控件名（如「界面背景模糊」）。
  ///
  /// 这一项是本类相对 `M3ESlider` **唯一新增**的参数，也是必须给的：读屏用户
  /// 听到一串数值却不知道在调什么，等于没用。
  final String semanticLabel;

  final double value;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final double min;
  final double max;
  final int? divisions;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;
  final M3ESliderDecoration? decoration;
  final Axis orientation;
  final M3EMotion motion;
  final String? label;
  final Widget? icon;
  final bool trailingIcon;
  final double? iconSize;

  /// 读屏播报的当前值文案：优先用调用方已格式化好的 [label]
  /// （界面右侧显示的那个字符串），没有则按量程粗略格式化。
  ///
  /// 这样读出来与屏幕上看到的完全一致，不会出现「屏幕写 30、读屏念 0.3」。
  String get _valueText {
    final String? l = label;
    if (l != null && l.isNotEmpty) return l;
    if (divisions != null) return value.round().toString();
    if ((max - min).abs() <= 10) return '${(value * 100).round()}%';
    return value.toStringAsFixed(1);
  }

  @override
  Widget build(BuildContext context) {
    return SemanticSlider(
      label: semanticLabel,
      valueText: _valueText,
      value: value,
      min: min,
      max: max,
      divisions: divisions,
      enabled: enabled,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
      child: M3ESlider(
        value: value,
        onChanged: onChanged,
        onChangeStart: onChangeStart,
        onChangeEnd: onChangeEnd,
        min: min,
        max: max,
        divisions: divisions,
        enabled: enabled,
        focusNode: focusNode,
        autofocus: autofocus,
        decoration: decoration,
        orientation: orientation,
        motion: motion,
        label: label,
        icon: icon,
        trailingIcon: trailingIcon,
        iconSize: iconSize,
      ),
    );
  }
}
