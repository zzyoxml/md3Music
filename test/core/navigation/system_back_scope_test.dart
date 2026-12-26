import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/navigation/system_back_scope.dart';

void main() {
  /// 最後一次回報給 Android 的「返回由 Flutter 處理」；false = 系統繪製。
  bool? frameworkHandlesBack;
  late int backCalls;
  late List<GlobalKey<NavigatorState>> tabs;
  late ValueNotifier<int> index;
  late ValueNotifier<bool> overlay;

  Future<void> pumpApp(WidgetTester tester) async {
    frameworkHandlesBack = null;
    backCalls = 0;
    tabs = List.generate(2, (_) => GlobalKey<NavigatorState>());
    index = ValueNotifier(0);
    overlay = ValueNotifier(false);
    addTearDown(index.dispose);
    addTearDown(overlay.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
          frameworkHandlesBack = call.arguments as bool;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      MaterialApp(
        home: ValueListenableBuilder<int>(
          valueListenable: index,
          builder: (_, current, _) => SystemBackScope(
            canSystemHandleBack: () =>
                index.value == 0 &&
                !overlay.value &&
                tabs[0].currentState?.canPop() == false,
            refreshListenable: overlay,
            onBack: () => backCalls++,
            child: IndexedStack(
              index: current,
              children: [
                for (final key in tabs)
                  Navigator(
                    key: key,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => const Text('root'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  void push(int tab) => tabs[tab].currentState!.push(
    MaterialPageRoute<void>(builder: (_) => const Text('second')),
  );

  testWidgets('首頁無內容可退：交給系統', (tester) async {
    await pumpApp(tester);
    expect(frameworkHandlesBack, isFalse);
  });

  testWidgets('首頁進二級頁由 App 處理，退回後再交給系統', (tester) async {
    await pumpApp(tester);
    push(0);
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isTrue);
    await tester.binding.handlePopRoute();
    expect(backCalls, 1);
    tabs[0].currentState!.pop();
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isFalse);
  });

  testWidgets('切到其他 tab 由 App 處理，切回首頁交給系統', (tester) async {
    await pumpApp(tester);
    index.value = 1;
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isTrue);
    index.value = 0;
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isFalse);
  });

  testWidgets('切走再切回仍停在二級頁的首頁：不可退出 App', (tester) async {
    await pumpApp(tester);
    push(0);
    await tester.pumpAndSettle();
    index.value = 1;
    await tester.pumpAndSettle();
    index.value = 0;
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isTrue);
  });

  testWidgets('隱藏 tab 的路由變化不影響首頁判定', (tester) async {
    await pumpApp(tester);
    push(1);
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isFalse);
  });

  testWidgets('覆蓋層開啟時由 App 處理', (tester) async {
    await pumpApp(tester);
    overlay.value = true;
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isTrue);
    overlay.value = false;
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isFalse);
  });

  testWidgets('根 Navigator 蓋著頁面時，內層變化不會誤交給系統', (tester) async {
    await pumpApp(tester);
    final root = tester.state<NavigatorState>(find.byType(Navigator).first);
    root.push(MaterialPageRoute<void>(builder: (_) => const Text('top')));
    await tester.pumpAndSettle();
    push(0);
    await tester.pumpAndSettle();
    tabs[0].currentState!.pop();
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isTrue);
    root.pop();
    await tester.pumpAndSettle();
    expect(frameworkHandlesBack, isFalse);
  });
}
