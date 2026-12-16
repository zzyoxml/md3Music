import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/layout/bottom_chrome_dimens.dart';
import 'package:md3music/core/layout/glass_sink_row.dart';

void main() {
  group('resolveGlassSinkCapsuleInset', () {
    test('静止态与改动前逐值相同（左右各 16dp）', () {
      expect(resolveGlassSinkCapsuleInset(0.0), BottomChromeDimens.capsuleSideInset);
      expect(resolveGlassSinkCapsuleInset(-0.4), BottomChromeDimens.capsuleSideInset);
    });

    test('终态：胶囊正好落在两颗圆钮之间', () {
      expect(
        resolveGlassSinkCapsuleInset(1.0),
        BottomChromeDimens.capsuleSideInset +
            kGlassSinkButtonSize +
            kGlassSinkButtonGap,
      );
      // 圆钮右缘 + 间隙 = 胶囊左缘，两边不重叠也不留缝。
      final double inset = resolveGlassSinkCapsuleInset(1.0);
      expect(inset - kGlassSinkButtonGap, BottomChromeDimens.capsuleSideInset + kGlassSinkButtonSize);
    });

    test('线性跟手：进度与内收量同比例', () {
      final double start = resolveGlassSinkCapsuleInset(0.0);
      final double end = resolveGlassSinkCapsuleInset(1.0);
      expect(
        resolveGlassSinkCapsuleInset(0.5),
        closeTo((start + end) / 2, 1e-9),
      );
      expect(resolveGlassSinkCapsuleInset(0.25), closeTo(start + (end - start) * 0.25, 1e-9));
    });

    test('非有限输入按未滚动处理', () {
      expect(resolveGlassSinkCapsuleInset(double.nan), BottomChromeDimens.capsuleSideInset);
      expect(resolveGlassSinkCapsuleInset(double.infinity), BottomChromeDimens.capsuleSideInset);
    });
  });

  group('resolveGlassSinkButtonOpacity', () {
    test('行程前六成不出现（胶囊还没让出位置）', () {
      expect(resolveGlassSinkButtonOpacity(0.0), 0.0);
      expect(resolveGlassSinkButtonOpacity(0.6), 0.0);
      expect(resolveGlassSinkButtonOpacity(-1.0), 0.0);
    });

    test('末段线性淡入，终态完整在场', () {
      expect(resolveGlassSinkButtonOpacity(0.8), closeTo(0.5, 1e-9));
      expect(resolveGlassSinkButtonOpacity(1.0), 1.0);
      expect(resolveGlassSinkButtonOpacity(2.0), 1.0);
    });
  });

  group('resolveGlassSinkButtonBottom', () {
    test('与胶囊可见本体同一行、垂直居中', () {
      const double capsuleBottom = 60.0;
      final double bottom = resolveGlassSinkButtonBottom(capsuleBottom: capsuleBottom);
      expect(
        bottom,
        capsuleBottom + (BottomChromeDimens.discDiameter - kGlassSinkButtonSize) / 2,
      );
      // 圆钮顶缘不高于胶囊顶缘、底缘不低于胶囊底缘。
      expect(bottom + kGlassSinkButtonSize, lessThanOrEqualTo(capsuleBottom + BottomChromeDimens.discDiameter));
      expect(bottom, greaterThanOrEqualTo(capsuleBottom));
    });

    test('非法输入不把 NaN 传进几何', () {
      expect(resolveGlassSinkButtonBottom(capsuleBottom: double.nan), 4.0);
      expect(
        resolveGlassSinkButtonBottom(capsuleBottom: 0.0, capsuleHeight: double.nan),
        (BottomChromeDimens.discDiameter - kGlassSinkButtonSize) / 2,
      );
    });
  });

  group('resolveGlassSinkCompactTransport', () {
    test('未滚到一半保持完整按钮组', () {
      expect(resolveGlassSinkCompactTransport(0.0), isFalse);
      expect(resolveGlassSinkCompactTransport(0.49), isFalse);
      expect(resolveGlassSinkCompactTransport(-3.0), isFalse);
      expect(resolveGlassSinkCompactTransport(double.nan), isFalse);
    });

    test('过半（含）只留播放按钮', () {
      expect(resolveGlassSinkCompactTransport(0.5), isTrue);
      expect(resolveGlassSinkCompactTransport(1.0), isTrue);
      expect(resolveGlassSinkCompactTransport(9.0), isTrue);
    });
  });
}
