import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/pear_mesh_background_uniforms.dart';
import 'package:md3music/widgets/pear_mesh_presets.dart';

void main() {
  group('pinch / pulse 标量', () {
    test('pinchMix：t=2.5s → 0，t=7.5s → 1，t=0 → 0.5，周期 10s', () {
      expect(pearPinchMix(2.5), closeTo(0.0, 1e-9));
      expect(pearPinchMix(7.5), closeTo(1.0, 1e-9));
      expect(pearPinchMix(0.0), closeTo(0.5, 1e-9));
      expect(pearPinchMix(10.0), closeTo(pearPinchMix(0.0), 1e-9));
      // 两侧对称（围绕谷底/峰值）
      expect(pearPinchMix(3.5), closeTo(pearPinchMix(1.5), 1e-6));
      // 始终在 [0,1]
      for (final t in <double>[-13.0, 0.7, 1.2, 4.9, 6.0, 9.99, 123.4]) {
        expect(pearPinchMix(t), inInclusiveRange(0.0, 1.0));
      }
      expect(pearPinchMix(double.nan), closeTo(0.5, 1e-9));
    });

    test('pulseScale：无数据基线 1.0，满包络 1 + 0.33，越界/NaN 兜底', () {
      expect(pearPulseScale(1.0), closeTo(1.0, 1e-12));
      expect(pearPulseScale(0.5), closeTo(1.0, 1e-12));
      expect(pearPulseScale(1.25), closeTo(1.0 + 0.33 * 0.25, 1e-12));
      expect(pearPulseScale(1.5), closeTo(1.33, 1e-12));
      expect(pearPulseScale(99.0), closeTo(1.33, 1e-12));
      expect(pearPulseScale(double.nan), closeTo(1.0, 1e-12));
    });
  });

  group('viewScale / 实例仿射变换（rotation.vert 对齐）', () {
    test('viewScale：竖屏 (1/aspect,1)，横屏 (1,aspect)', () {
      expect(pearViewScale(const ui.Size(300, 600)), const ui.Offset(2, 1));
      expect(pearViewScale(const ui.Size(600, 300)), const ui.Offset(1, 2));
      expect(pearViewScale(const ui.Size(400, 400)), const ui.Offset(1, 1));
      expect(pearViewScale(const ui.Size(0, 0)), const ui.Offset(1, 1));
    });

    test('t=0：实例 0（缩放 1.4，无平移），实例 1（0.7，平移 -0.25/0.15）', () {
      const size = ui.Size(300, 600);
      final i0 = pearInstanceTransform(
          instance: 0, timeSeconds: 0, size: size, pulseScale: 1.0);
      expect(i0.l00, closeTo(2.8, 1e-12)); // 1.4 * viewScale.x(2)
      expect(i0.l01, closeTo(0, 1e-12));
      expect(i0.l10, closeTo(0, 1e-12));
      expect(i0.l11, closeTo(1.4, 1e-12));
      expect(i0.tx, closeTo(0, 1e-12));
      expect(i0.ty, closeTo(0, 1e-12));

      final i1 = pearInstanceTransform(
          instance: 1, timeSeconds: 0, size: size, pulseScale: 1.0);
      expect(i1.l00, closeTo(1.4, 1e-12)); // 0.7 * 2
      expect(i1.l11, closeTo(0.7, 1e-12));
      expect(i1.tx, closeTo(-0.5, 1e-12)); // -0.25 * 2
      expect(i1.ty, closeTo(0.15, 1e-12));
    });

    test('t=30s：实例 0 旋转 90°（周期 120s）', () {
      final t = pearInstanceTransform(
        instance: 0,
        timeSeconds: 30,
        size: const ui.Size(300, 600),
        pulseScale: 1.0,
      );
      expect(t.l00, closeTo(0, 1e-9));
      expect(t.l01, closeTo(-2.8, 1e-9));
      expect(t.l10, closeTo(1.4, 1e-9));
      expect(t.l11, closeTo(0, 1e-9));
      final p = t.transformNdc(const ui.Offset(1, 0));
      expect(p.dx, closeTo(0, 1e-9));
      expect(p.dy, closeTo(1.4, 1e-9));
    });

    test('pulseScale 整体缩放线性部分与平移（position *= uImageScales.x）', () {
      final t = pearInstanceTransform(
        instance: 1,
        timeSeconds: 0,
        size: const ui.Size(300, 600),
        pulseScale: 1.33,
      );
      expect(t.l00, closeTo(1.4 * 1.33, 1e-12));
      expect(t.l11, closeTo(0.7 * 1.33, 1e-12));
      expect(t.tx, closeTo(-0.5 * 1.33, 1e-12));
      expect(t.ty, closeTo(0.15 * 1.33, 1e-12));
    });

    test('实例 2 额外叠父级旋转（周期 120s）', () {
      // t=30s：父角 = π/2；实例 2 自身角 = 2π*30/90 = 2π/3
      const size = ui.Size(300, 600);
      final t = pearInstanceTransform(
        instance: 2,
        timeSeconds: 30,
        size: size,
        pulseScale: 1.0,
      );
      // 与手工两步合成对照：R(parent) · (diag(viewScale) · (R(angle)·0.7·p + trans))
      const angle = 2 * math.pi * 30 / 90;
      const parent = math.pi / 2;
      final c = math.cos(angle), s = math.sin(angle);
      // L1 = diag(2,1) * R(angle) * 0.7
      final l100 = c * 0.7 * 2;
      final l101 = -s * 0.7 * 2;
      final l110 = s * 0.7 * 1;
      final l111 = c * 0.7 * 1;
      final t1x = 0.7 * 2;
      final t1y = 0.7 * 1;
      // R(parent)
      final pc = math.cos(parent), ps = math.sin(parent);
      final l00 = pc * l100 - ps * l110;
      final l01 = pc * l101 - ps * l111;
      final l10 = ps * l100 + pc * l110;
      final l11 = ps * l101 + pc * l111;
      final tx = pc * t1x - ps * t1y;
      final ty = ps * t1x + pc * t1y;
      expect(t.l00, closeTo(l00, 1e-9));
      expect(t.l01, closeTo(l01, 1e-9));
      expect(t.l10, closeTo(l10, 1e-9));
      expect(t.l11, closeTo(l11, 1e-9));
      expect(t.tx, closeTo(tx, 1e-9));
      expect(t.ty, closeTo(ty, 1e-9));
      // 原点：translation=(0.7,0.7) 经 viewScale=(2,1) 再转父角 π/2 → (-0.7, 1.4)
      final origin = t.transformNdc(ui.Offset.zero);
      expect(origin.dx, closeTo(-0.7, 1e-9));
      expect(origin.dy, closeTo(1.4, 1e-9));
    });
  });

  group('封面裁切', () {
    test('方图在竖屏 / 横屏下按 cover 居中裁切', () {
      const image = ui.Size(500, 500);
      expect(
        pearCoverSourceRect(image, const ui.Size(300, 600)),
        const ui.Rect.fromLTWH(125, 0, 250, 500),
      );
      expect(
        pearCoverSourceRect(image, const ui.Size(600, 300)),
        const ui.Rect.fromLTWH(0, 125, 500, 250),
      );
      expect(
        pearCoverSourceRect(image, const ui.Size(500, 500)),
        const ui.Rect.fromLTWH(0, 0, 500, 500),
      );
    });
  });

  group('uniform 打包与脏检查', () {
    test('9 个 float 的布局与写入值', () {
      final out = Float32List(PearMeshUniforms.uniformFloatCount);
      final state = PearMeshUniformState();
      writePearMeshUniforms(
        out,
        size: const ui.Size(300, 600),
        timeSeconds: 12.5,
        landscape: false,
        scrimAlpha: 0.15,
        state: state,
      );
      expect(PearMeshUniforms.uniformFloatCount, 9);
      expect(out[PearMeshUniforms.sizeX], 300);
      expect(out[PearMeshUniforms.sizeY], 600);
      expect(out[PearMeshUniforms.time], 12.5);
      expect(out[PearMeshUniforms.scrimAlpha], closeTo(0.15, 1e-6));
      expect(out[PearMeshUniforms.fieldScale], closeTo(pearFieldDeltaMax, 1e-6));
      expect(out[PearMeshUniforms.texScaleX], 1.0);
      expect(out[PearMeshUniforms.texScaleY], 1.0);
      expect(out[PearMeshUniforms.texOffsetX], 0.0);
      expect(out[PearMeshUniforms.texOffsetY], 0.0);
      expect(state.dirtyCount, 9);
      expect(state.flush(null), 9);
    });

    test('同值重写 0 脏项；横屏切换只改 4 个纹理变换项', () {
      final out = Float32List(PearMeshUniforms.uniformFloatCount);
      final state = PearMeshUniformState();
      writePearMeshUniforms(
        out,
        size: const ui.Size(300, 600),
        timeSeconds: 1.0,
        landscape: false,
        scrimAlpha: 0.15,
        state: state,
      );
      expect(state.flush(null), 9);

      writePearMeshUniforms(
        out,
        size: const ui.Size(300, 600),
        timeSeconds: 1.0,
        landscape: false,
        scrimAlpha: 0.15,
        state: state,
      );
      expect(state.dirtyCount, 0);
      expect(state.flush(null), 0);

      writePearMeshUniforms(
        out,
        size: const ui.Size(600, 300),
        timeSeconds: 1.0,
        landscape: true,
        scrimAlpha: 0.15,
        state: state,
      );
      // size(2) + texScale(2) + texOffset(2) = 6 个脏项
      expect(state.dirtyCount, 6);
      expect(state.flush(null), 6);
      expect(out[PearMeshUniforms.texScaleX], closeTo(pearLandscapeTexScale, 1e-6));
      expect(out[PearMeshUniforms.texScaleY], closeTo(pearLandscapeTexScale, 1e-6));
      expect(out[PearMeshUniforms.texOffsetX], closeTo(pearLandscapeTexOffset, 1e-6));
      expect(out[PearMeshUniforms.texOffsetY], closeTo(pearLandscapeTexOffset, 1e-6));
    });

    test('非有限输入兜底（NaN/0 不污染 uniform 表）', () {
      final out = Float32List(PearMeshUniforms.uniformFloatCount);
      final state = PearMeshUniformState();
      writePearMeshUniforms(
        out,
        size: const ui.Size(double.nan, 0),
        timeSeconds: double.nan,
        landscape: false,
        scrimAlpha: double.nan,
        state: state,
      );
      expect(out[PearMeshUniforms.sizeX], 1.0);
      expect(out[PearMeshUniforms.sizeY], 1.0);
      expect(out[PearMeshUniforms.time], 0.0);
      expect(out[PearMeshUniforms.scrimAlpha], 0.0);
      expect(out[PearMeshUniforms.fieldScale], closeTo(pearFieldDeltaMax, 1e-6));
    });
  });
}