import 'dart:ui' show Offset, Rect, Size, lerpDouble;

import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/layout/bottom_chrome_dimens.dart';
import 'package:md3music/core/layout/glass_sink_row.dart';
import 'package:md3music/core/layout/glass_wide_row.dart'
    show kDockEdgeMargin, kGlassCapsuleRestGap;

/// 上划下沉几何回归（2026-12-26 第二版：胶囊宽度收缩 / 降高 / 下移与 Dock 轮廓
/// 收缩共用同一条 iOS smooth 弹簧进度；离场淡出走 ease-out 快出）。
void main() {
  const Size screen = Size(400, 869);
  const double safe = 16;
  const double barHeight = 62;

  Rect dockPill({int count = 5}) => resolveGlassSinkDockPillRect(
    screen: screen,
    safeBottom: safe,
    barHeight: barHeight,
    count: count,
  );

  double rowBottomY() => resolveGlassSinkRowBottomY(
    screenHeight: screen.height,
    safeBottom: safe,
  );

  group('胶囊内收与降高（与轮廓同一条弹簧同步）', () {
    test('静止态：左右各 16dp、高 64dp（与改动前逐值相同）', () {
      expect(
        resolveGlassSinkCapsuleInset(0.0),
        BottomChromeDimens.capsuleSideInset,
      );
      expect(resolveGlassSinkCapsuleInset(-0.4), BottomChromeDimens.capsuleSideInset);
      expect(resolveGlassSinkCapsuleHeight(0.0), BottomChromeDimens.discDiameter);
    });

    test('终态：胶囊落在两颗圆钮之间，高度与圆钮一致', () {
      final double inset = resolveGlassSinkCapsuleInset(1.0);
      expect(
        inset,
        BottomChromeDimens.capsuleSideInset +
            kGlassSinkButtonSize +
            kGlassSinkButtonGap,
      );
      expect(resolveGlassSinkCapsuleHeight(1.0), kGlassSinkButtonSize);
    });

    test('横向内收 / 降高与进度线性同步（同一条弹簧，无分段）', () {
      final double start = resolveGlassSinkCapsuleInset(0.0);
      final double end = resolveGlassSinkCapsuleInset(1.0);
      expect(resolveGlassSinkCapsuleInset(0.5), closeTo((start + end) / 2, 1e-9));
      expect(resolveGlassSinkCapsuleInset(0.25), closeTo(start + (end - start) * 0.25, 1e-9));
      // 高度同步：64 → 56 线性，半程 60。
      expect(resolveGlassSinkCapsuleHeight(0.5), closeTo(60.0, 1e-9));
      expect(resolveGlassSinkCapsuleHeight(0.25), closeTo(62.0, 1e-9));
    });

    test('非有限输入按未滚动处理', () {
      expect(
        resolveGlassSinkCapsuleInset(double.nan),
        BottomChromeDimens.capsuleSideInset,
      );
      expect(
        resolveGlassSinkCapsuleHeight(double.infinity),
        BottomChromeDimens.discDiameter,
      );
    });
  });

  group('Dock 药丸矩形（与 prism NavigationDock 对齐）', () {
    test('5 项铺满可用宽：左右各 21、底边距屏底 21、高 62', () {
      final Rect pill = dockPill();
      expect(resolveGlassSinkDockPillWidth(screenWidth: 400, count: 5), 358);
      expect(pill.left, kDockEdgeMargin);
      expect(pill.width, 358);
      expect(pill.height, barHeight);
      // safe=16 < 21 → 底距取 21。
      expect(pill.bottom, screen.height - 21);
    });

    test('少于 5 项按自然宽居中收口', () {
      expect(resolveGlassSinkDockPillWidth(screenWidth: 400, count: 3), 274);
      final Rect pill = dockPill(count: 3);
      expect(pill.width, 274);
      expect(pill.center.dx, closeTo(400 / 2, 1e-9));
    });

    test('项中心复刻 prism 布局：5 项 358 宽 → 67 / 133.5 / 200 / 266.5 / 333', () {
      final List<double> rel = resolveGlassSinkDockItemCentersX(
        pillWidth: 358,
        count: 5,
      );
      final List<double> abs = [for (final double x in rel) 21 + x];
      expect(rel.length, 5);
      for (int i = 0; i < 5; i++) {
        // 对称 + 均分（镜片下限 84 → closed 66.5）。
        expect(abs[i], closeTo(67 + 66.5 * i, 1e-9));
      }
      expect(resolveGlassSinkDockItemPitch(pillWidth: 358, count: 5), closeTo(66.5, 1e-9));
    });
  });

  group('轮廓收缩 / 右圆钮 / 图标连续过渡', () {
    test('t=0 的轮廓矩形与 Dock 药丸逐值相等', () {
      expect(
        resolveGlassSinkMorphRect(
          dockPill: dockPill(),
          rowBottomY: rowBottomY(),
          t: 0.0,
        ),
        dockPill(),
      );
    });

    test('终点（t=1）：轮廓就是左圆钮（宽=高=56 的正圆、底边对齐收起行）', () {
      final Rect rect = resolveGlassSinkMorphRect(
        dockPill: dockPill(),
        rowBottomY: rowBottomY(),
        t: 1.0,
      );
      final Rect left = resolveGlassSinkLeftRect(rowBottomY: rowBottomY());
      expect(rect, left);
      expect(rect.width, kGlassSinkButtonSize);
      expect(rect.height, kGlassSinkButtonSize);
      expect(rect.left, BottomChromeDimens.capsuleSideInset);
      expect(rect.bottom, screen.height - (safe + kGlassCapsuleRestGap));
    });

    test('左锚收缩（与胶囊同一条进度）：任意 t 胶囊已同步收窄并开始下落', () {
      Rect prev = resolveGlassSinkMorphRect(
        dockPill: dockPill(),
        rowBottomY: rowBottomY(),
        t: 0.0,
      );
      for (int i = 1; i <= 20; i++) {
        final double t = i / 20;
        final Rect cur = resolveGlassSinkMorphRect(
          dockPill: dockPill(),
          rowBottomY: rowBottomY(),
          t: t,
        );
        expect(cur.right, lessThanOrEqualTo(prev.right + 1e-9));
        expect(cur.left, greaterThanOrEqualTo(BottomChromeDimens.capsuleSideInset - 1e-9));
        expect(cur.left, lessThanOrEqualTo(kDockEdgeMargin + 1e-9));
        expect(cur.height, inInclusiveRange(kGlassSinkButtonSize, barHeight));
        prev = cur;
        // 同一进度 t：胶囊内收与 Dock 形变推进比例一致（同步，不拆两段）。
        expect(resolveGlassSinkDockMorph(t), closeTo(t, 1e-9));
        expect(
          resolveGlassSinkCapsuleInset(t),
          closeTo(
            lerpDouble(
              BottomChromeDimens.capsuleSideInset,
              BottomChromeDimens.capsuleSideInset +
                  kGlassSinkButtonSize +
                  kGlassSinkButtonGap,
              t,
            )!,
            1e-9,
          ),
        );
      }
    });

    test('右圆钮位置固定：右缘 16、边长 56；外轮廓 ease-out 单独淡入', () {
      final Rect right = resolveGlassSinkRightRect(
        screenWidth: screen.width,
        rowBottomY: rowBottomY(),
      );
      expect(right.left, 400 - 16 - 56);
      expect(right.width, kGlassSinkButtonSize);
      expect(right.bottom, rowBottomY());
      expect(resolveGlassSinkRightButtonOpacity(0.0), 0.0);
      // 前 12% 起淡入，60% 前到位（ease-out 快出）。
      expect(resolveGlassSinkRightButtonOpacity(0.1), 0.0);
      expect(resolveGlassSinkRightButtonOpacity(0.6), 1.0);
      expect(resolveGlassSinkRightButtonOpacity(1.0), 1.0);
      expect(
        resolveGlassSinkRightButtonOpacity(0.3),
        greaterThan(resolveGlassSinkRightButtonOpacity(0.2)),
      );
    });

    test('图标尺寸 28→24 同步线性；其余页签与标签 ease-out 快出', () {
      expect(resolveGlassSinkIconSize(0.0), kDockIconSize);
      expect(resolveGlassSinkIconSize(0.5), 26.0);
      expect(resolveGlassSinkIconSize(1.0), kGlassSinkIconSize);
      expect(resolveGlassSinkSecondaryFade(0.0), 1.0);
      expect(resolveGlassSinkSecondaryFade(0.45), 0.0);
      expect(resolveGlassSinkSecondaryFade(1.0), 0.0);
      expect(resolveGlassSinkLabelOpacity(0.0), 1.0);
      expect(resolveGlassSinkLabelOpacity(0.4), 0.0);
      expect(resolveGlassSinkLabelOpacity(1.0), 0.0);
      // ease-out：中点已淡掉大半（快出）。
      expect(resolveGlassSinkLabelOpacity(0.2), lessThan(0.2));
    });

    test('图标中心：从 Dock 项中心连续移到圆钮中心', () {
      const Offset dockCenter = Offset(67, 810);
      const Offset leftCenter = Offset(44, 813);
      expect(
        resolveGlassSinkIconCenter(
          dockCenter: dockCenter,
          targetCenter: leftCenter,
          t: 0.0,
        ),
        dockCenter,
      );
      expect(
        resolveGlassSinkIconCenter(
          dockCenter: dockCenter,
          targetCenter: leftCenter,
          t: 1.0,
        ),
        leftCenter,
      );
      final Offset half = resolveGlassSinkIconCenter(
        dockCenter: dockCenter,
        targetCenter: leftCenter,
        t: 0.5,
      );
      expect(half.dx, closeTo((dockCenter.dx + leftCenter.dx) / 2, 1e-9));
    });
  });

  group('右圆钮 tab 解析', () {
    const List<String> visibleIds = <String>[
      'discover',
      'favorites',
      'launchpad',
      'library',
      'user',
    ];

    test('命中配置的主页 tab', () {
      expect(resolveGlassSinkRightTabIndex(visibleIds, 'favorites'), 1);
      expect(resolveGlassSinkRightTabIndex(visibleIds, 'user'), 4);
    });

    test('配置的 tab 不在可见列表时回退「我的」', () {
      expect(resolveGlassSinkRightTabIndex(visibleIds, 'search'), 4);
      expect(resolveGlassSinkRightTabIndex(visibleIds, ''), 4);
    });

    test('连「我的」也不在时返回 -1', () {
      expect(
        resolveGlassSinkRightTabIndex(
          const <String>['discover', 'favorites'],
          'search',
        ),
        -1,
      );
      expect(resolveGlassSinkRightTabIndex(const <String>[], 'user'), -1);
    });
  });

  group('Dock 槽位高度系数', () {
    test('前 60% 保持满高，之后才收到 0', () {
      expect(resolveGlassDockSlotFactor(0.0), 1.0);
      expect(resolveGlassDockSlotFactor(0.6), 1.0);
      expect(resolveGlassDockSlotFactor(0.8), closeTo(0.5, 1e-9));
      expect(resolveGlassDockSlotFactor(1.0), 0.0);
      expect(resolveGlassDockSlotFactor(double.nan), 1.0);
    });
  });

  group('胶囊内按钮组收起（只留播放键，ease-out 快出）', () {
    test('0 → 1 → 0（前 50% 进度收空，中点已走掉大半）', () {
      final rest = resolveGlassSinkButtonGroup(0.0);
      expect(rest.opacity, 1.0);
      expect(rest.widthFactor, 1.0);

      final gone = resolveGlassSinkButtonGroup(0.5);
      expect(gone.opacity, 0.0);
      expect(gone.widthFactor, 0.0);
      expect(resolveGlassSinkButtonGroup(1.0).opacity, 0.0);

      // t=0.25 → ramp=0.5 → easeOut(0.5)=0.875 → e=0.125（快出）。
      final mid = resolveGlassSinkButtonGroup(0.25);
      expect(mid.opacity, closeTo(0.125, 1e-9));
      expect(mid.widthFactor, closeTo(mid.opacity, 1e-9));
    });
  });
}