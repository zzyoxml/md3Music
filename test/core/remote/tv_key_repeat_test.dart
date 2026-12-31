// TvKeyRepeatLayer 行为契约测试。
//
// 接线依据（见 lib/core/remote/tv_key_repeat.dart 类注释）：本层包在 Dpad
// 之内、Navigator 之外，测试按同一拓扑搭建——MaterialApp(builder: Dpad.wrap(),
// home: 本层 + 焦点探针)。全部用 testWidgets + tester.pump(Duration) 推进
// fake time：连发是普通 Timer，需要 fake 时钟才能确定性触发。

import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/remote/tv_key_repeat.dart';

/// 焦点探针：5 个等宽行，onFocusChange 记录焦点行号。
class _Probe extends StatelessWidget {
  const _Probe({required this.onFocused});

  final ValueChanged<int> onFocused;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < 5; i++)
          DpadFocusable(
            key: ValueKey('row$i'),
            autofocus: i == 0,
            onFocusChange: (focused) {
              if (focused) onFocused(i);
            },
            child: const SizedBox(height: 48, width: 200),
          ),
      ],
    );
  }
}

class _NoMovePolicy extends ReadingOrderTraversalPolicy {
  @override
  bool inDirection(FocusNode currentNode, TraversalDirection direction) =>
      true;
}

/// 模拟 dpad「先滚外层列表、滚完再移焦」：纵向列表 300ms 动画滚动，400ms 后才移焦。
class _ScrollThenFocusPolicy extends ReadingOrderTraversalPolicy {
  _ScrollThenFocusPolicy(this.controller, this.target);

  final ScrollController controller;
  final FocusNode target;

  // 自定义「先滚列表再移焦」策略，不执行默认遍历。
  @override
  // ignore: must_call_super
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (direction != TraversalDirection.down) return false;
    final pos = controller.position;
    pos.animateTo(
      pos.pixels + 200,
      duration: const Duration(milliseconds: 300),
      curve: Curves.linear,
    );
    Timer(const Duration(milliseconds: 400), target.requestFocus);
    return true;
  }
}

void main() {
  testWidgets('方向键按下：立即移动一次并消费按键', (tester) async {
    final focused = <int>[];
    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(child: _Probe(onFocused: focused.add)),
    ));
    await tester.pump();
    expect(focused, [0], reason: '首帧 autofocus 落在 row0');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused, [0, 1], reason: 'KeyDown 立即移动一次');

    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
  });

  testWidgets('按住不放：超过 repeatDelay 后按 repeatPeriod 连发，松键即停', (
    tester,
  ) async {
    final focused = <int>[];
    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(child: _Probe(onFocused: focused.add)),
    ));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterFirst = focused.length;

    await tester.pump(
      TvKeyRepeatLayer.repeatDelay - const Duration(milliseconds: 20),
    );
    expect(focused.length, afterFirst, reason: '延迟内不连发');

    // +20ms 余量避开定时器边界（delay 到点起 periodic，首个周期步在
    // delay+period 处）。
    await tester.pump(
      const Duration(milliseconds: 20) +
          TvKeyRepeatLayer.repeatPeriod +
          const Duration(milliseconds: 20),
    );
    expect(focused.length, afterFirst + 1, reason: '过延迟后第一个连发步');

    await tester.pump(
      TvKeyRepeatLayer.repeatPeriod + const Duration(milliseconds: 20),
    );
    expect(focused.length, afterFirst + 2);

    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(TvKeyRepeatLayer.repeatPeriod * 3);
    expect(focused.length, afterFirst + 2, reason: '松键后不再连发');
  });

  testWidgets('平台重复事件被吞：不与定时器双速', (tester) async {
    final focused = <int>[];
    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(child: _Probe(onFocused: focused.add)),
    ));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    final afterFirst = focused.length;

    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focused.length, afterFirst, reason: '重复事件不额外移动焦点');

    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
  });

  testWidgets('输入框内左右键归光标编辑，本层不接手、不起连发', (tester) async {
    final controller = TextEditingController(text: 'abcd');
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(
        child: Scaffold(
          body: TextField(controller: controller, autofocus: true),
        ),
      ),
    ));
    await tester.pump();
    expect(controller.selection.baseOffset, 4);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(controller.selection.baseOffset, 3, reason: '左键移光标');

    await tester.pump(
      TvKeyRepeatLayer.repeatDelay + TvKeyRepeatLayer.repeatPeriod * 3,
    );
    expect(
      controller.selection.baseOffset,
      3,
      reason: '输入框内方向键被本层放行，不起连发',
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
  });

  testWidgets('外层 stop 区域吞掉上键且未移焦时：短延迟后兜底上移脱离卡点', (
    tester,
  ) async {
    final bottomNode = FocusNode(debugLabel: 'bottom-btn');
    addTearDown(bottomNode.dispose);
    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(
        child: Scaffold(
          body: FocusTraversalGroup(
            policy: _NoMovePolicy(),
            child: ListView(
              children: [
                DpadFocusable(
                  debugLabel: 'top-card',
                  onSelect: () {},
                  child: const SizedBox(width: 200, height: 80),
                ),
                const SizedBox(height: 80),
                Center(
                  child: DpadFocusable(
                    focusNode: bottomNode,
                    debugLabel: 'bottom-btn',
                    onSelect: () {},
                    child: const SizedBox(width: 90, height: 48),
                  ),
                ),
                const SizedBox(height: 800),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    bottomNode.requestFocus();
    await tester.pump();
    expect(FocusManager.instance.primaryFocus, bottomNode);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();

    expect(
      FocusManager.instance.primaryFocus,
      isNot(bottomNode),
      reason: '遍历层吞键不移焦也不滚动时，本层应兜底把焦点向上移出卡点',
    );
  });

  testWidgets('横向卡片带内向下：外层纵向列表正在滚动时不被误判卡死抢焦', (
    tester,
  ) async {
    final cardNode = FocusNode(debugLabel: 'band-card');
    final nextNode = FocusNode(debugLabel: 'next-card');
    final controller = ScrollController();
    addTearDown(cardNode.dispose);
    addTearDown(nextNode.dispose);
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(
        child: Scaffold(
          body: FocusTraversalGroup(
            policy: _ScrollThenFocusPolicy(controller, nextNode),
            child: ListView(
              controller: controller,
              children: [
                const SizedBox(height: 300),
                SizedBox(
                  height: 120,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      SizedBox(
                        width: 200,
                        child: DpadFocusable(
                          focusNode: cardNode,
                          onSelect: () {},
                          child: const SizedBox(height: 100),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 200),
                SizedBox(
                  height: 120,
                  child: DpadFocusable(
                    focusNode: nextNode,
                    onSelect: () {},
                    child: const SizedBox(width: 200, height: 100),
                  ),
                ),
                const SizedBox(height: 600),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    cardNode.requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    // 280ms 卡死检查点已过：此时外层纵向列表仍在滚，焦点不应被兜底拽走。
    await tester.pump(const Duration(milliseconds: 300));
    expect(cardNode.hasPrimaryFocus, isTrue,
        reason: '外层纵向列表仍在滚动时不应触发兜底把焦点拽到别处');
    // 正常滚完移焦完成后聚焦到目标节点。
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(nextNode.hasPrimaryFocus, isTrue);
  });

  testWidgets('顶栏等不在纵向列表内的节点到顶按住上键：不触发兜底反向拽到下方节点', (
    tester,
  ) async {
    final chromeNode = FocusNode(debugLabel: 'chrome-player');
    final belowNode = FocusNode(debugLabel: 'below-tab');
    addTearDown(chromeNode.dispose);
    addTearDown(belowNode.dispose);

    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(
        child: Scaffold(
          body: FocusTraversalGroup(
            policy: _NoMovePolicy(),
            child: Stack(
              children: [
                // 顶栏 MiniPlayer / 播放器容器：不在纵向列表内，上方已无候选。
                Positioned(
                  left: 160,
                  top: 8,
                  child: DpadFocusable(
                    focusNode: chromeNode,
                    onSelect: () {},
                    child: const SizedBox(width: 300, height: 44),
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 80,
                  bottom: 0,
                  child: ListView(
                    children: [
                      Center(
                        child: DpadFocusable(
                          focusNode: belowNode,
                          onSelect: () {},
                          child: const SizedBox(width: 120, height: 44),
                        ),
                      ),
                      const SizedBox(height: 900),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    chromeNode.requestFocus();
    await tester.pump();

    // 真实长按连发：首次立即 _move + repeatDelay 后按 repeatPeriod 周期触发。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    expect(chromeNode.hasPrimaryFocus, isTrue,
        reason: '顶栏非滚动节点到顶按上属于正常停边，不能被兜底反向拽到下方 tab');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 350));
  });

  testWidgets('纵向列表内指定方向无可见候选且未滚动时：只查同方向，不反向抢焦', (
    tester,
  ) async {
    final aboveNode = FocusNode(debugLabel: 'above-node');
    final bottomNode = FocusNode(debugLabel: 'bottom-node');
    addTearDown(aboveNode.dispose);
    addTearDown(bottomNode.dispose);

    await tester.pumpWidget(MaterialApp(
      builder: Dpad.wrap(),
      home: TvKeyRepeatLayer(
        child: Scaffold(
          body: FocusTraversalGroup(
            policy: _NoMovePolicy(),
            child: ListView(
              children: [
                DpadFocusable(
                  focusNode: aboveNode,
                  onSelect: () {},
                  child: const SizedBox(width: 120, height: 60),
                ),
                const SizedBox(height: 120),
                Align(
                  alignment: Alignment.centerLeft,
                  child: DpadFocusable(
                    focusNode: bottomNode,
                    onSelect: () {},
                    child: const SizedBox(width: 120, height: 60),
                  ),
                ),
                const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    bottomNode.requestFocus();
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 320));
    expect(bottomNode.hasPrimaryFocus, isTrue,
        reason: '向下已到页尾且无下方候选时，不应被兜底反向拽回上方节点');
  });
}
