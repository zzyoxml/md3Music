// 手写顶栏（曲谱 / 一起听 / MV / 房间）接入「顶部玻璃 UI 随滚动显隐」的回归钉。
//
// 这四页的五件套是自己写的，用不上 `glassAppBar()` 工厂，显隐靠外套一层
// [GlassChromeAppBar]。它只有三条契约，全部在这里钉住：
// 1. 玻璃态 + auto：遮罩与顶栏按钮的玻璃底随滚动显隐，顶栏高度不变；
// 2. 玻璃关：原样返回内层顶栏 —— 没有 Host、没有淡入层，逐像素等于改造前；
// 3. `always`：不挂驱动器，遮罩常显；
// 4. `preferredSize` 必须**转发**内层顶栏，不能自己相加 `kToolbarHeight` /
//    `bottom` 高度（算错就是首屏内容整体位移）。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/glass/glass_chrome.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';

/// 一条「手写五件套」的顶栏：透明栏体 + 关 elevation/tint + 遮罩。
///
/// 与页面里的真实写法同构，只是把条件简化成 [glass]。
PreferredSizeWidget _handwrittenBar({
  required bool glass,
  PreferredSizeWidget? bottom,
}) {
  return AppBar(
    title: const Text('曲谱'),
    backgroundColor: glass ? Colors.transparent : null,
    elevation: glass ? 0 : null,
    scrolledUnderElevation: glass ? 0 : null,
    surfaceTintColor: glass ? Colors.transparent : null,
    flexibleSpace: glass
        ? const GlassChromeFade(child: GlassTopMask())
        : null,
    bottom: bottom,
  );
}

/// 遮罩那一层的当前透明度；没有淡入层（`always` / 玻璃关）时视为 1。
double _maskPresence(WidgetTester tester) {
  expect(find.byType(GlassTopMask), findsOneWidget);
  final fade = find.descendant(
    of: find.byType(GlassChromeFade),
    matching: find.byType(FadeTransition),
  );
  if (fade.evaluate().isEmpty) return 1;
  expect(fade, findsOneWidget);
  return tester.widget<FadeTransition>(fade).opacity.value;
}

/// 页面宿主：真实 `Scaffold`（提供 `ScrollNotificationObserver`）+ 长列表。
Widget _page({
  required GlassChromeAppBar Function() appBarOf,
  required ScrollController controller,
}) {
  return MaterialApp(
    home: Scaffold(
      extendBodyBehindAppBar: true,
      appBar: appBarOf(),
      body: ListView.builder(
        controller: controller,
        itemCount: 40,
        itemBuilder: (_, index) =>
            SizedBox(height: 100, child: Text('row-$index')),
      ),
    ),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int frames = 20}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  group('GlassChromeAppBar', () {
    testWidgets('玻璃态 auto：顶部隐去遮罩，滚动后淡入且高度不变', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          controller: controller,
          appBarOf: () => GlassChromeAppBar(
            appBar: _handwrittenBar(glass: true),
          ),
        ),
      );
      await _pumpFrames(tester);

      final double height = tester.getSize(find.byType(AppBar)).height;
      expect(_maskPresence(tester), 0, reason: '停在最顶部：栏后没有内容，遮罩该隐去');

      controller.jumpTo(200);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 1, reason: '离开顶部 8dp 后应淡入');
      expect(tester.getSize(find.byType(AppBar)).height, height,
          reason: '显隐只作用于绘制，顶栏高度必须不变');

      controller.jumpTo(0);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 0, reason: '滚回顶部要淡出');
    });

    testWidgets('玻璃关：原样返回内层顶栏，无 Host 无淡入层', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          controller: controller,
          appBarOf: () => GlassChromeAppBar(
            enabled: false,
            appBar: _handwrittenBar(glass: false),
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byType(GlassChromeHost), findsNothing,
          reason: '玻璃关不挂驱动器');
      expect(find.byType(GlassChromeScope), findsNothing);
      expect(find.byType(GlassChromeFade), findsNothing);
      expect(find.byType(GlassTopMask), findsNothing,
          reason: '遮罩由调用方按玻璃开关决定，外壳不该自己补');
    });

    testWidgets('always：不挂 Host，遮罩常显', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _page(
          controller: controller,
          appBarOf: () => GlassChromeAppBar(
            chrome: GlassAppBarChrome.always,
            appBar: _handwrittenBar(glass: true),
          ),
        ),
      );
      await _pumpFrames(tester);

      expect(find.byType(GlassChromeHost), findsNothing,
          reason: '恒显示不需要驱动器');
      expect(_maskPresence(tester), 1, reason: '顶部也常显');

      controller.jumpTo(200);
      await _pumpFrames(tester);
      expect(_maskPresence(tester), 1, reason: '滚动后同样常显');
    });

    testWidgets('preferredSize 转发内层顶栏（含 bottom）', (tester) async {
      // 30dp 的假切换条：只要外壳肯转发，高度就该是 工具栏 + 30；
      // 若外壳自己按 kToolbarHeight 相加而漏掉 bottom，这里会差 30。
      const bar = _FakeBottomBar(height: 30);
      final inner = _handwrittenBar(glass: true, bottom: bar);
      final double expected = inner.preferredSize.height;

      final wrapper = GlassChromeAppBar(appBar: inner);
      expect(wrapper.preferredSize.height, expected);
      expect(expected, kToolbarHeight + 30,
          reason: '内层 AppBar 自己已把 bottom 算进 preferredSize');
      expect(bar.preferredSize.height, 30);
    });
  });

  testWidgets('遮罩外面必须有淡入层，否则 auto 会永远看不见遮罩', (tester) async {
    // 反例守卫：手写页若照抄工厂的 `GlassChromeFade(child: GlassTopMask())`
    // 就会得到这一层；漏了它，`GlassChromeHost` 的动画没有消费方，
    // 表现是「顶部正常、滚动后也不淡入」（静默失效，测试最该钉的形态）。
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _page(
        controller: controller,
        appBarOf: () => GlassChromeAppBar(
          appBar: _handwrittenBar(glass: true),
        ),
      ),
    );
    await _pumpFrames(tester);
    expect(
      find.descendant(
        of: find.byType(GlassChromeFade),
        matching: find.byType(FadeTransition),
      ),
      findsOneWidget,
    );
  });
}

/// 定高切换条，用于验证 `preferredSize` 的转发。
class _FakeBottomBar extends StatelessWidget implements PreferredSizeWidget {
  const _FakeBottomBar({required this.height});

  final double height;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) =>
      SizedBox(height: height, child: const SizedBox.expand());
}
