import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/pear_mesh_field.dart';
import 'package:md3music/widgets/pear_mesh_presets.dart';

/// 梨形网格位移场：Catmull-Clark 细分（上游 PearMeshMesh.kt 逐值移植）、
/// 三角插值取样、RGBA8 位移场编码/解码。
void main() {
  test('细分 3 次后的网格边长：竖屏 41×41、横屏 65×65', () {
    final portrait = pearSubdividedGrid(
      controlPoints: pearPortraitPresets[0].from,
      gridSize: 6,
    );
    expect(portrait.length, 41);
    expect(portrait[0].length, 41);

    final landscape = pearSubdividedGrid(
      controlPoints: pearLandscapePresets[0].to,
      gridSize: 9,
    );
    expect(landscape.length, 65);
    expect(landscape[0].length, 65);
  });

  test('恒等网格细分后仍是恒等网格（细分规则对线性场精确）', () {
    final subdivided = pearSubdividedGrid(
      controlPoints: pearIdentityGrid(6),
      gridSize: 6,
    );
    for (var row = 0; row < subdivided.length; row++) {
      for (var col = 0; col < subdivided[row].length; col++) {
        expect(subdivided[row][col].dx, closeTo(col / 40.0, 1e-6));
        expect(subdivided[row][col].dy, closeTo(row / 40.0, 1e-6));
      }
    }
  });

  test('角点保持不动（边界角点不过平均）', () {
    final preset = pearPortraitPresets[0];
    final grid = pearSubdividedGrid(
      controlPoints: preset.from,
      gridSize: preset.gridSize,
    );
    expect(grid[0][0], preset.from[0]);
    expect(grid[0][40], preset.from[5]);
    expect(grid[40][0], preset.from[30]);
    expect(grid[40][40], preset.from[35]);
  });

  test('三角插值：恒等网格上取样等于 (u,v)', () {
    final grid = pearSubdividedGrid(
      controlPoints: pearIdentityGrid(6),
      gridSize: 6,
    );
    for (final (u, v) in <(double, double)>[
      (0.0, 0.0),
      (0.1, 0.9),
      (0.5, 0.5),
      (0.33, 0.77),
      (0.77, 0.33),
      (1.0, 1.0),
    ]) {
      final p = pearSampleSubdividedGrid(grid, u, v);
      expect(p.dx, closeTo(u, 1e-6));
      expect(p.dy, closeTo(v, 1e-6));
    }
  });

  test('三角插值：沿对角线两侧分别按对应三角插值', () {
    // 2×2 网格四个角构造一个非双线性场，验证对角线切分方向与上游一致。
    const grid = <List<ui.Offset>>[
      <ui.Offset>[ui.Offset(0, 0), ui.Offset(2, 0)],
      <ui.Offset>[ui.Offset(0, 2), ui.Offset(4, 4)],
    ];
    // fy >= fx 走三角 (0,0)(0,1)(1,1)：a=0.2,b=0.6 → 0.4*P00 + 0.4*P01 + 0.2*P11
    final above = pearSampleSubdividedGrid(grid, 0.2, 0.6);
    expect(above.dx, closeTo(0.4 * 0 + 0.4 * 0 + 0.2 * 4, 1e-6));
    expect(above.dy, closeTo(0.4 * 0 + 0.4 * 2 + 0.2 * 4, 1e-6));
    // fx > fy 走三角 (1,1)(1,0)(0,0)：a=0.6,b=0.2 → 0.4*P00 + 0.4*P10 + 0.2*P11
    final below = pearSampleSubdividedGrid(grid, 0.6, 0.2);
    expect(below.dx, closeTo(0.4 * 0 + 0.4 * 2 + 0.2 * 4, 1e-6));
    expect(below.dy, closeTo(0.4 * 0 + 0.4 * 0 + 0.2 * 4, 1e-6));
  });

  test('编码/解码互逆且覆盖范围不超过 pearFieldDeltaMax', () {
    for (final d in <double>[
      -pearFieldDeltaMax,
      -0.31025,
      -0.1,
      0.0,
      0.1234,
      0.31025,
      pearFieldDeltaMax,
    ]) {
      final byte = pearEncodeFieldComponent(d, pearFieldDeltaMax);
      expect(byte, inInclusiveRange(0, 255));
      expect(
        pearDecodeFieldComponent(byte, pearFieldDeltaMax),
        closeTo(d, pearFieldDeltaMax / 255.0),
      );
    }
    // 越界输入被钳位
    expect(pearEncodeFieldComponent(99.0, pearFieldDeltaMax), 255);
    expect(pearEncodeFieldComponent(-99.0, pearFieldDeltaMax), 0);
  });

  test('位移场像素与细分网格取样一致（竖屏 from 非恒等 + 横屏 from 恒等）', () {
    void check(PearMeshPreset preset, int size) {
      final pixels = buildPearFieldPixels(preset, size: size);
      expect(pixels.length, size * size * 4);
      final fromGrid = pearSubdividedGrid(
        controlPoints: preset.from,
        gridSize: preset.gridSize,
      );
      final toGrid = pearSubdividedGrid(
        controlPoints: preset.to,
        gridSize: preset.gridSize,
      );
      const tolerance = 0.004;
      for (final (i, j) in <(int, int)>[
        (0, 0),
        (size ~/ 3, size ~/ 4),
        (size ~/ 2, size ~/ 2),
        (size - 1, size - 1),
      ]) {
        final u = (i + 0.5) / size;
        final v = (j + 0.5) / size;
        final identity = ui.Offset(u, v);
        final expectedFrom = pearSampleSubdividedGrid(fromGrid, u, v) - identity;
        final expectedTo = pearSampleSubdividedGrid(toGrid, u, v) - identity;
        final offset = (j * size + i) * 4;
        expect(
          pearDecodeFieldComponent(pixels[offset], pearFieldDeltaMax),
          closeTo(expectedFrom.dx, tolerance),
        );
        expect(
          pearDecodeFieldComponent(pixels[offset + 1], pearFieldDeltaMax),
          closeTo(expectedFrom.dy, tolerance),
        );
        expect(
          pearDecodeFieldComponent(pixels[offset + 2], pearFieldDeltaMax),
          closeTo(expectedTo.dx, tolerance),
        );
        expect(
          pearDecodeFieldComponent(pixels[offset + 3], pearFieldDeltaMax),
          closeTo(expectedTo.dy, tolerance),
        );
      }
    }

    check(pearPortraitPresets[pearPortraitDefaultPreset], 16);
    check(pearLandscapePresets[pearLandscapeDefaultPreset], 16);
  });

  test('字段像素为 Uint8List 且非全零（有效编码）', () {
    final pixels = buildPearFieldPixels(pearPortraitPresets[0]);
    expect(pixels, isA<Uint8List>());
    expect(pixels.length, kPearFieldSize * kPearFieldSize * 4);
    expect(pixels.any((b) => b != 0), isTrue);
  });
}