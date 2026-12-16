import 'package:flutter/material.dart';
import 'package:m3e_core/m3e_core.dart';

/// M3E 风格 FAB 菜单项：与 [M3EFabMenuItem] 同形。
class GlassFabMenuItem {
  const GlassFabMenuItem({
    required this.icon,
    required this.label,
    this.onPressed,
  });

  /// 胶囊内的图标。
  final Widget icon;

  /// 胶囊内文案。
  final String label;

  /// 点击回调（触发后菜单自动收起）。
  final VoidCallback? onPressed;
}

/// M3E 风格 FAB 菜单的适配层：本地音乐页竖屏加号在**玻璃关闭**时使用。
///
/// 玻璃开启时不用菜单：加号沿用 [GlassFab] 玻璃圆钮、点击打开原玻璃底部弹层
/// （用户口径 —— 玻璃面与弹层同一套语汇）。本组件只负责玻璃关路径：把项模型
/// 映射到 m3e_core 的 [M3EFabMenu]，并统一包 tooltip（m3e 触发器不带 tooltip，
/// 无障碍与测试定位都依赖它）。
///
/// 仅支持右侧布局（唯一调用点是 LTR 的本地音乐页）。
class GlassFabMenu extends StatelessWidget {
  const GlassFabMenu({
    super.key,
    required this.items,
    this.icon = const Icon(Icons.add),
    this.closeIcon = const Icon(Icons.close),
    this.tooltip,
    this.onOpenChanged,
  });

  final List<GlassFabMenuItem> items;

  /// 收起态触发器图标。
  final Widget icon;

  /// 展开态触发器图标。
  final Widget closeIcon;

  /// 触发器无障碍提示。
  final String? tooltip;

  /// 开 / 合状态翻转回调。
  final ValueChanged<bool>? onOpenChanged;

  @override
  Widget build(BuildContext context) {
    final menu = M3EFabMenu(
      items: [
        for (final item in items)
          M3EFabMenuItem(
            icon: item.icon,
            label: item.label,
            onPressed: item.onPressed,
          ),
      ],
      icon: icon,
      closeIcon: closeIcon,
      onOpenChanged: onOpenChanged,
    );
    if (tooltip == null) return menu;
    return Tooltip(message: tooltip!, child: menu);
  }
}
