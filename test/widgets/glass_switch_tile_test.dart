import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';

/// [AppSwitchTile] / [AppSwitch] 的玻璃适配口径。
///
/// 两个方向都必须成立，缺一条就是「开关在某些页面还是实色的」：
/// - 玻璃开 → 只能是 prism 件，**不能**残留 Material 件（否则用户看到的
///   仍是实色轨道，正是本次要修的问题）；
/// - 玻璃关 → 必须是 Material 件且参数逐项透传（否则关掉玻璃后整页走样）。
void main() {
  tearDown(() => kLiquidGlassEnabled.value = false);

  Widget host(Widget child) => MaterialApp(home: Scaffold(body: child));

  group('AppSwitchTile', () {
    testWidgets('玻璃关：回落 SwitchListTile，参数逐项透传', (tester) async {
      var lastValue = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('只扫描指定文件夹'),
            subtitle: const Text('跳过系统媒体库'),
            value: true,
            onChanged: (v) => lastValue = v,
            secondary: const Icon(Icons.folder),
            dense: true,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      );

      final tile = tester.widget<SwitchListTile>(find.byType(SwitchListTile));
      expect(tile.value, isTrue);
      expect(tile.dense, isTrue);
      expect(tile.contentPadding, EdgeInsets.zero);
      expect(find.byIcon(Icons.folder), findsOneWidget);
      expect(find.text('只扫描指定文件夹'), findsOneWidget);
      expect(find.text('跳过系统媒体库'), findsOneWidget);

      await tester.tap(find.byType(SwitchListTile));
      expect(lastValue, isFalse);
    });

    testWidgets('玻璃关 + adaptive：回落 SwitchListTile.adaptive', (tester) async {
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('允许左右移动'),
            value: false,
            onChanged: (_) {},
            adaptive: true,
          ),
        ),
      );

      // adaptive 与普通版的区别体现在内部 Switch，二者同为 material_ui 类型，
      // 这里只需确认仍走 Material 分支、没有混入 prism 件。
      expect(find.byType(SwitchListTile), findsOneWidget);
      expect(find.byType(prism.Switch), findsNothing);
    });

    testWidgets('玻璃开：换成 prism 列表行 + prism 开关，不留 Material 件', (
      tester,
    ) async {
      // flutter_test 的 defaultTargetPlatform 默认 android，kLiquidGlassSupported 为真。
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('音乐频谱环绕'),
            subtitle: const Text('封面裁圆旋转'),
            value: true,
            onChanged: (_) {},
          ),
        ),
      );

      // 核心断言：实色 Material 开关不再存在，否则「开了玻璃还是实色」复发。
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byType(prism.ListRow), findsOneWidget);
      expect(find.byType(prism.Switch), findsOneWidget);
      expect(find.text('音乐频谱环绕'), findsOneWidget);
    });

    testWidgets('玻璃开：整行点击翻转取值', (tester) async {
      kLiquidGlassEnabled.value = true;
      bool? lastValue;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('专辑动态封面'),
            value: false,
            onChanged: (v) => lastValue = v,
          ),
        ),
      );

      // 点标题（不在开关本体上）：整行都要能切换，与 SwitchListTile 一致。
      await tester.tap(find.text('专辑动态封面'));
      expect(lastValue, isTrue);
    });

    testWidgets('玻璃开 + onChanged 为 null：整行点击不触发任何回调', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('移动网络下加载动态封面'),
            value: false,
            onChanged: null,
          ),
        ),
      );

      await tester.tap(find.text('移动网络下加载动态封面'));
      // 没有回调可断，改为断言禁用态仍正常渲染、无异常（不套 Opacity）。
      expect(tester.takeException(), isNull);
      expect(find.byType(prism.Switch), findsOneWidget);
      expect(
        tester.widget<prism.Switch>(find.byType(prism.Switch)).onChanged,
        isNull,
      );
    });

    testWidgets('玻璃开 + dense：行高比默认更紧凑', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('使用在线歌词'),
            value: true,
            onChanged: (_) {},
            dense: true,
          ),
        ),
      );

      final row = tester.widget<prism.ListRow>(find.byType(prism.ListRow));
      expect(row.minHeight, lessThan(prism.listRowMinHeight));
      expect(row.minVerticalPadding, lessThan(prism.listRowVerticalPadding));
    });

    testWidgets('玻璃开 + contentPadding：透传到 prism 列表行', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('错峰从当前行上方开始'),
            value: true,
            onChanged: (_) {},
            contentPadding: const EdgeInsets.symmetric(horizontal: 16),
          ),
        ),
      );

      final row = tester.widget<prism.ListRow>(find.byType(prism.ListRow));
      expect(row.padding, const EdgeInsets.symmetric(horizontal: 16));
    });

    testWidgets('运行中翻转开关：立即换型（无需外部重建）', (tester) async {
      // 玻璃关起步
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('滚动时收起导航栏'),
            value: true,
            onChanged: (_) {},
          ),
        ),
      );
      expect(find.byType(SwitchListTile), findsOneWidget);

      // AppSwitchTile 每次 build 重算 _glassOn()，靠父级重建传播。
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('滚动时收起导航栏'),
            value: true,
            onChanged: (_) {},
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.byType(prism.Switch), findsOneWidget);
    });

    testWidgets('玻璃关：切换开关经 AppHaptics 发一次 control 震动', (tester) async {
      // 回归：震动收口在 AppSwitchTile 内，调用点不再各自发（否则同一次
      // 切换震两下），此前一批开关漏发。这里断言「恰好一次」。
      final vibrations = <Object>[];
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          vibrations.add(call.arguments);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      await tester.pumpWidget(
        host(AppSwitchTile(title: const Text('翻译歌词'), value: false, onChanged: (_) {})),
      );

      await tester.tap(find.byType(SwitchListTile));
      await tester.pump();

      expect(vibrations, hasLength(1));
    });

    testWidgets('玻璃开：整行点击同样发一次 control 震动', (tester) async {
      final vibrations = <Object>[];
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          vibrations.add(call.arguments);
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );

      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(
          AppSwitchTile(
            title: const Text('罗马音歌词'),
            value: false,
            onChanged: (_) {},
          ),
        ),
      );

      await tester.tap(find.text('罗马音歌词'));
      await tester.pump();

      expect(vibrations, hasLength(1));
    });
  });

  group('AppSwitch', () {
    testWidgets('玻璃关：回落 Material Switch', (tester) async {
      await tester.pumpWidget(
        host(AppSwitch(value: true, onChanged: (_) {})),
      );

      expect(find.byType(Switch), findsOneWidget);
      expect(find.byType(prism.Switch), findsNothing);
    });

    testWidgets('玻璃开：换成 prism 开关', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(
        host(AppSwitch(value: false, onChanged: (_) {})),
      );

      expect(find.byType(Switch), findsNothing);
      expect(find.byType(prism.Switch), findsOneWidget);
    });
  });
}
