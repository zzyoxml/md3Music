// 语义边界（container）回归钉。
//
// 这一组的来源是一次真机（Android 模拟器 + TalkBack）实测踩坑：
// 初版只给滑条加了 `Semantics(slider: true, label:, value:, onIncrease/Decrease)`
// 却没加 `container: true`，结果在设置页量出的无障碍树是 ——
//
//   ImageView content-desc="20&#10;20%&#10;4.0&#10;猜你想找"  bounds=[0,275][1080,1929]
//   SeekBar 数量: 0
//
// 即：滑条、标题、当前值、旁边所有文字被合并成**一个覆盖整页的节点**，
// Android 侧连一个 SeekBar 都收不到，读屏既不能逐项浏览也无法上下滑调节。
//
// 所以这里钉住的不是「有没有写 Semantics」，而是**它有没有真的成为一个独立
// 的语义节点** —— 这才是读屏能用与不能用的分界。
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/a11y/semantic_slider.dart';

void main() {
  Widget harness(Widget child) =>
      MaterialApp(home: Scaffold(body: Center(child: child)));

  /// 收集语义树里所有节点（含非边界节点），便于断言「独立成立」与否。
  List<SemanticsNode> allNodes(WidgetTester tester) {
    final List<SemanticsNode> out = <SemanticsNode>[];
    void walk(SemanticsNode n) {
      out.add(n);
      n.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
    return out;
  }

  group('SemanticSlider 必须是独立语义节点', () {
    testWidgets('与同行的 Text 兄弟并列时，自身仍是一个独立 slider 节点', (tester) async {
      // 复刻设置页真实结构：标题 + 当前值 + 滑条同处一个 Column。
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('界面背景模糊'),
              const Text('20%'),
              SemanticSlider(
                label: '界面背景模糊',
                valueText: '20%',
                value: 0.2,
                min: 0,
                max: 1,
                onChanged: (_) {},
                onChangeEnd: (_) {},
                child: const SizedBox(width: 300, height: 40),
              ),
            ],
          ),
        ),
      );

      final nodes = allNodes(tester);
      final sliders = nodes.where((n) => n.getSemanticsData().hasFlag(
            SemanticsFlag.isSlider,
          ));

      expect(sliders, isNotEmpty, reason: '必须存在独立的 slider 语义节点');
      final data = sliders.first.getSemanticsData();
      expect(data.label, '界面背景模糊', reason: '名字不能被兄弟 Text 冲掉');
      expect(data.value, '20%');
      expect(data.hasAction(SemanticsAction.increase), isTrue);
      expect(data.hasAction(SemanticsAction.decrease), isTrue);

      handle.dispose();
    });

    testWidgets('兄弟 Text 的文字不会被吞进 slider 节点', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('猜你想找'),
              SemanticSlider(
                label: '音量',
                valueText: '50%',
                value: 0.5,
                min: 0,
                max: 1,
                onChanged: (_) {},
                onChangeEnd: (_) {},
                child: const SizedBox(width: 300, height: 40),
              ),
            ],
          ),
        ),
      );

      final sliderData = allNodes(tester)
          .map((n) => n.getSemanticsData())
          .firstWhere((d) => d.hasFlag(SemanticsFlag.isSlider));

      // 关键回归：未加 container 时这里会变成 '音量 猜你想找' 这类杂糅串。
      expect(
        sliderData.label.contains('猜你想找'),
        isFalse,
        reason: '兄弟节点的文字不该被并进滑条（container: true 的作用）',
      );
      handle.dispose();
    });

    testWidgets('连续多个滑条各自独立，不并成一个巨型节点', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final pair in const [
                ('饱和度', 0.2),
                ('亮度', 0.4),
                ('磨砂模糊', 0.6),
              ])
                SemanticSlider(
                  label: pair.$1,
                  valueText: '${(pair.$2 * 100).round()}%',
                  value: pair.$2,
                  min: 0,
                  max: 1,
                  onChanged: (_) {},
                  onChangeEnd: (_) {},
                  child: const SizedBox(width: 300, height: 40),
                ),
            ],
          ),
        ),
      );

      final sliders = allNodes(tester)
          .map((n) => n.getSemanticsData())
          .where((d) => d.hasFlag(SemanticsFlag.isSlider))
          .toList();

      expect(sliders.length, 3, reason: '三个滑条必须是三个独立节点，而非一个合并节点');
      expect(
        sliders.map((d) => d.label).toList(),
        ['饱和度', '亮度', '磨砂模糊'],
      );
      handle.dispose();
    });
  });
}
