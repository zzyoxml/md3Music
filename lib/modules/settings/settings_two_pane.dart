// 设置页 Pad 双列容器（列表-详情）。
//
// 左列固定宽 AppLayout.twoPaneMasterWidth，承载分类/搜索列表；右列弹性伸展，
// 右侧内容按局部宽度自适应，窄面板保留原可读宽度。
// 中间 1dp outlineVariant 分隔线，与 ResponsiveScaffold 侧栏分隔一致。
//
// 纯布局容器：master/detail 由 SettingsPage 提供（复用其全部状态与构建方法），
// 空态占位复用 core/layout/adaptive_navigator.dart 的 DetailEmptyState。
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_dimens.dart';
import '../../core/layout/page_layout.dart';

class SettingsTwoPaneBody extends StatelessWidget {
  const SettingsTwoPaneBody({
    super.key,
    required this.master,
    required this.detail,
    this.detailFillsPane = false,
  });

  /// 左列内容（分类列表 / 搜索结果）。
  final Widget master;

  /// 右列内容（当前选中分类/子页，或空态占位）。
  final Widget detail;

  /// 右列内容是否自行铺满整个面板（预测性返回：整块面板连同底色一起位移，
  /// 限宽由调用方用 [constrainDetail] 套在各层内容上）。
  final bool detailFillsPane;

  /// 右列内容的统一限宽与居中。
  static Widget constrainDetail(Widget child) => Center(
    child: ContentWidth(
      maxWidth: AppLayout.twoPaneDetailMaxWidth,
      // 双列右列必须封顶：大屏自适应分支会把 maxWidth 当作「窄屏基准」
      // 并按 92% 扩展，不传 absoluteMax 时 Pad 上右列会宽到 1000+，
      // 超出 twoPaneDetailMaxWidth 的设计上限（测试实测 1011 vs 720）。
      absoluteMax: AppLayout.twoPaneDetailMaxWidth,
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final dividerColor = Theme.of(context).colorScheme.outlineVariant;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: AppLayout.twoPaneMasterWidth,
          child: master,
        ),
        // 只让这里避开状态栏，页面内容仍延伸到其背后。
        SafeArea(
          left: false,
          right: false,
          bottom: false,
          child: VerticalDivider(thickness: 1, width: 1, color: dividerColor),
        ),
        Expanded(
          child: detailFillsPane ? detail : constrainDetail(detail),
        ),
      ],
    );
  }
}
