import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';

/// P2-4：装饰性 M3E 形状的统一口径。
///
/// 红线（From M3E）：抽象形状**只做装饰 / 图片**，不用于文字密集容器，
/// 也不用在组件按钮外轮廓（按钮仍走 `M3EButtonShape` + `M3EClipper`）；
/// 封面 6dp 圆角不动。
///
/// 形状选 `c4SidedCookie`（圆润四边饼干形）作全站空态 / 无封面占位的
/// 统一装饰底：在 28–120dp 的小尺寸下轮廓仍然完整可辨，比 `flower`
/// （花瓣之间负空间窄，小尺寸易糊成一团）与 `softBurst`（尖角多，小图
/// 标上显碎）更耐缩。
const Shapes kM3EDecorShape = Shapes.c4SidedCookie;

/// 装饰形状底 + 居中图标：`AppEmptyState` 与无封面占位共用同一套形状语言。
///
/// 形状只当底，不承载文字；颜色成对传入（默认 `primaryContainer` /
/// `onPrimaryContainer`），调用方按场景换色也必须成对。
class M3EDecorIconPlate extends StatelessWidget {
  const M3EDecorIconPlate({
    super.key,
    required this.icon,
    required this.plateSize,
    required this.iconSize,
    this.plateColor,
    this.iconColor,
  });

  final IconData icon;
  final double plateSize;
  final double iconSize;
  final Color? plateColor;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final ColorScheme cs = Theme.of(context).colorScheme;
    return SizedBox(
      width: plateSize,
      height: plateSize,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          M3EShape(
            kM3EDecorShape,
            width: plateSize,
            height: plateSize,
            color: plateColor ?? cs.primaryContainer,
          ),
          Icon(
            icon,
            size: iconSize,
            color: iconColor ?? cs.onPrimaryContainer,
          ),
        ],
      ),
    );
  }
}