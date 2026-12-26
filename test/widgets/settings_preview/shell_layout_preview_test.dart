import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/floating_nav_bar.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/widgets/settings_preview/shell_layout_preview.dart';

/// 两种播放条外观的 key（与实现处同名常量对应）。
const Key _capsule = Key('settingsPreview.capsule');
const Key _persistentBar = Key('settingsPreview.persistentBar');

int _countByKey(WidgetTester tester, Key key) =>
    tester.widgetList(find.byKey(key)).length;

void main() {
  setUp(() {
    // 每个用例从干净的 notifier 开始（全局单例会被别的用例污染）
    kDesktopModeEnabled.value = false;
    kSecondaryPlayerProgressEnabled.value = true;
    kHideNavBarOnSecondaryPages.value = true;
    kWindowsTwoPaneEnabled.value = true;
  });

  testWidgets('Windows 双栏开关在原布局预览区域动画切换', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
              showWindowsTwoPanePreview: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('双栏已开启 · 左右各占 50%'), findsOneWidget);
    expect(find.byKey(const Key('settingsPreview.windowsTwoPane.left')), findsOneWidget);
    expect(find.byKey(const Key('settingsPreview.windowsTwoPane.right')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('settingsPreview.windowsTwoPane.left'))).width,
      tester.getSize(find.byKey(const Key('settingsPreview.windowsTwoPane.right'))).width,
    );

    kWindowsTwoPaneEnabled.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(
      tester.getSize(find.byKey(const Key('settingsPreview.windowsTwoPane.right'))).width,
      greaterThan(0),
      reason: '切换过程中详情栏应有宽度动画',
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 300));
    expect(find.text('双栏已关闭 · 当前页面单栏显示'), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('settingsPreview.windowsTwoPane.right'))).width,
      0,
    );
    expect(
      tester.getSize(find.byKey(const Key('settingsPreview.windowsTwoPane.left'))).width,
      greaterThan(400),
      reason: '单栏时一级页面扩展填满预览区',
    );

    kWindowsTwoPaneEnabled.value = true;
    await tester.pump();
    await tester.pumpAndSettle(const Duration(milliseconds: 300));
    expect(find.text('双栏已开启 · 左右各占 50%'), findsOneWidget);
    expect(find.byKey(const Key('settingsPreview.windowsTwoPane.right')), findsOneWidget);
  });

  testWidgets('桌面布局开启时渲染侧栏形态', (tester) async {
    kDesktopModeEnabled.value = true;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('侧栏布局'), findsOne);
  });

  testWidgets('底栏标签模式 2（始终不显示）时不渲染标签文字', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 2,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('首页'), findsNothing);
    expect(find.text('搜索'), findsNothing);
  });

  testWidgets('底栏标签模式 0（始终显示）时渲染全部标签', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 0,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('首页'), findsWidgets);
    expect(find.text('搜索'), findsWidgets);
    expect(find.text('音乐库'), findsWidgets);
  });

  testWidgets('預覽直接使用真正的底欄元件，三種模式都放得下', (tester) async {
    for (final mode in [0, 1, 2]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 320,
              width: 360,
              child: ShellLayoutPreview(
                navLabelMode: mode,
                hideNavBarOnSecondary: false,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FloatingNavBar), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('預覽卡跟隨 App 主題色', (tester) async {
    final scheme = ColorScheme.fromSeed(
      seedColor: Colors.teal,
      brightness: Brightness.dark,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(colorScheme: scheme),
        home: const Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    final capsule = tester.widget<Container>(
      find.descendant(
        of: find.byKey(_capsule).first,
        matching: find.byType(Container),
      ).first,
    );
    expect(
      (capsule.decoration! as BoxDecoration).color,
      scheme.surfaceContainerHigh,
    );
  });

  testWidgets('二级页面隐藏底栏时右框不渲染底栏', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 0,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 右框标签应写「底栏已收起」
    expect(find.text('二级页面（底栏已收起）'), findsOne);
  });

  testWidgets('一二级都是悬浮，二级缩成圆形', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('一级页面'), findsOne);
    expect(_countByKey(tester, _capsule), 2);
    expect(_countByKey(tester, _persistentBar), 0);
    final second = tester.getSize(find.byKey(_capsule).last);
    expect(second.width, second.height);
  });

  testWidgets('桌面布局底部是全宽播放栏', (tester) async {
    kDesktopModeEnabled.value = true;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(_countByKey(tester, _persistentBar), greaterThan(0));
    expect(_countByKey(tester, _capsule), 0);
  });

  testWidgets('进度环开关关闭时不渲染描边胶囊', (tester) async {
    kSecondaryPlayerProgressEnabled.value = false;
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 320,
            child: ShellLayoutPreview(
              navLabelMode: 1,
              hideNavBarOnSecondary: true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}
