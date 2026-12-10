// Windows 端 SnackBar 宿主（`core/widgets/desktop_snack_host.dart`）的呈现契约：
// - showToast 在 Windows 分流到 desktopSnackMessages 流，宿主订阅后呈现；
// - 位置为宿主坐标顶部（Positioned.top=32，躲开窗口标题栏）；
// - 短时长 ≈2s / 长时长 ≈3.5s 自动消失；连发消息替换当前条并重置计时。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/layout/bottom_chrome_sink.dart';
import 'package:md3music/core/utils/app_toast.dart';
import 'package:md3music/core/widgets/desktop_snack_host.dart';

/// 只在 Windows 平台跑（showToast 的分流条件）；group 不支持 variant，逐用例挂。
final TargetPlatformVariant _windows =
    TargetPlatformVariant.only(TargetPlatform.windows);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpHost(WidgetTester tester) {
    return tester.pumpWidget(
      // 宿主活跃时返回 Positioned，必须挂在 Stack 内（与 app.dart 的挂法一致）。
      MaterialApp(
        home: const Scaffold(
          body: Stack(children: [DesktopSnackHost()]),
        ),
      ),
    );
  }

  testWidgets('Windows 提示在顶部呈现，短/长时长按时消失', (tester) async {
    await pumpHost(tester);

    // 空闲：无提示条。
    expect(find.byType(SnackBar), findsNothing);

    showToast('已保存');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('已保存'), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    // 顶部定位：SnackBar 位于宿主坐标 32dp 之下（标题栏净空）。
    final positioned = tester.widget<Positioned>(
      find.ancestor(
        of: find.byType(SnackBar),
        matching: find.byType(Positioned),
      ),
    );
    expect(positioned.top, 32);
    // 宽度约束：最大 480 居中（长文案不拉满整窗）。
    final constrained = tester.widget<ConstrainedBox>(
      find.ancestor(
        of: find.byType(SnackBar),
        matching: find.byType(ConstrainedBox),
      ),
    );
    expect(constrained.constraints.maxWidth, 480);

    // 短时长 2s 后自动消失。
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    // 长时长 3.5s。
    showToast('稍后重试', long: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('稍后重试'), findsOneWidget);
    // 3.6s > 3.5s：计时到点触发反向退场；settle 消化 200ms 退场动画。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  }, variant: _windows);

  testWidgets('连发消息替换当前条并重置计时', (tester) async {
    await pumpHost(tester);

    showToast('第一条');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 1.5s（短时长 2s 到点前）连发新消息：替换并重启计时。
    await tester.pump(const Duration(milliseconds: 1500));
    showToast('第二条');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('第一条'), findsNothing);
    expect(find.text('第二条'), findsOneWidget);

    // 替换后计时已重置：3.25s 处仍可见（新计时 3.75s 到点）。
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('第二条'), findsOneWidget);
    // 3.85s > 3.75s：计时到点触发反向退场；settle 消化退场动画。
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
  }, variant: _windows);

  testWidgets('FullPlayer 展开时提示条下移到顶栏之下（expansion 联动）',
      (tester) async {
    // PlayerPanelSignal.expansion 是全局单例，测试前后必须还原，避免泄漏给其它用例。
    final expansionBefore = PlayerPanelSignal.expansion.value;
    addTearDown(() {
      PlayerPanelSignal.expansion.value = expansionBefore;
    });

    await pumpHost(tester);
    showToast('音量 55%');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // 展开前：32（窗口标题栏之下）。
    expect(
      tester
          .widget<Positioned>(
            find.ancestor(
              of: find.byType(SnackBar),
              matching: find.byType(Positioned),
            ),
          )
          .top,
      32,
    );

    // FullPlayer 展开（标题栏收起、48dp 播放页顶栏顶到 y=0）：提示条让位到 52。
    PlayerPanelSignal.expansion.value = 1;
    await tester.pump();
    expect(
      tester
          .widget<Positioned>(
            find.ancestor(
              of: find.byType(SnackBar),
              matching: find.byType(Positioned),
            ),
          )
          .top,
      52,
    );
  }, variant: _windows);
}
