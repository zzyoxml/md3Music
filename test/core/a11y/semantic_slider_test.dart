// 读屏（TalkBack）语义回归钉。
//
// 背景：讨论区 #278 报告「底部播放栏摸不到」「设置里滑动条没法调」。
// 这套测试钉住三件事，防止后续重构悄悄退化：
//   1. `SemanticSlider` 必须同时具备 slider 角色与增减动作——只标角色不给动作
//      会让读屏念「可调」却调不动，比不加更糟；
//   2. 增减回调走调用方给的同一个 onChanged/onChangeEnd，不出现第二套写入口；
//   3. 禁用态不挂动作，避免读屏给出「可操作」的错误暗示。
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/a11y/semantic_slider.dart';

void main() {
  Widget harness(Widget child) =>
      MaterialApp(home: Scaffold(body: Center(child: child)));

  group('SemanticSlider 滑块语义', () {
    testWidgets('角色、名字、值、增减动作齐全', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '界面背景模糊',
            valueText: '50%',
            value: 0.5,
            min: 0,
            max: 1,
            onChanged: (_) {},
            onChangeEnd: (_) {},
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      expect(
        node,
        isSemantics(
          isSlider: true,
          label: '界面背景模糊',
          value: '50%',
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('增减动作各走一次 onChanged + onChangeEnd', (tester) async {
      final handle = tester.ensureSemantics();
      final changed = <double>[];
      final ended = <double>[];
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '音量',
            valueText: '50%',
            value: 0.5,
            min: 0,
            max: 1,
            onChanged: changed.add,
            onChangeEnd: ended.add,
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.increase,
      );
      await tester.pump();
      // 步长 = 量程/20 = 0.05
      expect(changed.single, closeTo(0.55, 1e-9));
      expect(ended.single, closeTo(0.55, 1e-9), reason: '增减也要落盘，否则松手前设置没写下去');

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.decrease,
      );
      await tester.pump();
      expect(changed.last, closeTo(0.45, 1e-9));
      handle.dispose();
    });

    testWidgets('量程 ≤10 时按百分比播报增减目标值', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '透明度',
            valueText: '50%',
            value: 0.5,
            min: 0,
            max: 1,
            onChanged: (_) {},
            onChangeEnd: (_) {},
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      expect(
        node,
        isSemantics(increasedValue: '55%', decreasedValue: '45%'),
      );
      handle.dispose();
    });

    testWidgets('有 divisions 时步长不小于一档，且按整数播报', (tester) async {
      final handle = tester.ensureSemantics();
      final changed = <double>[];
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '音质档位',
            valueText: '2',
            value: 2,
            min: 1,
            max: 5,
            divisions: 4, // 档距 = 1，大于 量程/20 = 0.2
            onChanged: changed.add,
            onChangeEnd: (_) {},
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      expect(node, isSemantics(increasedValue: '3', decreasedValue: '1'));

      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.increase,
      );
      await tester.pump();
      expect(changed.single, closeTo(3, 1e-9), reason: '至少走满一档，不能出现「手势动了值没动」');
      handle.dispose();
    });

    testWidgets('禁用态不挂增减动作', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '不可调项',
            valueText: '50%',
            value: 0.5,
            min: 0,
            max: 1,
            enabled: false,
            onChanged: (_) {},
            onChangeEnd: (_) {},
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      expect(
        node,
        isSemantics(
          isSlider: true,
          hasIncreaseAction: false,
          hasDecreaseAction: false,
        ),
      );
      handle.dispose();
    });

    testWidgets('到达边界不再越界调用', (tester) async {
      final handle = tester.ensureSemantics();
      final changed = <double>[];
      await tester.pumpWidget(
        harness(
          SemanticSlider(
            label: '最大值',
            valueText: '100%',
            value: 1.0,
            min: 0,
            max: 1,
            onChanged: changed.add,
            onChangeEnd: (_) {},
            child: const SizedBox(width: 200, height: 40),
          ),
        ),
      );

      final node = tester.getSemantics(find.byType(SemanticSlider));
      tester.binding.pipelineOwner.semanticsOwner!.performAction(
        node.id,
        SemanticsAction.increase,
      );
      await tester.pump();
      expect(changed, isEmpty, reason: '已在最大值，再增不该产生写入');
      handle.dispose();
    });
  });
}
