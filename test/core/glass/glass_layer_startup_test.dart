import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';

void main() {
  testWidgets('启动前两帧不挂玻璃宿主，随后才挂载', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: GlassLayer(
          enabled: true,
          tier: GlassTier.standard,
          child: const Scaffold(body: Text('startup-content')),
        ),
      ),
    );
    expect(find.byType(prism.LiquidGlassHost), findsNothing);

    await tester.pump();
    expect(find.byType(prism.LiquidGlassHost), findsNothing);

    await tester.pump();
    expect(find.byType(prism.LiquidGlassHost), findsOneWidget);
  });

  testWidgets('Windows等待原生首帧与首屏信号，不等待全部区块结算', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(true);
      expect(kLiquidGlassEnabled.value, isFalse);
      // 首帧提交前 notifier 仍为 false，但待生效偏好必须为 true —— 冷启动的
      // 「玻璃强制开悬浮播放器」读的就是这个 getter（见 app.dart
      // _loadSecondaryPlayerEnabled / _loadSecondaryPlayerOnPrimary）。
      expect(kLiquidGlassEnabledOrPending, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ValueListenableBuilder<bool>(
            valueListenable: kLiquidGlassEnabled,
            builder: (context, enabled, _) => GlassLayer(
              enabled: enabled,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: const Scaffold(body: Text('startup-content')),
        ),
      );
      expect(find.byType(prism.LiquidGlassHost), findsNothing);

      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }
      expect(find.byType(prism.LiquidGlassHost), findsNothing);
      expect(kLiquidGlassEnabled.value, isFalse);

      final message = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('firstFrameCommitted'),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'md3music/startup',
        message,
        null,
      );
      await tester.pump();
      expect(kLiquidGlassEnabled.value, isFalse);
      expect(kLiquidGlassEnabledOrPending, isTrue);
      expect(find.byType(prism.LiquidGlassHost), findsNothing);

      markWindowsGlassFirstScreenReady();
      await tester.pump();
      expect(kLiquidGlassEnabled.value, isFalse);
      expect(kLiquidGlassEnabledOrPending, isTrue);
      expect(find.byType(prism.LiquidGlassHost), findsNothing);

      await tester.pump(const Duration(milliseconds: 750));
      expect(kLiquidGlassEnabled.value, isTrue);
      expect(kLiquidGlassEnabledOrPending, isTrue);
      expect(find.byType(prism.LiquidGlassHost), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });

  testWidgets('Windows内容先绘制时仍等待原生首帧提交', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(true);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => ValueListenableBuilder<bool>(
            valueListenable: kLiquidGlassEnabled,
            builder: (context, enabled, _) => GlassLayer(
              enabled: enabled,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: const Scaffold(body: Text('startup-content')),
        ),
      );

      markWindowsGlassFirstScreenReady();
      await tester.pump();
      expect(kLiquidGlassEnabled.value, isFalse);
      expect(kLiquidGlassEnabledOrPending, isTrue);
      expect(find.byType(prism.LiquidGlassHost), findsNothing);

      final message = const StandardMethodCodec().encodeMethodCall(
        const MethodCall('firstFrameCommitted'),
      );
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'md3music/startup',
        message,
        null,
      );
      await tester.pump();
      expect(kLiquidGlassEnabled.value, isFalse);
      await tester.pump(const Duration(milliseconds: 750));
      expect(kLiquidGlassEnabled.value, isTrue);
      expect(find.byType(prism.LiquidGlassHost), findsOneWidget);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });

  testWidgets('Windows首屏等待超时后由原生首帧信号放行', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(true);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 9));
      expect(kLiquidGlassEnabled.value, isFalse);

      markWindowsGlassStartupReady();
      await tester.pump();
      expect(kLiquidGlassEnabled.value, isFalse);
      await tester.pump(const Duration(milliseconds: 750));
      expect(kLiquidGlassEnabled.value, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });

  testWidgets('Windows持续有帧时推迟到空闲，10秒兜底启用', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(true);
      markWindowsGlassStartupReady();
      markWindowsGlassFirstScreenReady();
      for (var i = 0; i < 12; i++) {
        tester.binding.scheduleFrame();
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(kLiquidGlassEnabled.value, isFalse);
      await tester.pump(const Duration(seconds: 10));
      expect(kLiquidGlassEnabled.value, isTrue);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });

  testWidgets('Windows等待空闲期间手动关闭会取消自动启用', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(true);
      markWindowsGlassStartupReady();
      markWindowsGlassFirstScreenReady();
      setLiquidGlassEnabled(false);
      await tester.pump(const Duration(seconds: 11));
      expect(kLiquidGlassEnabled.value, isFalse);
      expect(kLiquidGlassEnabledOrPending, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });

  testWidgets('首帧提交前暂停态：关闭玻璃时待生效偏好为 false', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    resetWindowsGlassStartupGateForTesting();
    try {
      setLiquidGlassEnabled(false);
      expect(kLiquidGlassEnabled.value, isFalse);
      expect(kLiquidGlassEnabledOrPending, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      resetWindowsGlassStartupGateForTesting();
    }
  });
}
