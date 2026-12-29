// 「定时关闭」面板装配测试。
//
// 覆盖：面板结构（标题 + 设定关闭时长入口 + 两个开关 + 关闭定时）、
// 旧表盘与手动输入已移除、点击「关闭定时」取消定时、
// 「结束后减少待机耗电」开关切换并同步 Provider。
//
// dispose 必须放在 test body 里（try/finally），不能用 addTearDown：
// package:test 的 tearDown 在 flutter_test 的 _verifyInvariants **之后** 才跑，
// 而 setSleepTimer 会起一个 1s 的 periodic ticker，届时会被判为「Timer still
// pending」，即使 provider 已 dispose。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/modules/player/sleep_timer_sheet.dart';
import 'package:md3music/providers/player_provider.dart';

void main() {
  /// 打开面板并返回一个 real PlayerProvider（构造方式同
  /// `test/providers/player_provider_sleep_timer_test.dart`）。
  Future<PlayerProvider> openSheet(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final player = PlayerProvider();
    final hostContext = <BuildContext>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              hostContext.add(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    showSleepTimerSheet(context: hostContext.first, player: player);
    await tester.pumpAndSettle();
    return player;
  }

  /// setSleepTimer 会把写 notifier 的动作挂到 post-frame，回调若在 dispose
  /// 之后执行会命中 ChangeNotifier 的 "used after being disposed" 断言，
  /// 所以 dispose 前必须先 pump（同上面对齐）。
  Future<void> disposePlayer(WidgetTester tester, PlayerProvider player) async {
    await tester.pump();
    player.dispose();
    await tester.pump();
  }

  testWidgets('面板结构：标题 + 指定关闭时间入口 + 两个开关 + 关闭定时', (tester) async {
    final player = await openSheet(tester);
    try {
      expect(find.text('定时关闭'), findsWidgets);
      expect(find.text('设定关闭时长'), findsOneWidget);
      // 旧自实现（表盘 / 手动输入）已移除
      expect(find.byType(TextField), findsNothing);
      expect(find.text('手动输入'), findsNothing);
      expect(find.text('已套'), findsNothing);
      expect(find.widgetWithText(SwitchListTile, '定时结束后播完当前歌曲'),
          findsOneWidget);
      expect(find.widgetWithText(SwitchListTile, '结束后减少待机耗电'),
          findsOneWidget);
      expect(find.text('关闭定时'), findsOneWidget);
    } finally {
      await disposePlayer(tester, player);
    }
  });

  testWidgets('设定关闭时长：钟面选择器默认 30 分钟并确认启动定时', (tester) async {
    final player = await openSheet(tester);
    try {
      await tester.tap(find.text('设定关闭时长'));
      await tester.pumpAndSettle();

      // material_ui 原生 TimePickerDialog（24 小时制钟面）在场
      expect(find.byType(TimePickerDialog), findsOneWidget);
      // 直接确认默认值 0:30 → 30 分钟
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(player.sleepTimerMode, SleepTimerMode.countdown);
      expect(player.sleepTimerRemaining, isNotNull);
      // 默认 0:30 → 30 分钟；剩余随时间流逝略小
      expect(player.sleepTimerRemaining!.inMinutes, greaterThan(25));
      expect(find.byType(TimePickerDialog), findsNothing, reason: '确认后弹层应关闭');
    } finally {
      await disposePlayer(tester, player);
    }
  });

  testWidgets('「关闭定时」仍在，点击后取消定时', (tester) async {
    final player = await openSheet(tester);
    try {
      player.setSleepTimer(const Duration(minutes: 30));
      await tester.pumpAndSettle();

      expect(find.text('关闭定时'), findsOneWidget);
      await tester.ensureVisible(find.text('关闭定时'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('关闭定时'));
      await tester.pumpAndSettle();

      expect(player.sleepTimerMode, SleepTimerMode.off);
    } finally {
      await disposePlayer(tester, player);
    }
  });

  testWidgets('「结束后减少待机耗电」开关在场，切换即同步 Provider', (tester) async {
    final player = await openSheet(tester);
    try {
      final tile = find.widgetWithText(SwitchListTile, '结束后减少待机耗电');
      expect(tile, findsOneWidget);
      expect(player.killBackgroundOnTimerEnd, isFalse);

      // 开关同样可能被推出 600px 测试视口，先滚到可见再点
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();

      expect(player.killBackgroundOnTimerEnd, isTrue);
    } finally {
      await disposePlayer(tester, player);
    }
  });
}
