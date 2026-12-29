import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/flowing_background_style.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('FlowingBackgroundStyle 编解码', () {
    test('未知 / 损坏值一律回退 classic（默认）', () {
      expect(flowingBackgroundStyleFromName(null),
          FlowingBackgroundStyle.classic);
      expect(flowingBackgroundStyleFromName(''),
          FlowingBackgroundStyle.classic);
      expect(flowingBackgroundStyleFromName('classic'),
          FlowingBackgroundStyle.classic);
      expect(flowingBackgroundStyleFromName('pear'),
          FlowingBackgroundStyle.classic);
      expect(flowingBackgroundStyleFromName('PearMesh'),
          FlowingBackgroundStyle.classic);
      expect(flowingBackgroundStyleFromName('pearMesh'),
          FlowingBackgroundStyle.pearMesh);
    });

    test('toName 与枚举 name 一致', () {
      expect(flowingBackgroundStyleToName(FlowingBackgroundStyle.classic),
          'classic');
      expect(flowingBackgroundStyleToName(FlowingBackgroundStyle.pearMesh),
          'pearMesh');
    });

    test('设置页下拉标签', () {
      expect(flowingBackgroundStyleLabel(FlowingBackgroundStyle.classic),
          '经典流光');
      expect(flowingBackgroundStyleLabel(FlowingBackgroundStyle.pearMesh),
          contains('梨形网格'));
    });
  });

  group('LyricPreferences.flowingBackgroundStyle', () {
    const key = 'lyric_flowing_background_style';

    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
    });

    tearDown(() async {
      await LyricPreferences.instance.reset();
    });

    test('默认 classic', () {
      expect(LyricPreferences.instance.flowingBackgroundStyle,
          FlowingBackgroundStyle.classic);
    });

    test('setter 生效并持久化到 lyric_flowing_background_style', () async {
      await LyricPreferences.instance
          .setFlowingBackgroundStyle(FlowingBackgroundStyle.pearMesh);
      expect(LyricPreferences.instance.flowingBackgroundStyle,
          FlowingBackgroundStyle.pearMesh);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(key), 'pearMesh');
    });

    test('梨形网格模糊默认 2.5，范围 0.5~4.0', () {
      expect(LyricPreferences.instance.pearMeshBlurScale, 2.5);
      expect(kPearMeshDefaultBlurScale, 2.5);
      expect(kPearMeshMinBlurScale, 0.5);
      expect(kPearMeshMaxBlurScale, 4.0);
    });

    test('梨形网格模糊 setter 钳位、持久化，reset 回到默认且 key 被移除', () async {
      const blurKey = 'lyric_pear_mesh_blur_scale';
      final prefs = await SharedPreferences.getInstance();

      await LyricPreferences.instance.setPearMeshBlurScale(3.25);
      expect(LyricPreferences.instance.pearMeshBlurScale, 3.25);
      expect(prefs.getDouble(blurKey), 3.25);

      await LyricPreferences.instance.setPearMeshBlurScale(99);
      expect(LyricPreferences.instance.pearMeshBlurScale, kPearMeshMaxBlurScale);
      expect(prefs.getDouble(blurKey), kPearMeshMaxBlurScale);

      await LyricPreferences.instance.setPearMeshBlurScale(-1);
      expect(LyricPreferences.instance.pearMeshBlurScale, kPearMeshMinBlurScale);

      await LyricPreferences.instance.setPearMeshBlurScale(double.nan);
      expect(LyricPreferences.instance.pearMeshBlurScale,
          kPearMeshDefaultBlurScale);

      await LyricPreferences.instance.reset();
      expect(LyricPreferences.instance.pearMeshBlurScale,
          kPearMeshDefaultBlurScale);
      expect(prefs.getDouble(blurKey), isNull);
    });

    test('reset 回到 classic 且 key 被移除', () async {
      await LyricPreferences.instance
          .setFlowingBackgroundStyle(FlowingBackgroundStyle.pearMesh);

      await LyricPreferences.instance.reset();

      expect(LyricPreferences.instance.flowingBackgroundStyle,
          FlowingBackgroundStyle.classic);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(key), isNull);
    });
  });
}