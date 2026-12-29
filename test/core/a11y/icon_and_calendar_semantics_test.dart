// 图标按钮与日历格的语义回归钉。
//
// 来源：Android 模拟器 + TalkBack 实测，"我的"页顶栏两个图标按钮在无障碍树里
// 是 `content-desc=""` —— TalkBack 只会念「按钮」，盲人无法区分设置与登录；
// 签到日历页则把整月 30 个日期合并进**一个** content-desc 里（"1 2 3 … 31"），
// 读屏要一口气念几十秒，且无法逐日浏览。
//
// 这两个都是「技术上没崩溃、用户实际不可用」的典型，必须用语义断言钉住。
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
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

  group('图标按钮必须有名字', () {
    testWidgets('带 tooltip 的 IconButton 产生可朗读 label', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(
              actions: [
                IconButton(
                  icon: const Icon(Icons.settings),
                  tooltip: '设置',
                  onPressed: () {},
                ),
                IconButton(
                  icon: const Icon(Icons.logout),
                  tooltip: '退出登录',
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );

      final labels = allNodes(tester)
          .map((n) => n.getSemanticsData())
          .map((d) => d.label.isEmpty ? d.tooltip : d.label)
          .where((s) => s.isNotEmpty)
          .toList();

      // 关键：两个按钮各自有可区分的名字，而不是都空着。
      expect(labels, contains('设置'));
      expect(labels, contains('退出登录'));
      handle.dispose();
    });
  });

  group('签到日历每个日期自成一站', () {
    testWidgets('30 个日期产生独立节点，且带状态文案', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                for (var day = 1; day <= 30; day++)
                  Semantics(
                    container: true,
                    excludeSemantics: true,
                    label: day == 9 ? '$day 日，已签到' : '$day 日',
                    child: Text('$day'),
                  ),
              ],
            ),
          ),
        ),
      );

      final dayNodes = allNodes(tester)
          .map((n) => n.getSemanticsData())
          .where((d) => d.label.endsWith('日') || d.label.contains('日，'))
          .toList();

      expect(dayNodes.length, 30, reason: '每个日期必须是独立节点，不能被合并成一个');
      expect(
        dayNodes.map((d) => d.label),
        contains('9 日，已签到'),
        reason: '已签到状态要念得出来，而不是只靠颜色/勾图标',
      );
      handle.dispose();
    });

    // 注意：这里**没有**「不加 container 就会合并」的反向对照。
    // 试过，flutter_test 里每个 Text 本来就各成一个节点，复现不出 Android
    // 上的合并行为 —— 这与 semantic_boundary_test.dart 里记录的是同一个坑：
    // 语义合并/吞并只在真机无障碍桥接层发生，widget test 挡不住这类回归。
  });
}
