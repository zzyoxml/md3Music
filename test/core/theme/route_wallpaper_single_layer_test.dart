import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/theme/app_theme.dart';
import 'package:md3music/core/widgets/app_background.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('嵌套路由静止后不重复叠加壁纸', (tester) async {
    SharedPreferences.setMockInitialValues({'use_background_image': true});
    final provider = ThemeProvider(initialUseBackgroundImage: true);
    final innerNavigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: MaterialApp(
          theme: AppTheme.lightThemeFromSeed(AppTheme.defaultSeedColor),
          builder: (context, child) => Stack(
            fit: StackFit.expand,
            children: [const AppBackground(), child!],
          ),
          home: Navigator(
            key: innerNavigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => const Center(child: Text('内部页面')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 壁纸只由 MaterialApp.builder 绘制一份全局背景；路由不再叠局部背景层。
    // 旧版曾在每条路由内挂一层 Opacity 背景，静止后透明度归 0；该局部层已
    // 移除（转场改用 Offstage 避让旧页面），这里钉住「单层」契约。
    expect(find.byType(AppBackground), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(AppBackground),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );

    innerNavigator.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => const Center(child: Text('下一页')),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    // 转场中途也不得新增局部背景层。
    expect(find.byType(AppBackground), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(AppBackground),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppBackground), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byType(AppBackground),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
  });
}
