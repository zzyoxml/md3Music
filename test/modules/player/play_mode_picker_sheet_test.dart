import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/modules/player/play_mode_picker_sheet.dart';
import 'package:md3music/providers/player_provider.dart';

void main() {
  Widget host({
    required PlayerPlayMode currentMode,
    required ValueChanged<PlayerPlayMode> onSelected,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showPlayModePickerSheet(
                context: context,
                currentMode: currentMode,
                onSelected: onSelected,
              ),
              child: const Text('打开模式面板'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openSheet(WidgetTester tester, Widget widget) async {
    await tester.pumpWidget(widget);
    await tester.tap(find.text('打开模式面板'));
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('展示五种播放模式，当前模式带选中标识', (tester) async {
    await openSheet(
      tester,
      host(currentMode: PlayerPlayMode.shuffle, onSelected: (_) {}),
    );

    expect(find.text('播放模式'), findsOneWidget);
    for (final label in ['不循环', '列表循环', '单曲循环', '随机播放', '心动模式']) {
      expect(find.text(label), findsOneWidget, reason: '缺少档位 $label');
    }
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    final selectedTile = find.ancestor(
      of: find.text('随机播放'),
      matching: find.byType(ListTile),
    );
    expect(selectedTile, findsOneWidget);
    expect(tester.widget<ListTile>(selectedTile).selected, isTrue);

    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('点选目标模式回调对应枚举并关闭面板', (tester) async {
    final picked = <PlayerPlayMode>[];
    await openSheet(
      tester,
      host(currentMode: PlayerPlayMode.off, onSelected: picked.add),
    );

    await tester.tap(find.text('心动模式'));
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(picked, [PlayerPlayMode.heartbeat]);
    expect(find.text('心动模式'), findsNothing, reason: '选择后弹层应关闭');

    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('每个模式行都有独立可读语义节点（不合并成整屏节点）', (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await openSheet(
        tester,
        host(currentMode: PlayerPlayMode.all, onSelected: (_) {}),
      );
      for (final label in ['不循环', '列表循环', '单曲循环', '随机播放', '心动模式']) {
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
      await tester.pump(const Duration(milliseconds: 400));
    } finally {
      handle.dispose();
    }
  });
}
