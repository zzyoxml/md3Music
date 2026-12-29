import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/utils/app_haptics.dart';
import 'glass_chrome.dart';

/// 主要页面控件适配层：玻璃开走 prism_ui，玻璃关逐像素沿用原 Material 实现。
///
/// 判定条件每次都重算：全局开关 [kLiquidGlassEnabled] 变化后这些页面会重建，
/// 不需要额外的监听。
bool _glassOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// 玻璃模式下顶栏图标按钮的统一直径（dp）。
///
/// 各页面传进来的 `constraints` 只服务 Material 分支的紧凑尺寸；玻璃分支一律
/// 用这一档，避免「发现页 36 / 其它页 40」这种大小不一致。40 与底部导航
/// Dock 的选中透镜同量级，视觉上读作饱满正圆。
const double kGlassBarIconSide = 40;

/// 顶栏图标按钮按压 / 跟手位移时，形变最多能超出玻璃圆面多少（dp）。
///
/// AppBar 工具栏高 56dp，默认 `clipBehavior: Clip.hardEdge`（[AppBar] 内部
/// `ClipRect`）会把超出工具栏的绘制直接裁掉；而玻璃圆面只有 40dp，上下各只剩
/// 8dp、右侧（最末一枚动作按钮贴屏幕边）只剩自身外圈留白的 6dp。
/// `ElasticPress` 的极端形变 ≈ 按压胀大半量（含弹簧过冲）+ 拉伸 + 跟手位移：
/// - 原值 maxGrowth 8 / maxPull 4：4.4 + 4.4×0.05 + 4 ≈ 9.4dp，超出 8/6dp
///   → 真机反馈「按住拖到极端时按钮上下端被裁切」；
/// - 现值 maxGrowth 6 / maxPull 2.2：3.3 + 3.3×0.0275 + 2.2 ≈ 5.6dp < 6dp，
///   整颗按钮（含弹簧过冲峰值）始终留在自身 52dp 宿主盒内，不再被 AppBar
///   的 ClipRect 或屏幕边缘裁切，同时保留跟手位移与按压弹性。
const double _kGlassBarPressMaxGrowth = 6;
const double _kGlassBarPressMaxPull = 2.2;

/// 设置类开关行：等价于 `SwitchListTile`，玻璃模式下换成 prism 列表行 + 开关。
///
/// 只对齐仓库实际用到的 `SwitchListTile` 参数（`dense` / `contentPadding`
/// 在弹层与三级页里有真实调用点）；其余参数不臆造 —— 需要时先补这里再改
/// 调用方，不得让调用方静默降级。
///
/// 「禁用」只有一种来源：`onChanged == null`。这与 material_ui 的
/// `SwitchListTile` 一致（该版本无 `enabled` 参数，设置页也是用 null 回调
/// 表达禁用），故不额外引入 `enabled`。
class AppSwitchTile extends StatelessWidget {
  const AppSwitchTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    this.onChanged,
    this.secondary,
    this.adaptive = false,
    this.dense,
    this.contentPadding,
  });

  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final Widget? secondary;

  /// 为 true 时关闭玻璃走 `SwitchListTile.adaptive`（iOS 风格）。
  final bool adaptive;

  /// 紧凑行高；null 沿用 `SwitchListTile` 的默认（受 `ListTileTheme.dense` 影响）。
  final bool? dense;

  /// 行内边距；null 沿用默认（玻璃分支为 prism 列表行的 16 横向内边距）。
  final EdgeInsetsGeometry? contentPadding;

  @override
  Widget build(BuildContext context) {
    // 开关切换的震动统一收口在这里：调用点不必各自再发一次（发了会震两
    // 下），也没漏发的——「有些开关没震动」的根因就是分散的手动调用。
    // 类别 control（设置项开关）；闸门与总开关都在 AppHaptics 内。
    final ValueChanged<bool>? handleChanged = onChanged == null
        ? null
        : (v) {
            AppHaptics.lightImpact(HapticCategory.control);
            onChanged!(v);
          };
    if (!_glassOn()) {
      return adaptive
          ? SwitchListTile.adaptive(
              title: title,
              subtitle: subtitle,
              value: value,
              onChanged: handleChanged,
              secondary: secondary,
              dense: dense,
              contentPadding: contentPadding,
            )
          : SwitchListTile(
              title: title,
              subtitle: subtitle,
              value: value,
              onChanged: handleChanged,
              secondary: secondary,
              dense: dense,
              contentPadding: contentPadding,
            );
    }
    // prism.ListRow 只是布局行，整行点击要自己包一层；禁用时不响应。
    //
    // 禁用视觉只交给 prism.Switch 自己（它在 onChanged 为 null 时会切换到
    // 置灰配色）。**不给整行套 Opacity**：那会把玻璃判为离屏、采样不到背景
    // （同本文件 GlassCircleButton 的既有结论），整行会变成灰块。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: handleChanged == null ? null : () => handleChanged(!value),
      child: prismThemed(
        context,
        prism.ListRow(
          // material_ui 的 dense 是「更小的行高 + 更紧的竖向留白」，
          // 这里映射到 prism 列表行对应的两个度量，保持开关切换时行高不跳变。
          minHeight: (dense ?? false) ? 44 : prism.listRowMinHeight,
          minVerticalPadding: (dense ?? false) ? 4 : prism.listRowVerticalPadding,
          // ListRow 内部对左右取 `max(安全区, 本内边距)`，不是相加，
          // 所以传 EdgeInsets.zero 时也不会比 Material 侧多出留白。
          padding: contentPadding ?? const EdgeInsets.symmetric(horizontal: 16),
          leading: secondary,
          title: title,
          subtitle: subtitle,
          trailing: prism.Switch(value: value, onChanged: handleChanged),
        ),
      ),
    );
  }
}

/// 图标按钮：等价于 Material `IconButton`，玻璃模式下换成 prism 图标按钮。
class AppIconButton extends StatelessWidget {
  const AppIconButton({
    super.key,
    required this.onPressed,
    required this.icon,
    this.tooltip,
    this.iconSize,
    this.padding,
    this.visualDensity,
    this.constraints,
  });

  final VoidCallback? onPressed;
  final Widget icon;
  final String? tooltip;
  final double? iconSize;
  final EdgeInsetsGeometry? padding;
  final VisualDensity? visualDensity;

  /// 仅用于 Material 分支的紧凑尺寸限制；玻璃分支用同值外包一层约束。
  final BoxConstraints? constraints;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return IconButton(
        onPressed: onPressed,
        icon: icon,
        tooltip: tooltip,
        iconSize: iconSize,
        padding: padding,
        visualDensity: visualDensity,
        constraints: constraints,
      );
    }
    // prism 的 VisualDensity 与 Material 的不是同一类型，玻璃分支只保留尺寸。
    //
    // 玻璃模式下的图标按钮 = **正圆玻璃** + [prism.ElasticPress]：
    // 参考 FlClash 的顶栏按钮就是「胶囊玻璃 + 按压缩放/跟随手指拉伸」，圆角取
    // 边长的 1/2 得到正圆；外层对称留白让宿主保持正方，互不贴死。
    // 图标颜色取外层（Material）的 IconTheme，避免 prism 主题改掉配色。
    return ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) {
        final Color iconColor =
            IconTheme.of(context).color ??
            Theme.of(context).colorScheme.onSurface;
        final double side = kGlassBarIconSide;
        final double glyphSize = iconSize ?? (side * 0.52);
        // 顶栏按钮的玻璃底随「是否离开列表顶部」淡入淡出（见 glass_chrome）：
        // 到顶部时只留图标，开始滚动后玻璃圆面才浮出来。图标必须放在**淡入层
        // 之外**（Stack 的兄弟节点），否则整体淡出会把图标一起淡掉、按钮像消失了。
        // 普通 Opacity 不能在这里用：它会把玻璃面板判为离屏、采不到背景，故
        // 交给 prism 专门为此提供的 [prism.LiquidGlassFade]。
        Widget pane = prism.LiquidGlass(
          style: glassPillStyleOf(context),
          // 正圆走 **corners 分支**（半径取 shortestSide/2）：40×40 方块
          // 四角半径 20 就是内切正圆，且保留 rim 高光、阴影等全部
          // 玻璃质感。此前的 `_CircleClipper` 让 LiquidGlass 走
          // outline 分支 —— 该分支 assert 禁用阴影、也不画 rim
          // 高光，圆形玻璃失去边缘立体感，真机上看着「不是正圆」。
        );
        // 不在玻璃顶栏内时（排序弹层 / 播放页 / body 工具栏）没有 Scope，
        // 玻璃面常显，行为与改造前一致。
        final Animation<double>? presence = GlassChromeScope.maybeOf(context);
        if (presence != null) {
          pane = prism.LiquidGlassFade(opacity: presence, child: pane);
        }
        Widget button = prismThemed(
          context,
          prism.ElasticPress(
            // 限制放大/拉伸幅度，保证按压 + 跟手位移的峰值绘制仍落在按钮
            // 自身的 52dp 宿主盒内（AppBar 按工具栏边界硬裁切，超界即被切）。
            maxGrowth: _kGlassBarPressMaxGrowth,
            maxPull: _kGlassBarPressMaxPull,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPressed,
              child: SizedBox.square(
                dimension: side,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(child: pane),
                    IconTheme.merge(
                      data: IconThemeData(color: iconColor, size: glyphSize),
                      child: icon,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        if (tooltip != null) {
          button = Tooltip(message: tooltip!, child: button);
        }
        return Padding(
          // 对称留白：宿主保持正方，按压形变上下左右均匀；
          // 之前的「横 4 / 纵 6」会把宿主撑成横向扁盒，圆看着像椭圆。
          padding: const EdgeInsets.all(6),
          child: button,
        );
      },
    );
  }
}

/// 玻璃返回按钮：与顶栏图标按钮同一套正圆玻璃，替代 Material 自带的
/// [BackButton]（后者是裸图标，不参与玻璃改造）。
class AppBackButton extends StatelessWidget {
  const AppBackButton({super.key, this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return AppIconButton(
      icon: const Icon(Icons.arrow_back),
      onPressed: onPressed ?? () => Navigator.maybePop(context),
    );
  }
}

/// 玻璃模式下悬浮圆形按钮的直径（dp）。与 Material 中等 FAB 同档（56），
/// 玻璃开切换时尺寸不跳变。
const double kGlassFabSide = 56;

/// 悬浮圆形玻璃按钮：等价 Material FAB（[M3EFab] 中等档 56 / 图标 24 /
/// 圆角 16），玻璃模式下换成与顶栏图标按钮同一套正圆玻璃。
///
/// 与 [AppIconButton] 的分工：顶栏按钮 36dp 且受 AppBar 裁切约束、按压缩放要
/// 内缩留白；本类供浮动 FAB 使用 —— 更大直径、无裁切约束、不额外内缩留白
/// （边距由 Scaffold 的 FAB 槽位承担）。
class GlassFab extends StatelessWidget {
  const GlassFab({
    super.key,
    required this.onPressed,
    required this.icon,
    this.tooltip,
    this.iconSize,
  });

  final VoidCallback? onPressed;
  final Widget icon;
  final String? tooltip;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return M3EFab(onPressed: onPressed, icon: icon);
    }
    // 与 AppIconButton 同一套视觉语汇：正圆玻璃 + [prism.ElasticPress]。
    // 图标颜色取外层 IconTheme，回落到 onSurface，避免 prism 主题改掉配色。
    return ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) {
        final Color iconColor =
            IconTheme.of(context).color ??
            Theme.of(context).colorScheme.onSurface;
        final double glyph = iconSize ?? 24.0;
        Widget button = prismThemed(
          context,
          prism.ElasticPress(
            maxGrowth: 8,
            maxPull: 4,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPressed,
              child: SizedBox.square(
                dimension: kGlassFabSide,
                child: prism.LiquidGlass(
                  style: glassPillStyleOf(context),
                  // 正圆走 corners 分支（半径=shortestSide/2），保留 rim/阴影
                  // （同 AppIconButton 的说明）。
                  child: Center(
                    child: IconTheme.merge(
                      data: IconThemeData(color: iconColor, size: glyph),
                      child: icon,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        if (tooltip != null) {
          button = Tooltip(message: tooltip!, child: button);
        }
        return button;
      },
    );
  }
}

/// 图片头图上叠放的玻璃圆钮（歌手页 `歌手详情 / 播放全部 / 关注` 这一行）。
///
/// 与 [AppIconButton] 的差别：直径由调用方给定（这一行三颗是 56 / 56 / 80
/// 三种直径，不能统一），图标颜色也显式传入而不是取外层 IconTheme —— 按钮
/// 压在写真上，强调程度靠图标色（primary / onSurface / error）区分。玻璃面
/// 统一走 [glassPillStyleOf]，档位切换与自定义参数照常生效。
///
/// 只在玻璃分支使用；非玻璃由调用方保留原 M3E 按钮（两种实现的尺寸/间距
/// 必须一致，否则开关切换时整行会跳变）。
class GlassCircleButton extends StatelessWidget {
  const GlassCircleButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.side,
    this.iconColor,
    this.iconSize,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget icon;

  /// 正圆直径（dp）。
  final double side;

  /// 图标色；null 取主题 onSurface。
  final Color? iconColor;

  /// 图标尺寸；null 沿用外层 IconTheme（与 Material 分支的默认图标尺寸一致）。
  final double? iconSize;

  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    // 禁用态只淡图标、不套 Opacity：普通透明度会破坏玻璃面板的背景采样
    // （见 secondary_mini_player 的同一条注意事项），整颗淡下去还会变成灰块。
    final Color base = iconColor ?? Theme.of(context).colorScheme.onSurface;
    final Color resolved =
        enabled ? base : base.withValues(alpha: 0.38);
    Widget button = ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) => prismThemed(
        context,
        prism.ElasticPress(
          // 禁用时不吃按压形变，避免「看着能点」。
          enabled: enabled,
          maxGrowth: 8,
          maxPull: 4,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: SizedBox.square(
              dimension: side,
              child: prism.LiquidGlass(
                style: glassPillStyleOf(context),
                // 正圆走 corners 分支（半径=shortestSide/2），保留 rim/阴影
                // （同 AppIconButton 的说明）。
                child: Center(
                  child: IconTheme.merge(
                    data: IconThemeData(color: resolved, size: iconSize),
                    child: icon,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

/// 玻璃态的**任意外形**按钮：尺寸与轮廓都由调用方给定。
///
/// 与 [GlassCircleButton] 的差别只有两点：尺寸不再是正方（胶囊要横向）、
/// 轮廓不再只有正圆/胶囊，可以传 [Shapes] 走 `M3EClipper`。玻璃开关切换时
/// 形状必须与 Material 分支一致，否则整行会闪一下。
///
/// prism 要求 clipper 的路径「从中心出发的每条射线只穿过一次」，cookie /
/// sunny 这类星形轮廓天然满足；用户自定义档的拖动参数照常生效。
class GlassShapeButton extends StatelessWidget {
  const GlassShapeButton({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.size,
    this.shape,
    this.iconColor,
    this.iconSize,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget icon;

  /// 按钮外框尺寸（dp）。
  final Size size;

  /// 非空：按该 shapes 轮廓裁玻璃面；null：胶囊（圆角 = 高度/2）。
  final Shapes? shape;

  /// 图标色；null 取主题 onSurface。
  final Color? iconColor;

  /// 图标尺寸；null 沿用外层 IconTheme。
  final double? iconSize;

  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    // 禁用态只淡图标、不套 Opacity：普通透明度会破坏玻璃面板的背景采样。
    final Color base = iconColor ?? Theme.of(context).colorScheme.onSurface;
    final Color resolved = enabled ? base : base.withValues(alpha: 0.38);
    final Shapes? shape = this.shape;
    Widget button = ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被 glassPillStyleOf 忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) => prismThemed(
        context,
        prism.ElasticPress(
          enabled: enabled,
          maxGrowth: 8,
          maxPull: 4,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: prism.LiquidGlass(
                style: glassPillStyleOf(context),
                // 有轮廓走 clipper（玻璃面按路径折射），没有就走圆角分支。
                clipper: shape == null ? null : M3EClipper(shape),
                borderRadius: shape == null
                    ? BorderRadius.all(Radius.circular(size.height / 2))
                    : null,
                child: Center(
                  child: IconTheme.merge(
                    data: IconThemeData(color: resolved, size: iconSize),
                    child: icon,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (tooltip != null) {
      button = Tooltip(message: tooltip!, child: button);
    }
    return button;
  }
}

/// 裸开关：等价于 Material `Switch`，玻璃模式下换成 prism 开关。
///
/// 用于自定义行布局里单独出现的开关（如 LaunchPad 编辑托盘的固定开关）。
class AppSwitch extends StatelessWidget {
  const AppSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return Switch(value: value, onChanged: onChanged);
    }
    return prismThemed(
      context,
      prism.Switch(value: value, onChanged: onChanged),
    );
  }
}

/// 实心按钮：等价于 Material `FilledButton`，玻璃模式下换成 prism 实心按钮。
class AppFilledButton extends StatelessWidget {
  const AppFilledButton({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return FilledButton(onPressed: onPressed, child: child);
    }
    return prismThemed(
      context,
      prism.FilledButton(onPressed: onPressed, child: child),
    );
  }
}

/// 描边按钮：等价于 Material `OutlinedButton`，玻璃模式下换成 prism 描边按钮。
///
/// 与 [AppFilledButton] / [AppTextButton] 同一模态：玻璃开走 prism，玻璃关
/// 逐像素沿用 Material 实现。用于「一起听」广场页底部「房间号加入」这类
/// 次操作按钮。
class AppOutlinedButton extends StatelessWidget {
  const AppOutlinedButton({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return OutlinedButton(onPressed: onPressed, child: child);
    }
    return prismThemed(
      context,
      prism.OutlinedButton(onPressed: onPressed, child: child),
    );
  }
}

/// 带真实折射面的玻璃胶囊按钮（区别于 [AppFilledButton] 的实心 prism 按钮）。
///
/// 用于需要「看得见玻璃质感」的独立操作（如一起听广场底部的创建/加入）。
/// 玻璃开：`prism.LiquidGlass` 药丸面 + [prism.ElasticPress] 弹性按压；
/// 玻璃关：本组件不渲染（调用方走原 Material/M3E 按钮），保证逐像素不变。
class GlassPillButton extends StatelessWidget {
  const GlassPillButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.primary = false,
    this.height = 48,
  });

  final VoidCallback? onPressed;
  final Widget child;

  /// 主操作：前景用主题主色（次操作用 onSurface），玻璃面共用档位样式。
  final bool primary;

  /// 按钮高度（同时决定药丸圆角半径）。
  final double height;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final ColorScheme cs = Theme.of(context).colorScheme;
    final Color foreground = primary ? cs.primary : cs.onSurface;
    return ValueListenableBuilder<GlassStyleOverrides>(
      // 自定义档拖动参数即时生效；标准 / 极致档下该值被忽略。
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) => prismThemed(
        context,
        prism.ElasticPress(
          enabled: enabled,
          maxGrowth: 6,
          maxPull: 3,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: SizedBox(
              height: height,
              child: prism.LiquidGlass(
                style: glassPillStyleOf(context),
                // 药丸圆角：半径取高度一半，保留 rim 高光与折射（走 corners 分支）。
                borderRadius: BorderRadius.all(Radius.circular(height / 2)),
                child: Center(
                  child: IconTheme.merge(
                    data: IconThemeData(color: foreground, size: 20),
                    child: DefaultTextStyle(
                      style: TextStyle(
                        color: foreground,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 文本按钮：等价于 Material `TextButton`，玻璃模式下换成 prism 文本按钮。
class AppTextButton extends StatelessWidget {
  const AppTextButton({
    super.key,
    required this.onPressed,
    required this.child,
  });

  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!_glassOn()) {
      return TextButton(onPressed: onPressed, child: child);
    }
    return prismThemed(
      context,
      prism.TextButton(onPressed: onPressed, child: child),
    );
  }
}
