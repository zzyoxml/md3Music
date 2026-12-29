import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/layout/bottom_chrome_scope.dart';
import 'package:md3music/core/layout/bottom_chrome_sink.dart';
import 'package:md3music/core/layout/glass_dock_raise.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/providers/theme_provider.dart';

/// 同时上报「合并进度」与「只含滚动那一位」的探针。
///
/// 合并进度 = 路由转场 ∨ 滚动收起（逐帧取大），胶囊的**竖直**抬升读它 ——
/// 跟随的是 Dock 到底收起了多少，不管谁触发的；滚动那一位只由滚动触发
/// （过阈值后走动画），胶囊左右内收 / 只留播放键 / 补位圆钮都只许读它
/// （进二级页不得触发）。
class _Probe extends StatefulWidget {
  const _Probe({required this.onState});

  final void Function(double merged, double scroll) onState;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  Animation<double>? _merged;
  ValueListenable<double>? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final BottomChromeState state = BottomChromeScope.collapseStateOf(context);
    if (!identical(state.animation, _merged)) {
      _merged?.removeListener(_report);
      _merged = state.animation;
      _merged?.addListener(_report);
    }
    if (!identical(state.scrollAnimation, _scroll)) {
      _scroll?.removeListener(_report);
      _scroll = state.scrollAnimation;
      _scroll?.addListener(_report);
    }
    _report();
  }

  void _report() {
    widget.onState(_merged?.value ?? -1, _scroll?.value ?? -1);
  }

  @override
  void dispose() {
    _merged?.removeListener(_report);
    _scroll?.removeListener(_report);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      key: const Key('list'),
      itemCount: 60,
      itemExtent: 80,
      itemBuilder: (BuildContext context, int i) =>
          SizedBox(height: 80, child: Text('row $i')),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    PlayerPanelSignal.expansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
  });

  tearDown(() {
    PlayerPanelSignal.expansion.value = 0.0;
    PlayerPanelSignal.publishAnchor(top: 0, bottom: 0);
  });

  /// 手机竖屏：宽 400 < 600 → compact 分支（底栏走 NavigationBar / 玻璃 Dock）。
  void setPhoneViewport(WidgetTester tester) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
  }

  Widget host({
    required bool enabled,
    bool hideNavigation = false,
    required void Function(double merged, double scroll) onState,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        home: ResponsiveScaffold(
          destinations: const <NavigationDestination>[
            NavigationDestination(icon: Icon(Icons.home_outlined), label: '首页'),
            NavigationDestination(
              icon: Icon(Icons.search_outlined),
              label: '搜索',
            ),
          ],
          railDestinations: const <NavigationRailDestination>[
            NavigationRailDestination(
              icon: Icon(Icons.home_outlined),
              label: Text('首页'),
            ),
            NavigationRailDestination(
              icon: Icon(Icons.search_outlined),
              label: Text('搜索'),
            ),
          ],
          drawerDestinations: const <NavigationDrawerDestination>[],
          selectedIndex: 0,
          onDestinationSelected: (int _) {},
          scrollCollapseEnabled: enabled,
          hideNavigation: hideNavigation,
          body: _Probe(onState: onState),
        ),
      ),
    );
  }

  group('resolveGlassDockRaise（胶囊竖直抬升的唯一判据）', () {
    test('Dock 完整在场：抬升 = 槽位全高', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.0,
          dockSlotHeight: 91.0,
        ),
        91.0,
      );
    });

    test('随收起进度线性衰减，收起到底归零（胶囊跟着沉到底）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.5,
          dockSlotHeight: 91.0,
        ),
        45.5,
      );
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 1.0,
          dockSlotHeight: 91.0,
        ),
        0.0,
      );
    });

    test('非玻璃恒 0（没有 Dock 可让位）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: false,
          chromeCollapse: 0.0,
          dockSlotHeight: 91.0,
        ),
        0.0,
      );
    });
  });

  testWidgets('滚动过阈值同时推进合并进度与「只含滚动」那一位', (
    WidgetTester tester,
  ) async {
    setPhoneViewport(tester);
    double merged = -1;
    double scroll = -1;
    await tester.pumpWidget(
      host(
        enabled: true,
        onState: (m, s) {
          merged = m;
          scroll = s;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(merged, 0.0);
    expect(scroll, 0.0);

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    // 阈值内（累计 16dp < 32dp）：两位都纹丝不动。
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    expect(merged, 0.0, reason: '未过阈值合并进度不得动');
    expect(scroll, 0.0, reason: '未过阈值滚动那一位不得动');

    // 再划 16dp 过阈值：同一条动画推动两位（手指仍按着，逐帧推进）。
    await gesture.moveBy(const Offset(0, -16));
    for (int i = 0; i < 16 && scroll < 0.5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }

    expect(scroll, greaterThan(0.5), reason: '过阈值后滚动那一位随动画前进');
    expect(merged, greaterThan(0.5), reason: '滚动应推动合并进度');
    expect(merged, greaterThanOrEqualTo(scroll), reason: '合并进度取两者较大值');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scroll, 1.0, reason: '动画落点是收起端点');
    expect(merged, 1.0);
  });

  testWidgets('路由转场（hideNavigation）只推动合并进度，滚动位保持 0', (
    WidgetTester tester,
  ) async {
    setPhoneViewport(tester);
    double merged = -1;
    double scroll = -1;
    await tester.pumpWidget(
      host(
        enabled: true,
        hideNavigation: true,
        onState: (m, s) {
          merged = m;
          scroll = s;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(merged, 1.0, reason: '进二级页时合并进度应到 1');
    expect(scroll, 0.0, reason: '进二级页不得让滚动那一位动（胶囊不收窄）');
  });

  testWidgets('二级页面（hideNavigation）里滚动完全不参与滚动收起', (
    WidgetTester tester,
  ) async {
    setPhoneViewport(tester);
    double merged = -1;
    double scroll = -1;
    await tester.pumpWidget(
      host(
        enabled: true,
        hideNavigation: true,
        onState: (m, s) {
          merged = m;
          scroll = s;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(merged, 1.0);
    expect(scroll, 0.0);

    // 在二级页面里上划：不得推动滚动那一位（否则胶囊会被推到底、圆钮冒出来）。
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -16));
      await tester.pump();
    }
    expect(scroll, 0.0, reason: '二级页面不需要播放条下沉为胶囊');
    expect(merged, 1.0);
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
