import 'package:dpad/dpad.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/remote/tv_route_focus_guard.dart';

/// 验证非当前栈顶路由的子树焦点从遍历与显式聚焦中排除。
void main() {
  testWidgets('推入不透明二级页：底层页面按钮退出遍历且不能被抢焦，返回后恢复', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    final page1Node = FocusNode(debugLabel: 'page1-card');
    final page2Node = FocusNode(debugLabel: 'page2-card');
    addTearDown(page1Node.dispose);
    addTearDown(page2Node.dispose);

    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      navigatorObservers: [TvRouteFocusGuardObserver()],
      builder: Dpad.wrap(),
      home: Scaffold(
        body: DpadFocusable(
          focusNode: page1Node,
          onSelect: () {},
          child: const SizedBox(width: 120, height: 48),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    page1Node.requestFocus();
    await tester.pump();
    expect(page1Node.hasPrimaryFocus, isTrue);
    expect(
      FocusManager.instance.rootScope.traversalDescendants.contains(page1Node),
      isTrue,
      reason: '前提：栈顶时本页节点应可遍历',
    );

    navKey.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        body: DpadFocusable(
          focusNode: page2Node,
          onSelect: () {},
          child: const SizedBox(width: 120, height: 48),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.pump();

    final descendants = FocusManager.instance.rootScope.traversalDescendants;
    expect(page1Node.canRequestFocus, isFalse,
        reason: '非当前路由的子节点 canRequestFocus 必须为 false');
    expect(descendants.contains(page1Node), isFalse,
        reason: '底层 Offstage 路由的节点不得再出现在 traversalDescendants 供 dpad 选中');
    expect(descendants.contains(page2Node), isTrue);

    page1Node.requestFocus();
    await tester.pump();
    expect(page1Node.hasPrimaryFocus, isFalse,
        reason: '显式 requestFocus 也不能把焦点拽到被压栈的旧页按钮');

    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(page1Node.canRequestFocus, isTrue, reason: 'pop 回栈顶后本页焦点能力应恢复');
    expect(
      FocusManager.instance.rootScope.traversalDescendants.contains(page1Node),
      isTrue,
    );
  });

  testWidgets('打开非不透明弹窗路由：底层页面同样退出遍历，关闭后恢复', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    final page1Node = FocusNode(debugLabel: 'under-dialog');
    addTearDown(page1Node.dispose);

    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      navigatorObservers: [TvRouteFocusGuardObserver()],
      home: Scaffold(
        body: DpadFocusable(
          focusNode: page1Node,
          onSelect: () {},
          child: const SizedBox(width: 120, height: 48),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(page1Node.canRequestFocus, isTrue);

    showDialog<void>(
      context: navKey.currentContext!,
      barrierColor: Colors.black26,
      builder: (_) => AlertDialog(
        content: const Text('dialog'),
        actions: [
          TextButton(onPressed: () {}, child: const Text('OK')),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump();

    expect(page1Node.canRequestFocus, isFalse);
    expect(
      FocusManager.instance.rootScope.traversalDescendants.contains(page1Node),
      isFalse,
    );

    navKey.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.pump();
    expect(page1Node.canRequestFocus, isTrue);
  });
}
