import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';

void main() {
  group('needsInlineScroll', () {
    test('行盒下界（顶居中）超过安全下界才触发', () {
      // anchor=0.3×600=180, lineHeight=600 → 行顶=180-300=-120, 下界=480 = safeBottom(480) → 不触发
      expect(
        LyricLayout.needsInlineScroll(lineHeight: 600, anchorY: 180, safeBottomY: 480),
        isFalse,
      );
      expect(
        LyricLayout.needsInlineScroll(lineHeight: 601, anchorY: 180, safeBottomY: 480),
        isTrue,
      );
    });
  });

  group('inlineScrollTargetOffset', () {
    test('字在安全区内 → 0；超出 → 上移到安全下界（只上推不下拽）', () {
      // anchor=180, safeBottom=480, lineHeight=900 → rowBoxTopOffset=-lineHeight/2=-450
      // 字（行内 y=800）视口 y = 180-450+800 = 530 > 480 → 目标=-50
      expect(
        LyricLayout.inlineScrollTargetOffset(
          wordYInLine: 800,
          rowBoxTopOffset: -450,
          anchorY: 180,
          safeBottomY: 480,
        ),
        closeTo(-50, 1e-9),
      );
      // 行内 y=700 → 屏幕 430 < 480 → 0
      expect(
        LyricLayout.inlineScrollTargetOffset(
          wordYInLine: 700,
          rowBoxTopOffset: -450,
          anchorY: 180,
          safeBottomY: 480,
        ),
        0,
      );
    });
  });

  group('smoothstepEase', () {
    test('端点 0/1，中点 0.5，慢-快-慢', () {
      expect(LyricLayout.smoothstepEase(0), closeTo(0, 1e-12));
      expect(LyricLayout.smoothstepEase(1), closeTo(1, 1e-12));
      expect(LyricLayout.smoothstepEase(0.5), closeTo(0.5, 1e-12));
      expect(LyricLayout.smoothstepEase(0.05), lessThan(0.05));
      expect(LyricLayout.smoothstepEase(0.95), greaterThan(0.95));
      expect(LyricLayout.smoothstepEase(-1), 0);
      expect(LyricLayout.smoothstepEase(2), 1);
    });
    test('逐帧位移呈慢-快-慢：首帧与末帧 < 中段', () {
      const double total = 400;
      const int frames = 15; // 240ms @16ms
      final steps = <double>[];
      for (int f = 1; f <= frames; f++) {
        final t = f / frames;
        final prev = (f - 1) / frames;
        steps.add(total * (LyricLayout.smoothstepEase(t) -
            LyricLayout.smoothstepEase(prev)));
      }
      expect(steps.first, lessThan(steps[7]));
      expect(steps.last, lessThan(steps[7]));
      expect(steps[7], greaterThan(steps[0] * 4));
    });
  });

  group('clampTargetYToKeepLineTopVisible', () {
    test('正常行：行顶高于安全上沿时目标原样返回', () {
      // anchor=180, lineHeight=100 → 居中目标 raw=-(0+50-180)=130，行顶=130 > 24
      expect(
        LyricLayout.clampTargetYToKeepLineTopVisible(
          targetY: 130,
          lineTop: 0,
          viewportHeight: 600,
        ),
        130,
      );
    });

    test('超长行：目标钳到安全上沿 - lineTop', () {
      // lineTop=1000, 居中目标 raw=-(1000+450-180)=-1270（行顶=-270 < 24）
      // 钳制后 = 24 - 1000 = -976
      expect(
        LyricLayout.clampTargetYToKeepLineTopVisible(
          targetY: -1270,
          lineTop: 1000,
          viewportHeight: 600,
        ),
        closeTo(LyricLayout.tallLineSafeTopPx - 1000, 1e-9),
      );
    });

    test('临界：行顶正好等于安全上沿时不钳制', () {
      // raw=24-lineTop=20，lineTop=4 → 行顶 24，不触发
      expect(
        LyricLayout.clampTargetYToKeepLineTopVisible(
          targetY: 20,
          lineTop: 4,
          viewportHeight: 600,
        ),
        20,
      );
    });

    test('视口未知（<=0）时不钳制', () {
      expect(
        LyricLayout.clampTargetYToKeepLineTopVisible(
          targetY: -9999,
          lineTop: 1000,
          viewportHeight: 0,
        ),
        -9999,
      );
    });
  });
}
