// issue #279：点击导航栏切换页面时动画丢失。
//
// 根因：tab 壳层用 IndexedStack 保活已访问过的 tab，ContentEntrance 只在
// 首次构建时播放入场动画 —— 第二次切回同一 tab 是硬切。
//
// 修复：壳层维护「该 tab 被切到的次数」令牌（activationCount），经
// pageBuilder 传给 ContentEntrance.replayToken，令牌变化时重播入场。
// 本文件覆盖两个壳层（ResponsiveShell = 手机/TV，DesktopShell = Windows）。
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/layout/desktop_shell.dart';
import 'package:md3music/core/layout/responsive_shell.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/widgets/app_animation.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _UnusedPlayerProvider extends ChangeNotifier
    implements PlayerProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) {
    // NowPlayingBar 等会读任意 getter：全部返回 null，setter/方法放行给
    // super（抛错即可，测试只用 getter）。
    if (invocation.isGetter) return null;
    return super.noSuchMethod(invocation);
  }
}

TabItem _tab(String id) => TabItem(id: id, label: id);

/// 页面内容与真实壳层一致：包 ContentEntrance，replayToken 接壳层令牌。
/// ValueKey 区分保活的多个页面，便于定位各自的入场动画。
Widget _page(String id, int token) => ContentEntrance(
      key: ValueKey('entrance-$id'),
      replayToken: token,
      child: Scaffold(body: Center(child: Text('page-$id'))),
    );

/// 记录每个 tab 收到的令牌序列。
void _record(String id, int count, Map<String, List<int>> log) {
  log.putIfAbsent(id, () => []).add(count);
}

void main() {
  group('切回已保活的 tab 重新播放入场动画（issue #279）', () {
    testWidgets('ResponsiveShell：令牌递增 + 动画重播', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 869);
      addTearDown(tester.view.reset);
      final shellKey = GlobalKey<ResponsiveShellState>();
      final tokens = <String, List<int>>{};
      Widget shell(int selected) => MaterialApp(
            home: ResponsiveShell(
              key: shellKey,
              visibleTabs: [_tab('discover'), _tab('search')],
              selectedIndex: selected,
              pageBuilder: (id, count) {
                _record(id, count, tokens);
                return _page(id, count);
              },
            ),
          );

      await tester.pumpWidget(shell(0));
      await tester.pumpAndSettle();
      expect(find.text('page-discover'), findsOneWidget);
      expect(find.text('page-search'), findsNothing);
      // 首次访问：发现页令牌 0（仅首次播放）。
      expect(tokens['discover'], [0]);

      // 切到搜索：搜索页首次构建，壳层先递增再构建 → 令牌 1。
      await tester.pumpWidget(shell(1));
      await tester.pumpAndSettle();
      expect(find.text('page-search'), findsOneWidget);
      expect(tokens['search'], [1]);

      // 切回发现：已保活的页面不重建，但令牌递增 → 入场动画重播。
      await tester.pumpWidget(shell(0));
      await tester.pump(const Duration(milliseconds: 80)); // 动画进行中
      final fade = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byKey(const ValueKey('entrance-discover')),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(fade.opacity.value, lessThan(1), reason: '切回后入场动画应重播');
      await tester.pumpAndSettle();
      final settled = tester.widget<FadeTransition>(
        find.descendant(
          of: find.byKey(const ValueKey('entrance-discover')),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(settled.opacity.value, 1);
      // 发现页令牌序列：首次 0（壳层切 tab 时可能预重建一次，仍是 0），
      // 切回后递增到 1 → 入场动画重播。
      expect(tokens['discover']!.first, 0, reason: '首次构建令牌 0');
      expect(tokens['discover']!.last, 1, reason: '切回后令牌递增到 1（重播入场）');
      // 搜索页首次构建即令牌 1（壳层先递增再构建）；之后即便被重建令牌
      // 不变（不重播），切回发现后令牌也不会涨到 2。
      expect(tokens['search']!.every((t) => t == 1), isTrue);
    });

    testWidgets('DesktopShell：切回已保活的 tab 令牌递增', (tester) async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // 与 desktop_shell_settings_reset_test 一致：ThemeProvider 就绪前先给
      // secure storage / shared preferences 打 mock，否则 windowsSettingsReady
      // 挂起（pumpAndSettle 永不收敛）。
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final theme = ThemeProvider();
      await theme.windowsSettingsReady;
      addTearDown(theme.dispose);
      final shellKey = GlobalKey<DesktopShellState>();
      final tokens = <String, List<int>>{};
      Widget shell(int selected) => MultiProvider(
            providers: [
              ChangeNotifierProvider<ThemeProvider>.value(value: theme),
              ChangeNotifierProvider<PlayerProvider>.value(
                value: _UnusedPlayerProvider(),
              ),
            ],
            child: MaterialApp(
              theme: ThemeData(useMaterial3: true),
              home: DesktopShell(
                key: shellKey,
                visibleTabs: [_tab('discover'), _tab('search')],
                selectedIndex: selected,
                onDestinationSelected: (_) {},
                pageBuilder: (id, count) {
                  _record(id, count, tokens);
                  return _page(id, count);
                },
                railDestinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.home_outlined),
                    selectedIcon: Icon(Icons.home),
                    label: Text('发现'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.search_outlined),
                    selectedIcon: Icon(Icons.search),
                    label: Text('搜索'),
                  ),
                ],
              ),
            ),
          );

      await tester.pumpWidget(shell(0));
      await tester.pumpAndSettle();
      await tester.pumpWidget(shell(1));
      await tester.pumpAndSettle();
      await tester.pumpWidget(shell(0));
      await tester.pumpAndSettle();
      // 发现页令牌序列：首次 0 → 切回递增到 1；搜索页令牌恒为 1（不重播）。
      expect(tokens['discover']!.first, 0);
      expect(tokens['discover']!.last, 1);
      expect(tokens['search']!.every((t) => t == 1), isTrue);
      expect(find.text('page-discover'), findsOneWidget);
    });
  });
}
