import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/services/player_frame_driver.dart';
import 'package:md3music/widgets/flowing_background.dart';
import 'package:md3music/widgets/flowing_background_style.dart';
import 'package:md3music/widgets/flowing_gradient_painter.dart';
import 'package:md3music/widgets/pear_mesh_field.dart';
import 'package:md3music/widgets/pear_mesh_presets.dart';

/// 梨形网格样式（`FlowingBackgroundStyle.pearMesh`）的驱动契约与多级回退：
///
/// - 与经典流光共用同一套共享节拍四闸（暂停 / TickerMode / 销毁 不占帧源）；
/// - shader 不可用按 asset 分桶：梨形失败不污染经典，经典失败仍回退径向光斑；
/// - 任意资源缺失都不抛异常。
void main() {
  Widget host(Widget child, {bool tickerEnabled = true, Size size = const Size(300, 600)}) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: TickerMode(
            enabled: tickerEnabled,
            child: SizedBox(width: size.width, height: size.height, child: child),
          ),
        ),
      ),
    );
  }

  Widget pear({bool isPlaying = true, String? artworkUrl}) => host(
        FlowingBackground(
          artworkUrl: artworkUrl,
          isPlaying: isPlaying,
          style: FlowingBackgroundStyle.pearMesh,
        ),
      );

  bool hasFallbackPainter(WidgetTester tester) => tester
      .widgetList<CustomPaint>(find.byType(CustomPaint))
      .any((widget) => widget.painter is FlowingGradientPainter);

  setUp(() {
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
    FlowingBackground.debugResetShaderState();
    // 测试环境不做真实图像解码：让位移场按「生成失败」走（不缓存、不依赖引擎）。
    PearMeshFieldCache.instance.debugDecoder =
        (PearMeshPreset preset) async => throw StateError('test: no field image');
  });

  tearDown(() {
    FlowingBackground.debugResetShaderState();
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
  });

  group('梨形样式驱动契约（与经典一致的四闸）', () {
    testWidgets('暂停不挂共享节拍；播放过 400ms 挂上；移出树解绑', (tester) async {
      FlowingBackground.debugProgramLoader =
          (String assetName) => Future<ui.FragmentProgram>.error(StateError('test'));

      await tester.pumpWidget(pear(isPlaying: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(PlayerFrameDriver.instance.hasListeners, isFalse,
          reason: '暂停态梨形背景不得占用共享节拍');

      // 移出后重建一个全新 State（入场延迟重新计时）验证 400ms 闸门
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(pear(isPlaying: true));
      await tester.pump();
      expect(PlayerFrameDriver.instance.hasListeners, isFalse,
          reason: '400ms 入场延迟内不得开跑');
      await tester.pump(const Duration(milliseconds: 500));
      expect(PlayerFrameDriver.instance.hasListeners, isTrue,
          reason: '播放中过完入场延迟必须挂上共享节拍');

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(PlayerFrameDriver.instance.hasListeners, isFalse,
          reason: '移出树必须解绑');
    });

    testWidgets('TickerMode 关闭（被不透明路由覆盖）时解绑，恢复后重挂', (tester) async {
      FlowingBackground.debugProgramLoader =
          (String assetName) => Future<ui.FragmentProgram>.error(StateError('test'));

      await tester.pumpWidget(pear());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(PlayerFrameDriver.instance.hasListeners, isTrue);

      await tester.pumpWidget(host(
        FlowingBackground(
          artworkUrl: null,
          isPlaying: true,
          style: FlowingBackgroundStyle.pearMesh,
        ),
        tickerEnabled: false,
      ));
      await tester.pump();
      expect(PlayerFrameDriver.instance.hasListeners, isFalse,
          reason: '不可见时必须停帧');

      await tester.pumpWidget(pear());
      await tester.pump();
      expect(PlayerFrameDriver.instance.hasListeners, isTrue,
          reason: '重新可见后恢复驱动');

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('多级回退与按 asset 分桶', () {
    testWidgets('梨形 + 经典 shader 都失败：不抛异常，回退径向光斑', (tester) async {
      FlowingBackground.debugProgramLoader =
          (String assetName) => Future<ui.FragmentProgram>.error(StateError('test'));

      await tester.pumpWidget(pear(artworkUrl: 'cover://a'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(tester.takeException(), isNull);
      expect(FlowingBackground.debugPearShaderUnavailable, isTrue);
      expect(FlowingBackground.debugShaderUnavailable, isTrue);
      expect(hasFallbackPainter(tester), isTrue,
          reason: '两套 shader 都不可用时应回退径向光斑 painter');

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('经典样式不会尝试加载梨形 shader，也不污染梨形不可用标记', (tester) async {
      final attempts = <String>[];
      FlowingBackground.debugProgramLoader = (String assetName) {
        attempts.add(assetName);
        return Future<ui.FragmentProgram>.error(StateError('test'));
      };

      await tester.pumpWidget(host(const FlowingBackground(
        artworkUrl: null,
        isPlaying: false,
      )));
      await tester.pump();
      await tester.pump();

      expect(attempts, equals(<String>[FlowingBackground.shaderAsset]));
      expect(FlowingBackground.debugPearShaderUnavailable, isFalse);
      expect(FlowingBackground.debugShaderUnavailable, isTrue);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('梨形已判定不可用：不再尝试梨形 asset，经典仍会尝试加载', (tester) async {
      FlowingBackground.debugMarkPearShaderUnavailable();
      final attempts = <String>[];
      FlowingBackground.debugProgramLoader = (String assetName) {
        attempts.add(assetName);
        return Future<ui.FragmentProgram>.error(StateError('test'));
      };

      await tester.pumpWidget(pear(artworkUrl: null));
      await tester.pump();
      await tester.pump();

      expect(attempts, equals(<String>[FlowingBackground.shaderAsset]));
      expect(FlowingBackground.debugPearShaderUnavailable, isTrue);
      // 梨形不可用时走经典降级：经典自身加载失败后统一回退径向光斑
      expect(FlowingBackground.debugShaderUnavailable, isTrue);
      expect(tester.takeException(), isNull);
      expect(hasFallbackPainter(tester), isTrue);

      await tester.pumpWidget(const SizedBox());
    });
  });
}