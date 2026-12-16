import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/layout/responsive_shell.dart';
import 'package:md3music/providers/tab_config_provider.dart';

/// 二级态上报必须跟着「tab 此刻的栈」走，而不是跟着历史对象走。
///
/// Discussion #264（2026-12-02 报告）：开启「二级页面隐藏菜单底栏」后，把某个
/// 一级 tab 的显示开关关掉再打开，再点进该 tab，底栏被当成二级页收起了，重启
/// 应用才恢复。根因是 tab 从 [ResponsiveShell] 的可见列表里消失时，它内层
/// Navigator 连同栈底路由一起被卸载，栈底路由的 `isFirst` 由 true 变 false
/// （`Route.isFirst` 依赖 `_navigator != null`），而按 tabId 缓存的深度观察者
/// 与其 `_present` 集合活过整轮；tab 重新加入后复用同一个观察者，历史路由被
/// 当成「push 出来的页面」，于是上报二级、底栏收起。
void main() {
  const tabA = TabItem(id: 'a', label: 'A', pinnedTitle: true);
  const tabB = TabItem(id: 'b', label: 'B', pinnedTitle: true);

  Future<void> setTabs(
    WidgetTester tester, {
    required List<TabItem> tabs,
    required int selectedIndex,
    required List<bool> reports,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ResponsiveShell(
          visibleTabs: tabs,
          selectedIndex: selectedIndex,
          onSecondaryRouteChanged: reports.add,
          pageBuilder: _entryPage,
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 切 tab 会触发 `_ensureFocusNotStuck` 的 400ms 焦点交接复查
    // （responsive_shell.dart 里的 `Future.delayed`）。定时器不排帧，
    // pumpAndSettle 不会碰它，留着会让测试收尾报「Timer is still pending」。
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
  }

  void usePhoneViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('tab 关闭再开启后按一级页面处理，不误报二级', (tester) async {
    usePhoneViewport(tester);
    final reports = <bool>[];

    // 首次布局：只有一个 tab，处于栈底。
    await setTabs(tester, tabs: const [tabA], selectedIndex: 0, reports: reports);
    expect(reports, isEmpty, reason: '一级页面不上报二级');

    // 打开 tab B 并访问一次：B 的内层 Navigator 真正建栈。
    await setTabs(
      tester,
      tabs: const [tabA, tabB],
      selectedIndex: 1,
      reports: reports,
    );
    expect(find.text('pageb'), findsOneWidget);
    expect(reports, isEmpty, reason: 'B 的栈底页面同样是一级页面');

    // 关闭 B 的显示开关：B 从可见列表里消失，其 Navigator 被卸载。
    await setTabs(tester, tabs: const [tabA], selectedIndex: 0, reports: reports);
    expect(find.text('pageb'), findsNothing);

    // 重新打开 B 并点进去：此时 B 仍是栈底，必须按一级页面处理。
    await setTabs(
      tester,
      tabs: const [tabA, tabB],
      selectedIndex: 1,
      reports: reports,
    );
    expect(find.text('pageb'), findsOneWidget);
    expect(
      reports,
      isEmpty,
      reason: 'tab 重新加入后仍停在栈底，不该被历史路由顶成二级',
    );
  });

  testWidgets('tab 关闭前停在二级页，重新打开后该项恢复一级判定', (tester) async {
    usePhoneViewport(tester);
    final reports = <bool>[];

    await setTabs(tester, tabs: const [tabA], selectedIndex: 0, reports: reports);

    // 先把 B 访问一次，并在 B 里 push 出二级页。
    await setTabs(
      tester,
      tabs: const [tabA, tabB],
      selectedIndex: 1,
      reports: reports,
    );
    await tester.tap(find.text('pushb'));
    await tester.pumpAndSettle();
    expect(reports.last, isTrue, reason: 'B 的二级页在栈顶，底栏收起');

    // 关闭 B：Navigator 连同二级页一起卸载，前台回到 A 的栈底。
    await setTabs(tester, tabs: const [tabA], selectedIndex: 0, reports: reports);
    expect(reports.last, isFalse, reason: 'B 消失后前台回到 A 的栈底');

    // 重新打开 B：新的 Navigator 只有栈底页，必须按一级页面处理。
    await setTabs(
      tester,
      tabs: const [tabA, tabB],
      selectedIndex: 1,
      reports: reports,
    );
    expect(
      reports.last,
      isFalse,
      reason: 'tab 重建后是全新的栈，旧二级页的残留不能延续判定',
    );
  });
}

Widget _entryPage(String id, int activationCount) => Scaffold(
  body: Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('page$id'),
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => const _Two())),
            child: Text('push$id'),
          ),
        ),
      ],
    ),
  ),
);

class _Two extends StatelessWidget {
  const _Two();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('back'),
        ),
      ),
    );
  }
}
