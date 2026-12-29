/// 封面流右上角数据源按钮测试。
///
/// 锁五件事：
/// 1. 竖屏顶栏右侧是图标按钮（带 tooltip 名字），不是常驻文字下拉字段；
/// 2. 点击展开菜单，选其它源：更新全局 [kCoverFlowSource] 并持久化 rawValue；
/// 3. 再选当前项（M3E 单选会回传空列表）：源不变、菜单选中态仍停在当前源；
/// 4. 横屏沉浸态右上角同样有该图标钮，与返回键并存；
/// 5. 外部（设置页 / 启动载入）改源：展开菜单时选中态跟着新源。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/modules/coverflow/coverflow_page.dart';
import 'package:md3music/modules/coverflow/coverflow_source.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';

const _dropdownKey = ValueKey('coverflow-source-dropdown');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // 本地 API 服务置为启动失败：切源后的请求立即被拒绝，不挂 8s 计时器。
    KugouApiClient.markServerStartFailed(KugouApiClient.markServerStarting());
    SharedPreferences.setMockInitialValues({});
    kCoverFlowIndex = 0;
    kCoverFlowSource.value = CoverFlowSource.daily;
  });

  tearDown(() {
    kCoverFlowSource.value = CoverFlowSource.daily;
    kCoverFlowIndex = 0;
  });

  Future<void> pumpPage(WidgetTester tester, {required Size viewport}) async {
    tester.view.physicalSize = viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>(
            create: (_) => KugouProvider(registerDeviceOnStart: false),
          ),
          ChangeNotifierProvider<PlayerProvider>(
            create: (_) => PlayerProvider(),
          ),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
        ],
        child: const MaterialApp(home: CoverFlowPage()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> pumpFrames(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 点开当前顶栏 / 浮层里的图标按钮，等面板展开动画推进到位。
  Future<void> openDropdown(WidgetTester tester) async {
    await tester.tap(find.byKey(_dropdownKey));
    await tester.pump();
    await pumpFrames(tester, frames: 25);
  }

  /// 面板条目（用面板里的 ListView 圈定，避免与页面其它同名文本混淆）。
  Finder menuItem(String label) =>
      find.descendant(of: find.byType(ListView), matching: find.text(label));

  /// 面板条目当前是否带勾选图标（M3E 条目 key = ValueKey(item.value)）。
  Finder itemCheck(CoverFlowSource source) => find.descendant(
        of: find.byKey(ValueKey<CoverFlowSource>(source)),
        matching: find.byIcon(Icons.check_rounded),
      );

  const portrait = Size(400, 800);
  const landscape = Size(800, 400);

  testWidgets('竖屏：右上角是带名字的数据源图标按钮', (tester) async {
    await pumpPage(tester, viewport: portrait);

    final button = find.byKey(_dropdownKey);
    expect(button, findsOneWidget);
    expect(find.byTooltip('切换歌单源'), findsOneWidget);
    expect(
      find.descendant(
        of: button,
        matching: find.byIcon(Icons.auto_awesome_motion),
      ),
      findsOneWidget,
    );
    // 当前源文案不再常驻页面，只在展开的菜单里出现。
    expect(find.text('每日推荐'), findsNothing);
    final rect = tester.getRect(button);
    expect(rect.right, greaterThan(portrait.width - 24));
    expect(rect.top, lessThan(80));
  });

  testWidgets('竖屏：点图标展开菜单，选新源后更新全局源并持久化', (tester) async {
    await pumpPage(tester, viewport: portrait);

    await openDropdown(tester);
    expect(itemCheck(CoverFlowSource.daily), findsOneWidget);
    // 测试字体较宽会让条目折行、面板高度超过上限：先滚到末项再点。
    await tester.scrollUntilVisible(
      menuItem('刷歌推荐'),
      100,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(menuItem('刷歌推荐'));
    await tester.pump();
    await pumpFrames(tester, frames: 30);

    expect(kCoverFlowSource.value, CoverFlowSource.homeDiscover);
    expect(await SettingsRepository().getCoverFlowSourceRaw(), 'homeDiscover');

    // 再展开：勾选已移到新源。
    await openDropdown(tester);
    await tester.scrollUntilVisible(
      menuItem('刷歌推荐'),
      100,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(itemCheck(CoverFlowSource.homeDiscover), findsOneWidget);
  });

  testWidgets('竖屏：再选当前项不改源，菜单勾选仍停在当前源', (tester) async {
    await pumpPage(tester, viewport: portrait);

    await openDropdown(tester);
    await tester.tap(menuItem('每日推荐'));
    await tester.pump();
    await pumpFrames(tester, frames: 30);

    expect(kCoverFlowSource.value, CoverFlowSource.daily);
    expect(await SettingsRepository().getCoverFlowSourceRaw(), isNull);

    await openDropdown(tester);
    expect(itemCheck(CoverFlowSource.daily), findsOneWidget);
  });

  testWidgets('竖屏：外部改源（设置页 / 启动载入）后菜单选中态同步更新', (tester) async {
    await pumpPage(tester, viewport: portrait);

    kCoverFlowSource.value = CoverFlowSource.fmExplore;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await openDropdown(tester);
    expect(itemCheck(CoverFlowSource.fmExplore), findsOneWidget);
    expect(itemCheck(CoverFlowSource.daily), findsNothing);
  });

  testWidgets('横屏沉浸态：右上角仍有数据源图标钮，与返回键并存', (tester) async {
    await pumpPage(tester, viewport: landscape);

    expect(find.byKey(const ValueKey('coverflow-back')), findsOneWidget);
    final button = find.byKey(_dropdownKey);
    expect(button, findsOneWidget);
    final rect = tester.getRect(button);
    expect(rect.right, greaterThan(landscape.width - 24));
    expect(rect.top, lessThan(80));

    await openDropdown(tester);
    await tester.tap(menuItem('私人FM · 电台'));
    await tester.pump();
    await pumpFrames(tester, frames: 10);

    expect(kCoverFlowSource.value, CoverFlowSource.fmRadio);
    expect(await SettingsRepository().getCoverFlowSourceRaw(), 'fmRadio');
  });
}