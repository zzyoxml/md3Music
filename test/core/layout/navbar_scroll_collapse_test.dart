import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/layout/bottom_chrome_scope.dart';
import 'package:md3music/core/layout/bottom_chrome_sink.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/providers/theme_provider.dart';

/// 滚动收起底栏（[kNavBarScrollCollapseEnabled]）的回归测试。
///
/// 断言的核心是 **阈值触发**：单段拖动累计位移不足 [kScrollCollapseTriggerDistance]
/// 时底栏纹丝不动；过阈值后整体走一段动画落到端点（非玻璃档 180ms），中途反向
/// 划过展开阈值即回到展开；位移不够但松手甩动同样触发。另覆盖到顶复位、
/// 关闭时零影响、横屏不参与。
///
/// 探针订阅的是 `collapseProgress` 的逐帧进度，不用 `chromeCollapseOf` 读数：
/// 后者在「坞位不存在」（横屏 rail / 已完全收起）时按设计兜底返回 1.0，会把
/// 「进度 0 + 无底栏」误报成「完全收起」，而本文件要区分的正是这两件事。
/// 页面 body 实例跨帧稳定，所以探针必须自己订阅、不能靠 InheritedWidget 重建。
class _Probe extends StatefulWidget {
  const _Probe({required this.onCollapse});

  final ValueChanged<double> onCollapse;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  Animation<double>? _progress;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final Animation<double>? next =
        BottomChromeScope.collapseStateOf(context).animation;
    if (identical(next, _progress)) return;
    _progress?.removeListener(_report);
    _progress = next;
    _progress?.addListener(_report);
    _report();
  }

  void _report() {
    final Animation<double>? animation = _progress;
    if (animation != null) widget.onCollapse(animation.value);
  }

  @override
  void dispose() {
    _progress?.removeListener(_report);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      key: const Key('list'),
      itemCount: 60,
      itemExtent: 80,
      itemBuilder: (BuildContext context, int i) => SizedBox(
        height: 80,
        child: Text('row $i'),
      ),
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

  /// 手机竖屏：宽 400 < 600 → compact 分支（底栏走 NavigationBar）。
  /// padding 为 0 → 槽位高 = NavigationBar 高度 = 64（labelBehavior 默认 alwaysShow）。
  void setPhoneViewport(WidgetTester tester) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
  }

  /// 等收起 / 展开动画走完。非玻璃档 180ms；玻璃弹簧约 0.55s 落定。
  /// 手势仍按住时不能 pumpAndSettle，所以逐帧推到 800ms（两种档位都够）。
  Future<void> pumpScrollSettle(WidgetTester tester) async {
    for (int i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Widget host({
    required bool enabled,
    bool hideNavigation = false,
    int selectedIndex = 0,
    ValueChanged<double>? onCollapse,
    Widget? customBody,
    bool tabbedBody = false,
  }) {
    final Widget body = customBody ??
        (tabbedBody
            // 「我的收藏」等页面的结构：纵向列表装在 TabBarView（横分页器）
            // 的某一页里。分页器本身是 Viewport，会把冒泡上来的通知 depth
            // 抬成 1 —— 壳层监听按 depth 过滤就会让这类页面永远收不起底栏。
            ? Column(
                children: [
                  Expanded(
                    child: DefaultTabController(
                      length: 2,
                      child: TabBarView(
                        children: <Widget>[
                          onCollapse == null
                              ? const SizedBox.shrink()
                              : _Probe(onCollapse: onCollapse),
                          const SizedBox.shrink(),
                        ],
                      ),
                    ),
                  ),
                ],
              )
            : (onCollapse == null
                  ? const SizedBox.expand(key: Key('body'))
                  : _Probe(onCollapse: onCollapse)));
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ],
      child: MaterialApp(
        home: ResponsiveScaffold(
          destinations: const <NavigationDestination>[
            NavigationDestination(
              icon: Icon(Icons.home_outlined),
              label: '首页',
            ),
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
          selectedIndex: selectedIndex,
          onDestinationSelected: (int _) {},
          scrollCollapseEnabled: enabled,
          hideNavigation: hideNavigation,
          body: body,
        ),
      ),
    );
  }

  testWidgets('开关关闭时滚动不推动底栏（零影响）', (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: false, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(collapse, 0.0);

    await tester.drag(find.byKey(const Key('list')), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '关闭时滚动量不得改变收起进度');
    expect(find.byType(NavigationBar), findsOneWidget, reason: '底栏始终在场');
  });

  testWidgets('阈值内纹丝不动；上滑过阈值才整体收起，反向划过展开阈值即展开',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(collapse, 0.0);

    // 用分步手势推进，避免 fling 的速度/惯性干扰。
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    // 阈值 32dp：先上滑 16dp —— 进度必须是 0（旧实现此处已到 0.25）。
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    expect(collapse, 0.0, reason: '位移未过阈值，底栏不得动（不再与滑动进度绑定）');
    await tester.pump(const Duration(milliseconds: 100));
    expect(collapse, 0.0, reason: '阈值内继续停留也不得起动画');

    // 再上滑 16dp（累计 32dp）→ 触发收起动画，落到 1.0。
    await gesture.moveBy(const Offset(0, -16));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(collapse, greaterThan(0.0), reason: '过阈值即起动画');
    expect(collapse, lessThan(1.0), reason: '走的是动画，不是过阈值当帧瞬移');
    await pumpScrollSettle(tester);
    expect(collapse, 1.0, reason: '动画落点是端点 1.0，不是与位移成比例的中间值');
    expect(
      find.byType(NavigationBar),
      findsNothing,
      reason: '进度到 1 后槽位必须移除（否则 body 底部会露一条空带）',
    );

    // 反向：触发后行程清零，下滑 16dp 未到展开阈值 24dp —— 仍收起。
    await gesture.moveBy(const Offset(0, 16));
    await tester.pump();
    expect(collapse, 1.0, reason: '反向未过展开阈值不动');
    // 再下滑 16dp（累计 32dp ≥ 24）→ 展开动画回到 0.0。
    await gesture.moveBy(const Offset(0, 16));
    await tester.pump();
    await pumpScrollSettle(tester);
    expect(collapse, 0.0, reason: '反向划过展开阈值应展开');
    expect(find.byType(NavigationBar), findsOneWidget, reason: '底栏重新进树');
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('收起动画中途反向：可被打断，回到展开端点',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();

    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -20));
    await tester.pump();
    // 动画刚起步：进度在 (0, 1) 之间。
    await tester.pump(const Duration(milliseconds: 40));
    expect(collapse, greaterThan(0.0));
    expect(collapse, lessThan(1.0), reason: '此刻收起动画还在半路');

    // 不等它跑完，立刻反向下滑 30dp（≥ 展开阈值 24dp）。
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '中途反向必须把在跑的收起动画带回展开端点');
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('位移未过阈值但松手是甩动：按速度方向触发收起 / 展开',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();

    // 只拖 28dp（阈值 32 之内），但 40ms 内划完：松手速度约 700dp/s。
    // 不用 tester.fling：它把位移摊成 50 步，小位移下每步 0.4dp、速度估值为 0，
    // 测不出速度触发；所以手工给出带时间戳的手势。
    TestGesture quick = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 1; i <= 4; i++) {
      await quick.moveBy(
        const Offset(0, -7),
        timeStamp: Duration(milliseconds: 10 * i),
      );
    }
    await quick.up(timeStamp: const Duration(milliseconds: 41));
    await tester.pumpAndSettle();
    expect(collapse, 1.0, reason: '轻甩一下内容已滚远，底栏必须跟着收起');
    expect(find.byType(NavigationBar), findsNothing);

    // 反向甩动：只划 20dp（< 展开阈值 24dp），24ms 内划完 ≈ 830dp/s —— 纯靠速度展开。
    quick = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 1; i <= 4; i++) {
      await quick.moveBy(
        const Offset(0, 5),
        timeStamp: Duration(milliseconds: 6 * i),
      );
    }
    await quick.up(timeStamp: const Duration(milliseconds: 25));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '向下甩动应展开底栏');
    expect(find.byType(NavigationBar), findsOneWidget);

    // 对照：同样的 28dp 轨迹放慢到 300ms 划完 —— 位移、速度都不够 → 不动。
    final TestGesture slow = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 1; i <= 4; i++) {
      await slow.moveBy(
        const Offset(0, -7),
        timeStamp: Duration(milliseconds: 75 * i),
      );
    }
    await slow.up(timeStamp: const Duration(milliseconds: 301));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '位移与速度都不够时底栏保持展开');
  });

  testWidgets('滚回列表顶端时底栏恒展开（到顶复位）',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();

    // 先上滑收起。
    TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -16));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(collapse, 1.0);

    // 一路下滑回到顶端：到顶即复位。
    gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 0; i < 10; i++) {
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '到顶必须展开，不留在半空');
  });

  testWidgets('横屏 rail 布局不参与滚动收起', (WidgetTester tester) async {
    // 宽 900 >= 600 → rail 分支，底栏本就是侧边 NavigationRail。
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(900, 500);
    addTearDown(tester.view.reset);

    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(collapse, 0.0);
    await tester.drag(find.byKey(const Key('list')), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: 'rail 布局无底部导航栏，滚动不参与');
  });

  testWidgets('横屏**底部底栏**（窄横屏，非 rail）同样不参与滚动收起',
      (WidgetTester tester) async {
    // 500×400：宽 < 600 → 走 compact 分支（底部 NavigationBar），但方向是横屏。
    // 用户实测反馈（2026-11-27）：开关打开时横屏上滑也必须让底栏常驻 ——
    // 滚动收起是「竖屏内容优先」的产物，横屏照做只会让底栏无故消失。
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(500, 400);
    addTearDown(tester.view.reset);

    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(collapse, 0.0);
    expect(find.byType(NavigationBar), findsOneWidget, reason: '横屏窄屏仍是底部底栏');

    await tester.drag(find.byKey(const Key('list')), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '横屏下滚动不得推动底栏（开关只管竖屏）');
    expect(find.byType(NavigationBar), findsOneWidget, reason: '底栏必须始终在场');
  });

  testWidgets('横屏转竖屏：滚动收起随即恢复', (WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(500, 400);
    addTearDown(tester.view.reset);

    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byKey(const Key('list')), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '横屏不参与');

    // 转竖屏（宽 < 高）：阈值收起重新生效（80dp 远超 32dp 阈值）。
    tester.view.physicalSize = const Size(400, 800);
    await tester.pumpAndSettle();
    collapse = 0.0;
    await tester.drag(find.byKey(const Key('list')), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(collapse, 1.0, reason: '竖屏下滚动必须重新触发底栏收起');
  });

  testWidgets('底栏缓存不吞更新：切 tab 后选中态与高度档位照常生效',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      0,
    );

    // 切到第 2 个 tab：缓存键里的 selectedIndex 变了，必须重建出新的底栏。
    await tester.pumpWidget(
      host(enabled: true, selectedIndex: 1, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
      reason: '缓存必须按 selectedIndex 失效，否则切 tab 后底栏停在旧选中态',
    );
  });

  testWidgets('收起动画期间底栏 widget 实例跨帧复用（缓存生效）',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();

    final TestGesture g = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    int? firstHash;
    int changes = 0;
    // 6 × 12 = 72dp：扣掉起手消掉的触摸溢出也稳过 32dp 阈值，
    // 采样窗口里既有「阈值内不动」的帧也有收起动画的帧。
    for (int i = 0; i < 6; i++) {
      await g.moveBy(const Offset(0, -12));
      await tester.pump();
      final int h = identityHashCode(
        tester.widget<NavigationBar>(find.byType(NavigationBar)),
      );
      if (firstHash == null) {
        firstHash = h;
      } else if (h != firstHash) {
        changes++;
      }
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(
      changes,
      0,
      reason: '收起动画期间底栏必须复用同一 widget 实例（否则每帧重建底栏子树，'
          '实测 8.6ms/帧）',
    );
    expect(collapse, 1.0, reason: '动画走完后落到收起端点');
  });

  testWidgets('收起中进二级页再返回：滚动那一位不复活（合并进度不残留）',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    // 1) 先滚动收起底栏。
    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -16));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(collapse, 1.0);

    // 2) 进二级页（hideNavigation 翻 true）→ 返回一级页。
    await tester.pumpWidget(
      host(
        enabled: true,
        hideNavigation: true,
        onCollapse: (double v) => collapse = v,
      ),
    );
    await tester.pumpAndSettle();
    expect(collapse, 1.0, reason: '二级页转场收起，底栏仍应完全隐藏');

    await tester.pumpWidget(
      host(enabled: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(
      collapse,
      0.0,
      reason: '回到一级页时滚动那一位必须已复位，否则合并取大让底栏留在收起态',
    );
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('TabBarView 页面内列表上滑过阈值同样收起（收藏页结构）',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    await tester.pumpWidget(
      host(enabled: true, tabbedBody: true, onCollapse: (double v) => collapse = v),
    );
    await tester.pumpAndSettle();
    expect(collapse, 0.0);

    // 与裸 ListView 同口径：四步上滑共 64dp，远超 32dp 阈值，应落到 1.0。
    // 修复前 TabBarView 的分页视口会把通知 depth 抬成 1 被壳层拦下，进度恒 0。
    // 分页器的拖拽竞技场逐帧解析，通知比手势晚一帧到 —— 步进后先统一收尾，
    // 不逐步断言（避免把帧延迟误判成换算偏差）。
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('list'))),
    );
    for (int i = 0; i < 4; i++) {
      await gesture.moveBy(const Offset(0, -16));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      collapse,
      1.0,
      reason: 'TabBarView 内列表的纵向滚动量必须同样计入阈值行程',
    );
    expect(
      find.byType(NavigationBar),
      findsNothing,
      reason: '进度到 1 后槽位移除',
    );
  });

  testWidgets('嵌套横向轮播滚动不推动底栏（原过滤意图保留）',
      (WidgetTester tester) async {
    setPhoneViewport(tester);
    double collapse = -1;
    // 列表里嵌一条横向轮播：拖它（通知轴为横向）不应推动底栏。
    await tester.pumpWidget(
      host(
        enabled: true,
        // 列表里嵌一条横向轮播：拖它（通知轴为横向）不应推动底栏。
        customBody: Column(
          children: [
            SizedBox(
              height: 200,
              child: SingleChildScrollView(
                key: const Key('carousel'),
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < 12; i++)
                      SizedBox(
                        width: 160,
                        child: Center(child: Text('car $i')),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: _Probe(onCollapse: (double v) => collapse = v),
            ),
          ],
        ),
        onCollapse: (double v) => collapse = v,
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byKey(const Key('carousel')), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(collapse, 0.0, reason: '横向轴的滚动通知被拦下，底栏不得动');
    expect(find.byType(NavigationBar), findsOneWidget);
  });
}