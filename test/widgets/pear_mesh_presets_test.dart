import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/pear_mesh_presets.dart';

/// 梨形网格预设表（上游 PearMeshPresets.kt 逐值移植）的数值约束。
///
/// 数值漂移会直接改变网格形变观感，用上游抽样值 + 边界约束锁住。
void main() {
  test('预设数量 / 网格尺寸 / 默认下标对齐上游', () {
    expect(pearPortraitPresetCount, 4);
    expect(pearLandscapePresetCount, 5);
    expect(pearPortraitDefaultPreset, 2);
    expect(pearLandscapeDefaultPreset, 4);
    expect(pearPortraitPresets.length, pearPortraitPresetCount);
    expect(pearLandscapePresets.length, pearLandscapePresetCount);

    for (final preset in pearPortraitPresets) {
      expect(preset.gridSize, 6);
      expect(preset.from.length, 36);
      expect(preset.to.length, 36);
    }
    for (final preset in pearLandscapePresets) {
      expect(preset.gridSize, 9);
      expect(preset.from.length, 81);
      expect(preset.to.length, 81);
      // 上游 landscape 的 from 恒为恒等网格
      final identity = pearIdentityGrid(9);
      for (var i = 0; i < 81; i++) {
        expect(preset.from[i], identity[i]);
      }
    }
  });

  test('控制点均为有限数，且相对恒等网格的位移不超过编码范围 pearFieldDeltaMax', () {
    var observedMax = 0.0;
    void check(List<Offset> points, int gridSize) {
      for (var i = 0; i < points.length; i++) {
        final p = points[i];
        expect(p.dx.isFinite && p.dy.isFinite, isTrue);
        final idX = (i % gridSize) / (gridSize - 1);
        final idY = (i ~/ gridSize) / (gridSize - 1);
        observedMax = [
          observedMax,
          (p.dx - idX).abs(),
          (p.dy - idY).abs(),
        ].reduce((a, b) => a > b ? a : b);
      }
    }

    for (final preset in [...pearPortraitPresets, ...pearLandscapePresets]) {
      check(preset.from, preset.gridSize);
      check(preset.to, preset.gridSize);
    }
    // 上游全预设实测最大位移分量 0.6205 → 编码范围取 0.63
    expect(observedMax, closeTo(0.6205, 1e-9));
    expect(observedMax, lessThanOrEqualTo(pearFieldDeltaMax));
    expect(pearFieldDeltaMax, 0.63);
  });

  test('上游抽样值锁定', () {
    // preset0From[7]（上游明确越界的控制点）
    expect(pearPortraitPresets[0].from[7], const Offset(-0.0933, 0.4));
    // preset0To[10]
    expect(pearPortraitPresets[0].to[10], const Offset(0.8587, 0.2234));
    // landscapePreset4To 最后一个点
    expect(pearLandscapePresets[4].to[80], const Offset(1.1548, 1.3228));
  });

  test('恒等网格生成器', () {
    final g = pearIdentityGrid(6);
    expect(g.length, 36);
    expect(g[0], Offset.zero);
    expect(g[7], const Offset(0.2, 0.2));
    expect(g[35], const Offset(1.0, 1.0));
  });
}