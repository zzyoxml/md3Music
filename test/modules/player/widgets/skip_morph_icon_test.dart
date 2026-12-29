// SkipMorphIcon 实心切歌动画测试（按参考视频逐帧实测数据）。
//
// 回归点：
// 1) 静止比例：竖条 36×196 高于三角 151×181，圆角约 13px，三角尖端嵌入竖条；
// 2) 视频动作机制：先整组收缩，竖条脱开向右弹出约 45.5px 并压扁到 150px，
//    再回位长高；三角回弹带轻微过冲；t=0 与 t=1 精确回到静止；
// 3) 上一首严格水平镜像；
// 4) 全程采样不越出 24×24 视箱，绘制器可无异常绘制且只在输入变化时重绘。
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/modules/player/widgets/skip_morph_icon.dart';

void main() {
  const double k = kSkipMorphDesignScale;

  SkipMorphPose rest(SkipMorphDirection direction) =>
      sampleSkipMorphPose(0, direction);

  group('静止几何（视频实测比例 → 24×24 视箱）', () {
    test('竖条 36×196、三角 151×181、圆角约 13px，竖条高于三角', () {
      final SkipMorphPose p = rest(SkipMorphDirection.next);

      expect(p.barWidth, closeTo(36 * k, 1e-9));
      expect(p.barHeight, closeTo(17.0, 1e-9));
      expect(p.barCenterX, closeTo((219.5 - 145.5) * k, 1e-9));
      expect(p.triangleLeft, closeTo((54 - 145.5) * k, 1e-9));
      expect(p.triangleWidth, closeTo(151 * k, 1e-9));
      expect(p.triangleHeight, closeTo(181 * k, 1e-9));
      expect(p.triangleCornerRadius, closeTo(13 * (181 / 178) * k, 1e-9));

      // 参考视频里竖条明显比三角高（196 vs 181），不是同高双块。
      expect(p.barHeight, greaterThan(p.triangleHeight));
      // 静止时三角尖端嵌入竖条左侧，读作一个贴合的整体图标。
      expect(p.triangleRight, greaterThan(p.barLeft));
    });

    test('t=0 与 t=1 精确回到同一静止姿态', () {
      for (final SkipMorphDirection direction in SkipMorphDirection.values) {
        expect(
          sampleSkipMorphPose(1.0, direction),
          sampleSkipMorphPose(0.0, direction),
        );
      }
    });

    test('进度越界被钳制到 0..1', () {
      for (final SkipMorphDirection direction in SkipMorphDirection.values) {
        expect(
          sampleSkipMorphPose(-1, direction),
          sampleSkipMorphPose(0, direction),
        );
        expect(
          sampleSkipMorphPose(2, direction),
          sampleSkipMorphPose(1, direction),
        );
      }
    });
  });

  group('视频关键相位', () {
    test('收缩段：三角右移缩小，竖条压扁', () {
      final SkipMorphPose p = sampleSkipMorphPose(
        6 / 38,
        SkipMorphDirection.next,
      );
      final SkipMorphPose r = rest(SkipMorphDirection.next);

      expect(p.triangleLeft, greaterThan(r.triangleLeft));
      expect(p.triangleWidth, lessThan(r.triangleWidth));
      expect(p.triangleHeight, lessThan(r.triangleHeight));
      expect(p.barHeight, lessThan(r.barHeight));
    });

    test('竖条弹出峰值：中心右移 45.5px，高度压到 150px（约 76%）', () {
      final SkipMorphPose r = rest(SkipMorphDirection.next);
      final SkipMorphPose peak = sampleSkipMorphPose(
        13 / 38,
        SkipMorphDirection.next,
      );

      expect(peak.barCenterX - r.barCenterX, closeTo(45.5 * k, 1e-6));
      expect(peak.barHeight, closeTo(151 * k, 1e-6));

      // 弹到最右附近时竖条压到最低 150px（原视频第 75~77 帧）。
      expect(
        sampleSkipMorphPose(10 / 38, SkipMorphDirection.next).barHeight,
        closeTo(150 * k, 1e-6),
      );
      expect(
        sampleSkipMorphPose(11 / 38, SkipMorphDirection.next).barHeight,
        closeTo(150 * k, 1e-6),
      );
      expect(
        sampleSkipMorphPose(12 / 38, SkipMorphDirection.next).barHeight,
        closeTo(150 * k, 1e-6),
      );
    });

    test('三角回弹带轻微过冲，随后落回静止尺寸', () {
      final SkipMorphPose r = rest(SkipMorphDirection.next);
      final SkipMorphPose p = sampleSkipMorphPose(
        23 / 38,
        SkipMorphDirection.next,
      );

      expect(p.triangleWidth, greaterThan(r.triangleWidth));
      expect(p.triangleHeight, greaterThan(r.triangleHeight));
      expect(
        sampleSkipMorphPose(1.0, SkipMorphDirection.next).triangleWidth,
        r.triangleWidth,
      );
    });

    test('全程 39 个采样点都在 24×24 视箱内且几何有效', () {
      for (final SkipMorphDirection direction in SkipMorphDirection.values) {
        for (int i = 0; i < 39; i++) {
          final SkipMorphPose p = sampleSkipMorphPose(i / 38, direction);
          expect(p.triangleLeft, greaterThan(-12));
          expect(p.triangleRight, lessThan(12));
          expect(p.barLeft, greaterThan(-12));
          expect(p.barRight, lessThan(12));
          expect(p.barHeight / 2, lessThan(12));
          expect(p.triangleHeight / 2, lessThan(12));
          expect(p.triangleCornerRadius, greaterThan(0));
          expect(
            p.triangleWidth - 2 * p.triangleCornerRadius,
            greaterThan(0),
          );
        }
      }
    });
  });

  group('上一首镜像', () {
    test('上一首三角尖端朝左并贴近左侧竖条，下一首朝右', () {
      final SkipMorphPose next = rest(SkipMorphDirection.next);
      final List<Offset> nextV = skipTriangleVertices(next);
      expect(next.pointsLeft, isFalse);
      // 底边在左、尖端在右，竖条位于三角右侧。
      expect(nextV[0].dx, lessThan(nextV[1].dx));
      expect(next.barCenterX, greaterThan(nextV[1].dx));

      final SkipMorphPose prev = rest(SkipMorphDirection.previous);
      final List<Offset> prevV = skipTriangleVertices(prev);
      expect(prev.pointsLeft, isTrue);
      // 底边在右、尖端在左，竖条位于三角左侧——不能只镜像位置不翻方向。
      expect(prevV[0].dx, greaterThan(prevV[1].dx));
      expect(prev.barCenterX, lessThan(prevV[1].dx));
      // 镜像后三角尖端同样嵌入竖条，保持贴合。
      expect(prev.triangleLeft, lessThan(prev.barRight));
    });

    test('所有时刻横向坐标严格 x→-x 镜像', () {
      const List<double> samples = <double>[
        0.0,
        0.1,
        6 / 38,
        13 / 38,
        23 / 38,
        1.0,
      ];
      for (final double t in samples) {
        final SkipMorphPose next = sampleSkipMorphPose(
          t,
          SkipMorphDirection.next,
        );
        final SkipMorphPose prev = sampleSkipMorphPose(
          t,
          SkipMorphDirection.previous,
        );
        expect(prev.triangleLeft, closeTo(-next.triangleRight, 1e-9));
        expect(prev.triangleWidth, closeTo(next.triangleWidth, 1e-9));
        expect(prev.triangleHeight, closeTo(next.triangleHeight, 1e-9));
        expect(
          prev.triangleCornerRadius,
          closeTo(next.triangleCornerRadius, 1e-9),
        );
        expect(prev.barCenterX, closeTo(-next.barCenterX, 1e-9));
        expect(prev.barWidth, closeTo(next.barWidth, 1e-9));
        expect(prev.barHeight, closeTo(next.barHeight, 1e-9));
        expect(prev.pointsLeft, isTrue);
        expect(next.pointsLeft, isFalse);
      }
    });
  });

  group('SkipMorphIcon / SkipMorphPainter', () {
    testWidgets('输出 CustomPaint，尺寸、方向与颜色传给 painter', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SkipMorphIcon(
                direction: SkipMorphDirection.previous,
                animation: const AlwaysStoppedAnimation<double>(0),
                size: 38,
                color: Colors.amber,
              ),
            ),
          ),
        ),
      );

      final CustomPaint paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(SkipMorphIcon),
          matching: find.byType(CustomPaint),
        ),
      );
      expect(paint.size, const Size.square(38));
      final SkipMorphPainter painter = paint.painter! as SkipMorphPainter;
      expect(painter.direction, SkipMorphDirection.previous);
      expect(painter.color, Colors.amber);
    });

    test('每个关键相位与两个方向都能无异常绘制', () {
      for (final SkipMorphDirection direction in SkipMorphDirection.values) {
        for (int i = 0; i < 39; i += 3) {
          final SkipMorphPainter painter = SkipMorphPainter(
            animation: AlwaysStoppedAnimation<double>(i / 38),
            direction: direction,
            color: Colors.white,
          );
          final ui.PictureRecorder recorder = ui.PictureRecorder();
          painter.paint(Canvas(recorder), const Size.square(38));
          recorder.endRecording().dispose();
        }
      }
    });

    test('shouldRepaint 只在动画、方向或颜色变化时返回 true', () {
      const AlwaysStoppedAnimation<double> anim =
          AlwaysStoppedAnimation<double>(0);
      final SkipMorphPainter base = SkipMorphPainter(
        animation: anim,
        direction: SkipMorphDirection.next,
        color: Colors.white,
      );

      expect(
        base.shouldRepaint(
          SkipMorphPainter(
            animation: anim,
            direction: SkipMorphDirection.next,
            color: Colors.white,
          ),
        ),
        isFalse,
      );
      expect(
        base.shouldRepaint(
          SkipMorphPainter(
            animation: anim,
            direction: SkipMorphDirection.previous,
            color: Colors.white,
          ),
        ),
        isTrue,
      );
      expect(
        base.shouldRepaint(
          SkipMorphPainter(
            animation: anim,
            direction: SkipMorphDirection.next,
            color: Colors.amber,
          ),
        ),
        isTrue,
      );
    });
  });
}
