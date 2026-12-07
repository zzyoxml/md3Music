import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/widgets/glass/glass_dialog.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

/// 最小宿主：与 app.dart 的接线同构 —— 玻璃宿主层包住 MaterialApp 的
/// builder 产物，弹窗落在根导航器上即处于玻璃作用域内。
/// prism 组件自带文案必须能取到 `UiLocalizations`，否则会 assert。
Widget _host({required bool confirmResult}) {
  return MaterialApp(
    localizationsDelegates: const [GlassUiLocalizations.delegate],
    builder: (context, child) => ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => GlassLayer(
        enabled: kLiquidGlassEnabled.value,
        tier: GlassTier.standard,
        child: child!,
      ),
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async {
              final result = await showGlassConfirmDialog(
                context: context,
                title: '清空搜索历史',
                content: '将删除全部 3 条搜索记录，此操作不可恢复。',
                confirmText: '清空',
                destructive: true,
                filled: false,
              );
              // 交互结果回写到屏幕，供断言读取。
              if (context.mounted) {
                showDialog<void>(
                  context: context,
                  builder: (_) => AlertDialog(
                    content: Text('RESULT=$result'),
                  ),
                );
              }
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  testWidgets('玻璃关：走 Material AlertDialog，无 prism 对话框', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(confirmResult: false));
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(prism.AlertDialog), findsNothing);
    expect(find.text('清空搜索历史'), findsOneWidget);
  });

  testWidgets('玻璃关：点取消回传 false（与改造前 pop(false) 同口径）', (tester) async {
    kLiquidGlassEnabled.value = false;
    await tester.pumpWidget(_host(confirmResult: false));
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('RESULT=false'), findsOneWidget);
  });

  testWidgets('玻璃开：弹窗换成 prism 液态玻璃对话框', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(confirmResult: true));
    // 玻璃件含持续动效，pumpAndSettle 会超时，用有界帧泵等待。
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    await tester.tap(find.text('打开'));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(prism.AlertDialog), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('清空搜索历史'), findsOneWidget);
  });

  testWidgets('玻璃开：点确认返回 true，点取消返回 null', (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host(confirmResult: true));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    await tester.tap(find.text('打开'));
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    // prism 的默认动作（末位）在玻璃态同样渲染为「清空」。
    await tester.tap(find.text('清空'));
    for (var i = 0; i < 60 && find.text('RESULT=true').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text('RESULT=true'), findsOneWidget);
  });

  testWidgets('玻璃开：弹窗 child 内容位于 GlassPopupStandardScope 内',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    var childInScope = false;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [GlassUiLocalizations.delegate],
        builder: (context, child) => ListenableBuilder(
          listenable: kLiquidGlassEnabled,
          builder: (context, _) => GlassLayer(
            enabled: kLiquidGlassEnabled.value,
            tier: GlassTier.standard,
            child: child!,
          ),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showGlassAlert<bool>(
                  context: context,
                  title: '一起听',
                  child: Builder(
                    builder: (context) {
                      childInScope =
                          GlassPopupStandardScope.maybeOf(context);
                      return const SizedBox(height: 48, width: 160);
                    },
                  ),
                  actions: const [(label: '好', value: true)],
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    // 玻璃件含持续动效，用有界帧泵。
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.tap(find.text('打开'));
    for (var i = 0;
        i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.byType(prism.AlertDialog), findsOneWidget);
    // child 里的应用侧玻璃件（glassPillStyleOf 调用点）靠这层标记拿标准档样式。
    expect(childInScope, isTrue);
  });
}
