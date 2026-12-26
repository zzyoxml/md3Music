import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/full_player_route.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/lyric_selection_back_hold.dart';
import 'package:provider/provider.dart';

/// 播放頁的返回手勢：頁面跟著手指往下拉開，取消彈回、鬆手收回迷你播放器。
void main() {
  Future<DraggablePlayerRoute<void>> open(WidgetTester tester) async {
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ChangeNotifierProvider<ThemeProvider>(
        create: (_) => ThemeProvider(),
        child: MaterialApp(
          navigatorKey: nav,
          home: const Scaffold(body: Text('首頁')),
        ),
      ),
    );
    final route = DraggablePlayerRoute<void>(
      builder: (_) => const PopScope(
        canPop: false,
        child: ColoredBox(color: Colors.black, child: SizedBox.expand()),
      ),
    );
    nav.currentState!.push(route);
    await tester.pumpAndSettle();
    expect(playerExpansion.value, 1.0);
    return route;
  }

  testWidgets('進度越大頁面拉得越開，取消後回到全螢幕', (tester) async {
    final route = await open(tester);
    expect(route.canPredictStateBack, isTrue);

    route.handleStartStateBackGesture(progress: 0);
    var last = 1.0;
    for (final p in [0.2, 0.5, 0.8, 1.0]) {
      route.handleUpdateStateBackGestureProgress(progress: p);
      await tester.pump();
      await tester.pump();
      expect(playerExpansion.value, lessThan(last));
      expect(playerExpansion.value, closeTo(playerExpansionForBackGesture(p), 1e-6));
      last = playerExpansion.value;
    }
    expect(last, closeTo(1 - kPlayerBackGesturePull, 1e-6));

    route.handleCancelStateBackGesture();
    await tester.pumpAndSettle();
    expect(playerExpansion.value, 1.0);
    expect(route.isActive, isTrue);
  });

  testWidgets('鬆手從目前位置接著收起，中途不跳回全螢幕', (tester) async {
    final route = await open(tester);
    route.handleStartStateBackGesture();
    route.handleUpdateStateBackGestureProgress(progress: 1);
    await tester.pump();
    await tester.pump();
    var last = playerExpansion.value;
    route.handleCommitStateBackGesture();
    for (var i = 0; i < 60 && route.isActive; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(playerExpansion.value, lessThanOrEqualTo(last + 1e-6));
      last = playerExpansion.value;
    }
    await tester.pumpAndSettle();
    expect(route.isActive, isFalse);
    expect(playerExpansion.value, 0.0);
  });

  testWidgets('頁內狀態佔用返回時不預覽收起', (tester) async {
    final route = await open(tester);
    route.backBlockedByPage = () => true;
    expect(route.canPredictStateBack, isFalse);
    route.backBlockedByPage = null;
    final holder = Object();
    LyricSelectionBackHold.set(holder, true);
    expect(route.canPredictStateBack, isFalse);
    LyricSelectionBackHold.set(holder, false);
    expect(route.canPredictStateBack, isTrue);
  });
}
