import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/providers/device_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/modules/settings/settings_two_pane.dart';
import 'package:kupod_musicdisk/widgets/resizable_splitter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const double statusBar = 32;
  final bodyKey = GlobalKey();

  Widget wrap(Widget home) => MultiProvider(
    providers: [
      ChangeNotifierProvider<DeviceProvider>(create: (_) => DeviceProvider()),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
    ],
    child: MaterialApp(home: home),
  );

  Widget shell() => wrap(
    ResponsiveScaffold(
      destinations: const [
        NavigationDestination(icon: Icon(Icons.explore), label: '发现'),
        NavigationDestination(icon: Icon(Icons.favorite), label: '喜欢'),
      ],
      railDestinations: const [
        NavigationRailDestination(icon: Icon(Icons.explore), label: Text('发现')),
        NavigationRailDestination(
          icon: Icon(Icons.favorite),
          label: Text('喜欢'),
        ),
      ],
      drawerDestinations: const [
        NavigationDrawerDestination(
          icon: Icon(Icons.explore),
          label: Text('发现'),
        ),
      ],
      selectedIndex: 0,
      onDestinationSelected: (_) {},
      body: SizedBox.expand(key: bodyKey),
    ),
  );

  void useView(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final size in const [Size(1280, 800), Size(800, 1280)]) {
    testWidgets('平板 $size：侧栏线避开状态栏，内容仍铺到顶', (tester) async {
      useView(tester, size);
      await tester.pumpWidget(shell());
      await tester.pump();
      final divider = tester.getRect(find.byType(VerticalDivider));
      expect(divider.top, statusBar);
      expect(divider.bottom, size.height);
      expect(tester.getRect(find.byKey(bodyKey)).top, 0);
    });
  }

  testWidgets('手机横屏侧栏线维持原样', (tester) async {
    useView(tester, const Size(900, 400));
    await tester.pumpWidget(shell());
    await tester.pump();
    expect(tester.getRect(find.byType(VerticalDivider)).top, 0);
  });

  testWidgets('平板双栏分隔条与设置页分隔线避开状态栏', (tester) async {
    useView(tester, const Size(1280, 800));
    await tester.pumpWidget(
      wrap(Row(children: [ResizableSplitter(onDelta: (_) {})])),
    );
    final line = find.descendant(
      of: find.byType(ResizableSplitter),
      matching: find.byType(ColoredBox),
    );
    expect(tester.getRect(line).top, statusBar);
    expect(tester.getRect(line).bottom, 800);
    expect(tester.getRect(find.byType(ResizableSplitter)).top, 0);

    await tester.pumpWidget(
      wrap(
        SettingsTwoPaneBody(
          master: SizedBox.expand(key: bodyKey),
          detail: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();
    expect(tester.getRect(find.byType(VerticalDivider)).top, statusBar);
    expect(tester.getRect(find.byKey(bodyKey)).top, 0);
  });
}
