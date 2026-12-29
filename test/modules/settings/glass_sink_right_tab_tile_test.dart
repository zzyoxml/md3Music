import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart' as mu;
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/data/repositories/settings_repository.dart';
import 'package:md3music/modules/settings/glass_sink_right_tab_tile.dart';
import 'package:md3music/providers/tab_config_provider.dart';

Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (int i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Widget _host(TabConfigProvider tabs) {
  return ChangeNotifierProvider<TabConfigProvider>.value(
    value: tabs,
    child: mu.MaterialApp(
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (BuildContext context, Widget? inner) => ListenableBuilder(
        listenable: kLiquidGlassEnabled,
        builder: (BuildContext context, _) => GlassLayer(
          enabled: kLiquidGlassEnabled.value,
          tier: GlassTier.standard,
          child: inner!,
        ),
      ),
      home: const mu.Scaffold(
        body: mu.SingleChildScrollView(child: GlassSinkRightTabTile()),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    kLiquidGlassEnabled.value = true;
    kGlassSinkRightTabId.value = 'user';
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassSinkRightTabId.value = 'user';
  });

  test('持久化：默认「我的」，写入后可读回', () async {
    final SettingsRepository repository = SettingsRepository();
    expect(await repository.getGlassSinkRightTabId(), 'user');
    await repository.setGlassSinkRightTabId('favorites');
    expect(await repository.getGlassSinkRightTabId(), 'favorites');
  });

  testWidgets('下拉只列当前可见 tab；选择即时生效并持久化；隐藏后回退「我的」', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const mu.Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final TabConfigProvider tabs = TabConfigProvider();
    addTearDown(tabs.dispose);
    await tabs.settingsReady;
    await tester.pumpWidget(_host(tabs));
    await _pumpFrames(tester, frames: 5);

    Finder fieldText(String text) => find.descendant(
      of: find.byType(GlassSinkRightTabTile),
      matching: find.text(text),
    );

    expect(find.text('收起时右侧按钮'), findsOneWidget);
    expect(find.text('仅液态玻璃下生效'), findsNothing);
    expect(fieldText('我的'), findsOneWidget);

    await tester.tap(fieldText('我的'));
    await _pumpFrames(tester, frames: 20);
    final prism.PopupMenu menu = tester.widget<prism.PopupMenu>(
      find.byType(prism.PopupMenu),
    );
    expect(
      menu.items.map((prism.PopupMenuItem item) => item.label).toList(),
      <String>['发现', '收藏', 'LaunchPad', '本地音乐', '我的'],
    );

    await tester.tap(
      find.descendant(
        of: find.byType(prism.PopupMenu),
        matching: find.text('收藏'),
      ),
    );
    await _pumpFrames(tester, frames: 20);
    expect(kGlassSinkRightTabId.value, 'favorites');
    expect(await SettingsRepository().getGlassSinkRightTabId(), 'favorites');
    expect(fieldText('收藏'), findsOneWidget, reason: '字段显示新选择');

    await tabs.toggleTabVisibility('favorites');
    await _pumpFrames(tester, frames: 10);
    expect(
      fieldText('我的'),
      findsOneWidget,
      reason: '已选 tab 被隐藏时显示并回退「我的」',
    );
    expect(fieldText('收藏'), findsNothing);
    expect(kGlassSinkRightTabId.value, 'favorites', reason: '保留原持久化值');
    expect(await SettingsRepository().getGlassSinkRightTabId(), 'favorites');

    await tabs.toggleTabVisibility('favorites');
    await _pumpFrames(tester, frames: 10);
    expect(fieldText('收藏'), findsOneWidget, reason: '重新显示后自动恢复原选择');
  });

  testWidgets('单选重复点击当前项：不写空值，当前选择保持', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const mu.Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final TabConfigProvider tabs = TabConfigProvider();
    addTearDown(tabs.dispose);
    await tabs.settingsReady;
    await SettingsRepository().setGlassSinkRightTabId('user');
    await tester.pumpWidget(_host(tabs));
    await _pumpFrames(tester, frames: 5);

    Finder fieldText(String text) => find.descendant(
      of: find.byType(GlassSinkRightTabTile),
      matching: find.text(text),
    );
    await tester.tap(fieldText('我的'));
    await _pumpFrames(tester, frames: 20);
    await tester.tap(
      find.descendant(
        of: find.byType(prism.PopupMenu),
        matching: find.text('我的'),
      ),
    );
    await _pumpFrames(tester, frames: 20);

    expect(kGlassSinkRightTabId.value, 'user');
    expect(await SettingsRepository().getGlassSinkRightTabId(), 'user');
    expect(fieldText('我的'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非液态玻璃档：下拉禁用并提示仅液态玻璃下生效', (
    WidgetTester tester,
  ) async {
    kLiquidGlassEnabled.value = false;
    tester.view.physicalSize = const mu.Size(500, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final TabConfigProvider tabs = TabConfigProvider();
    addTearDown(tabs.dispose);
    await tabs.settingsReady;
    await tester.pumpWidget(_host(tabs));
    await tester.pump();

    expect(find.text('仅液态玻璃下生效'), findsOneWidget);
    final M3EDropdownMenu<String> menu = tester.widget<M3EDropdownMenu<String>>(
      find.byType(M3EDropdownMenu<String>),
    );
    expect(menu.enabled, isFalse);
    expect(menu.onSelectionChanged, isNull);

    await tester.tap(find.text('我的'));
    await _pumpFrames(tester, frames: 10);
    expect(find.byType(M3EDropdownMenu<String>), findsOneWidget);
    expect(find.text('收藏'), findsNothing, reason: '禁用态点击不应展开菜单');
  });
}