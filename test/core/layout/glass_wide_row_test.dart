import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/layout/bottom_chrome_dimens.dart';
import 'package:md3music/core/layout/glass_wide_row.dart';

/// 液态玻璃**宽屏同排**几何的纯函数回归。
///
/// 三个消费端（壳层 Dock / 胶囊宿主 / 形态交棒端点）全部读这里的算术，
/// 因此「整体居中、间距固定、两端对齐」这三条只在这里钉一次即可。
void main() {
  // 玻璃开关是全局 notifier：每个用例前显式置位，避免用例间互相污染
  // （「玻璃关」一类用例在体内自己写 false）。
  setUp(() => kLiquidGlassEnabled.value = true);
  tearDown(() => kLiquidGlassEnabled.value = false);

  group('生效判据', () {
    test('玻璃关：恒不成立（含横屏）', () {
      kLiquidGlassEnabled.value = false;
      for (final size in const [
        Size(1280, 800),
        Size(869, 400),
        Size(800, 1280),
      ]) {
        expect(glassWideRowActive(size), isFalse, reason: '$size');
      }
    });

    test('玻璃开：宽 > 高且够宽才成立', () {
      expect(glassWideRowActive(const Size(1280, 800)), isTrue);
      expect(glassWideRowActive(const Size(869, 400)), isTrue);
      // 竖屏（Pad / 手机）：保持堆叠，零变化。
      expect(glassWideRowActive(const Size(800, 1280)), isFalse);
      expect(glassWideRowActive(const Size(400, 869)), isFalse);
      // 正方形：不成立（宽 > 高才横屏）。
      expect(glassWideRowActive(const Size(800, 800)), isFalse);
      // 太窄的横屏:挤不进一行，回落堆叠。
      expect(glassWideRowActive(const Size(639, 400)), isFalse);
      expect(
        glassWideRowActive(const Size(kGlassRowMinScreenWidth, 400)),
        isTrue,
        reason: '恰好等于下限时应成立',
      );
    });
  });

  group('1280×800（Pad 横屏）', () {
    GlassWideRowGeometry row({int dockCount = 5, double safeBottom = 24}) =>
        resolveGlassWideRowGeometry(
          screen: const Size(1280, 800),
          dockCount: dockCount,
          safeBottom: safeBottom,
          maxCapsuleWidth: BottomChromeDimens.discTrackMaxWidth,
        );

    test('生效且胶囊吃满上限 400', () {
      final g = row();
      expect(g.active, isTrue);
      expect(g.capsuleWidth, BottomChromeDimens.discTrackMaxWidth);
      expect(g.capsuleWidth, 400);
      expect(g.clusterLeft, closeTo(1280 - g.clusterRight, 1e-9), reason: '整体居中');
    });

    test('胶囊与 Dock 间距固定 = kGlassRowGap', () {
      final g = row();
      expect(
        g.dockPillLeft - (g.clusterLeft + g.capsuleWidth),
        closeTo(kGlassRowGap, 1e-9),
      );
    });

    test('Dock 根盒 = 药丸 + 左右各 21dp 死白', () {
      final g = row();
      expect(g.dockBoxWidth, g.dockPillWidth + kDockEdgeMargin * 2);
      expect(g.dockBoxLeft, g.dockPillLeft - kDockEdgeMargin);
    });

    test('底边基线取 max(21, 系统手势条)', () {
      expect(row(safeBottom: 24).bottomMargin, 24);
      expect(row(safeBottom: 0).bottomMargin, kDockEdgeMargin);
    });

    test('两项时 Dock 不低于最小宽（自然宽 188 抬到 280）', () {
      final g = row(dockCount: 2);
      expect(glassDockNaturalPillWidth(2), 188);
      expect(g.dockPillWidth, kGlassRowMinDockPillWidth);
      expect(g.clusterLeft, closeTo(1280 - g.clusterRight, 1e-9));
    });

    test('五项时 Dock 取自然宽（446），不吃满可用宽', () {
      final g = row(dockCount: 5);
      expect(glassDockNaturalPillWidth(5), 446);
      expect(g.dockPillWidth, 446, reason: '药丸按项数给宽，不铺满屏幕');
      expect(g.capsuleWidth, 400, reason: '余量给胶囊但按上限收口');
      expect(g.clusterLeft, closeTo(1280 - g.clusterRight, 1e-9));
    });
  });

  group('869×400（手机横屏）', () {
    test('手机不限宽：Dock 拿自然宽，胶囊吃余量', () {
      final g = resolveGlassWideRowGeometry(
        screen: const Size(869, 400),
        dockCount: 4,
        safeBottom: 0,
      );
      expect(g.active, isTrue);
      // 4 项 > 满宽档 5？否 —— 4 项按自然宽 = 4×86 + 16 = 360。
      expect(glassDockNaturalPillWidth(4), 360);
      expect(g.dockPillWidth, 360);
      expect(g.capsuleWidth, 869 - kGlassRowSideInset * 2 - kGlassRowGap - 360);      expect(g.capsuleWidth, greaterThanOrEqualTo(kGlassRowMinCapsuleWidth));
      expect(g.clusterLeft, closeTo(869 - g.clusterRight, 1e-9));
    });

    test('左右留白不小于侧内缩', () {
      final g = resolveGlassWideRowGeometry(
        screen: const Size(869, 400),
        dockCount: 5,
        safeBottom: 0,
      );
      expect(g.clusterLeft, greaterThanOrEqualTo(kGlassRowSideInset - 1e-9));
    });
  });

  group('无胶囊（无歌 / 车机）', () {
    test('Dock 独占一行并居中，不留半行空白', () {
      final g = resolveGlassWideRowGeometry(
        screen: const Size(1280, 800),
        dockCount: 3,
        safeBottom: 0,
        capsulePresent: false,
      );
      expect(g.active, isTrue);
      expect(g.capsuleWidth, 0);
      expect(g.dockPillLeft, g.clusterLeft);
      expect(g.clusterLeft, closeTo((1280 - g.dockPillWidth) / 2, 1e-9));
    });

    test('项数多时仍按项数给宽，但不超过可用宽', () {
      final g = resolveGlassWideRowGeometry(
        screen: const Size(1280, 800),
        dockCount: 9,
        safeBottom: 0,
        capsulePresent: false,
      );
      expect(glassDockNaturalPillWidth(9), 790);
      expect(
        g.dockPillWidth,
        790,
        reason: '9 项自然宽 790 < 可用宽 1248，取自然宽',
      );
      expect(g.clusterLeft, closeTo((1280 - g.dockPillWidth) / 2, 1e-9));
    });
  });

  group('挤不进一行时回落', () {
    test('screen 门限以下不成立', () {
      expect(
        resolveGlassWideRowGeometry(
          screen: const Size(600, 400),
          dockCount: 5,
          safeBottom: 0,
        ).active,
        isFalse,
      );
    });

    test('dockCount 为 0 不成立', () {
      expect(
        resolveGlassWideRowGeometry(
          screen: const Size(1280, 800),
          dockCount: 0,
          safeBottom: 0,
        ).active,
        isFalse,
      );
    });

    test('竖屏不成立', () {
      expect(
        resolveGlassWideRowGeometry(
          screen: const Size(800, 1280),
          dockCount: 5,
          safeBottom: 0,
        ).active,
        isFalse,
      );
    });

    test('玻璃关不成立', () {
      kLiquidGlassEnabled.value = false;
      expect(
        resolveGlassWideRowGeometry(
          screen: const Size(1280, 800),
          dockCount: 5,
          safeBottom: 0,
        ).active,
        isFalse,
      );
    });
  });

  group('resolveGlassCapsuleSlot', () {
    const Size pad = Size(1280, 800);
    const double padMax = BottomChromeDimens.discTrackMaxWidth;

    test('collapse=0（Dock 在场）落在同排槽位', () {
      final slot = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0,
        dockBase: 1,
        maxTrackWidth: padMax,
      );
      final row = resolveGlassWideRowGeometry(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        maxCapsuleWidth: padMax,
      );
      expect(slot.row, isTrue);
      expect(slot.left, closeTo(row.clusterLeft, 1e-9));
      expect(slot.width, closeTo(row.capsuleWidth, 1e-9));
      expect(slot.bottomOffset, closeTo(row.bottomMargin, 1e-9));
      expect(slot.discLeftInSlot, 0.0);
    });

    test('collapse=1（Dock 已让位）回落到堆叠口径', () {
      final slot = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 1,
        dockBase: 1,
        maxTrackWidth: padMax,
        // Dock 已让位时调用方传 0（= 无抬升），底距落到静止下限。
        dockRaise: 0,
      );
      expect(slot.row, isFalse);
      expect(slot.wide, isTrue, reason: '几何仍由槽位完整接管（横屏玻璃）');
      expect(slot.width, closeTo(padMax, 1e-9), reason: 'Pad 限宽 400');
      // 右停靠：左缘 = 屏宽 − 16 − 轨道宽。
      expect(slot.left, closeTo(1280 - 16 - padMax, 1e-9));
      // 横排形态下竖直方向**恒不动**：底距 = max(同排基线 24, 系统净空 24)。
      expect(
        slot.bottomOffset,
        closeTo(24, 1e-9),
        reason: '与同排基线相同，整个行程零垂直位移',
      );
      expect(slot.discLeftInSlot, closeTo(padMax - 64, 1e-9));
    });

    test('横排形态全程零垂直位移（collapse 0 → 1）', () {
      // 2026-11-28 报障「动画过程中会向上跳一下」：旧实现把 bottomOffset 按 t
      // 插值，而堆叠端含 raise（从 91 衰减到 0），相乘形成驼峰。
      final first = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0,
        dockBase: 1,
        maxTrackWidth: padMax,
      );
      for (var i = 0; i <= 100; i++) {
        final s = resolveGlassCapsuleSlot(
          screen: pad,
          dockCount: 5,
          safeBottom: 24,
          collapse: i / 100,
          dockBase: 1,
          maxTrackWidth: padMax,
          // Dock 在收缩，raise 从 91 衰减到 0 —— 旧实现正是在这里被带跑。
          dockRaise: 91 * (1 - i / 100),
          bounce: true,
        );
        expect(
          s.bottomOffset,
          closeTo(first.bottomOffset, 1e-9),
          reason: 't=${i / 100}：竖直方向不得有任何位移',
        );
      }
    });

    test('collapse=0.5 是中点插值（连续，无跳变）', () {
      GlassCapsuleSlot at(double collapse) => resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: collapse,
        dockBase: 0.5,
        maxTrackWidth: padMax,
      );
      final a = at(0);
      final mid = at(0.5);
      final b = at(1);
      expect(mid.left, closeTo((a.left + b.left) / 2, 1e-9));
      expect(mid.width, closeTo((a.width + b.width) / 2, 1e-9));
      expect(
        mid.bottomOffset,
        closeTo((a.bottomOffset + b.bottomOffset) / 2, 1e-9),
      );
    });

    test('逐步推进无跳变（每步位移 = 总位移/100，线性连续）', () {
      // 同排 → 堆叠的横移是一段直线：相邻步长应恒定（≈ 总位移 / 100）。
      // 断言"无跳变"而不是"位移很小" —— 两者是不同性质的事情。
      final first = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0,
        dockBase: 0.5,
        maxTrackWidth: padMax,
      );
      final last = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 1,
        dockBase: 0.5,
        maxTrackWidth: padMax,
      );
      final total = (last.left - first.left).abs();
      final step = total / 100;
      double? prev;
      for (var i = 0; i <= 100; i++) {
        final slot = resolveGlassCapsuleSlot(
          screen: pad,
          dockCount: 5,
          safeBottom: 24,
          collapse: i / 100,
          dockBase: 0.5,
          maxTrackWidth: padMax,
        );
        if (prev != null) {
          expect(
            (slot.left - prev).abs(),
            closeTo(step, 1e-6),
            reason: 'i=$i 应等步长推进（无跳变）',
          );
        }
        prev = slot.left;
      }
    });

    test('竖屏：row 恒 false，与改动前堆叠口径逐值相等', () {
      const Size phone = Size(400, 869);
      final slot = resolveGlassCapsuleSlot(
        screen: phone,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0,
        dockBase: 0.5,
        maxTrackWidth: 0,
        dockRaise: 0,
      );
      expect(slot.row, isFalse);
      expect(slot.width, 368.0, reason: '轨道 = 可用宽 400 − 左右各 16');
      expect(slot.bottomOffset, 24.0, reason: '底距 = safeBottom（卡片自留 12）');
      expect(slot.left, 16.0, reason: '中心停靠且轨道吃满可用宽');
      expect(slot.discLeftInSlot, closeTo((368 - 64) / 2, 1e-9));
    });

    test('Pad 竖屏：限宽 400 且贴右停靠', () {
      const Size padPortrait = Size(800, 1280);
      final slot = resolveGlassCapsuleSlot(
        screen: padPortrait,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0,
        dockBase: 1,
        maxTrackWidth: padMax,
      );
      expect(slot.row, isFalse);
      expect(slot.width, padMax);
      expect(slot.left, closeTo(800 - 16 - padMax, 1e-9));
    });

    test('玻璃关：即便横屏也是堆叠（零变化）', () {
      kLiquidGlassEnabled.value = false;
      final slot = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 0,
        collapse: 0,
        dockBase: 0.5,
        maxTrackWidth: padMax,
        dockRaise: 0,
      );
      expect(slot.row, isFalse);
      expect(slot.width, padMax);
      expect(slot.bottomOffset, 0.0, reason: 'safeBottom 为 0 → 槽位底距 0');
    });
  });

  group('堆叠端底距（Dock 不在场时的静止净空）', () {
    // 2026-11-28 真机报障：二级路由没有 BottomChromeScope → resolveGlassDockRaise
    // 兜底返回 0 → 胶囊贴屏幕底边、被系统 Taskbar 压住。下限必须来自 safeBottom。
    const Size tablet = Size(800, 1280);
    const double taskbar = 42.0;

    GlassCapsuleSlot slot({double? raise, double safeBottom = taskbar}) =>
        resolveGlassCapsuleSlot(
          screen: tablet,
          dockCount: 5,
          safeBottom: safeBottom,
          collapse: 1,
          dockBase: 0.5,
          maxTrackWidth: BottomChromeDimens.discTrackMaxWidth,
          dockRaise: raise,
        );

    test('Dock 不在场（raise = 0）：底距 = safeBottom（卡片容器口径）', () {
      final s = slot(raise: 0);
      expect(s.row, isFalse);
      expect(s.bottomOffset, closeTo(taskbar, 1e-9));
      expect(
        s.bottomOffset + kGlassCapsuleRestGap,
        greaterThan(taskbar),
        reason: '可见本体 = 槽位底距 + 卡片 12dp 内边距，必须严格高于系统净空',
      );
    });

    test('dockRaise 省略：与 raise = 0 等价（不传即视为无 Dock）', () {
      expect(slot().bottomOffset, closeTo(taskbar, 1e-9));
    });

    test('Dock 在场且抬升更高：raise 主导，不被下限顶掉', () {
      expect(slot(raise: 91).bottomOffset, closeTo(91.0, 1e-9));
    });

    test('raise 在临界值附近：取大，无跳变', () {
      expect(slot(raise: taskbar - 1).bottomOffset, closeTo(taskbar, 1e-9));
      expect(slot(raise: taskbar).bottomOffset, closeTo(taskbar, 1e-9));
      expect(slot(raise: taskbar + 1).bottomOffset, closeTo(taskbar + 1, 1e-9));
    });

    test('raise 从 91 单调降到 0：底距单调不增、跨台阶处差 ≤ 1dp', () {
      // 台阶在 `raise == safeBottom`（本机 = 42）处：raise 更高时底距 = raise，
      // 更低时停在 safeBottom 上。
      double? prev;
      for (var i = 91; i >= 0; i--) {
        final s = slot(raise: i.toDouble());
        if (prev != null) {
          expect(s.bottomOffset, lessThanOrEqualTo(prev + 1e-9), reason: 'i=$i');
          expect((s.bottomOffset - prev).abs(), lessThanOrEqualTo(1.0), reason: 'i=$i');
        }
        prev = s.bottomOffset;
      }
      expect(prev, closeTo(taskbar, 1e-9));
    });

    test('系统净空为 0（部分 ROM）：槽位底距 0，可见本体仍留 12dp', () {
      expect(slot(raise: 0, safeBottom: 0).bottomOffset, closeTo(0.0, 1e-9));
      expect(kGlassCapsuleRestGap, greaterThan(0.0));
    });
  });

  // ── 行程缓动与回弹（横屏进入二级页面时 Dock 收起后的横移）──
  //
  // 2026-11-28 用户反馈：横屏进二级页、navbar 收起后胶囊向右扩展的动画太生硬。
  // 两处成因：① 几何是 collapse 的线性映射，没有落定收束感；② 摆位按 `row`
  // 二选一，末帧硬跳 32dp（由 `wide` 字段 + 宿主改判据修掉，见 widget 测试）。
  group('行程缓动与回弹', () {
    const Size pad = Size(1280, 800);
    const double padMax = BottomChromeDimens.discTrackMaxWidth;

    GlassCapsuleSlot at(double t, {bool bounce = true, Size screen = pad}) =>
        resolveGlassCapsuleSlot(
          screen: screen,
          dockCount: 5,
          safeBottom: 24,
          collapse: t,
          dockBase: 0.5,
          maxTrackWidth: padMax,
          dockRaise: 0,
          bounce: bounce,
        );

    test('bounce=false 时与线性口径逐值一致（既有行为不变）', () {
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        final linear = at(t, bounce: false);
        final first = at(0, bounce: false);
        final last = at(1, bounce: false);
        expect(linear.left, closeTo(lerpLinear(first.left, last.left, t), 1e-9));
        expect(
          linear.width,
          closeTo(lerpLinear(first.width, last.width, t), 1e-9),
        );
      }
    });

    // ── 返程（二级页 pop 回一级页）──
    //
    // 2026-11-28 报障：返程时回弹发生在**初期**（刚离开二级页就弹一下）。
    // 修法是过冲的进度按运动方向取：返程镜像成 `1 − glassCapsuleTravel(1 − t)`
    // —— 过冲只发生在回到位之后。
    test('返程镜像：过冲在回到位之后（t 接近 0），刚进返程不朝反方向弹', () {
      GlassCapsuleSlot back(double t) => resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: t,
        dockBase: 0.5,
        maxTrackWidth: padMax,
        dockRaise: 0,
        bounce: true,
        ascending: false,
      );
      final origin = at(0); // 同排端点（返程终点）
      final start = at(1); // 堆叠端点（返程起点）
      final travelSpan = (start.left - origin.left).abs();

      // 初期（t = 0.95，刚离开二级页）：朝同排端走，不该先朝反方向弹；
      // 弹簧起步即走（snappy 前 4% 行程已走约 4%），仍在起点附近。
      final early = back(0.95);
      expect(
        early.left,
        lessThan(start.left),
        reason: '刚离开起点时应当朝着同排端走，不该先朝反方向弹',
      );
      expect(
        (early.left - start.left).abs(),
        lessThan(travelSpan * 0.1),
        reason: 't=0.95 时仍在起点附近',
      );

      // 末端（t 接近 0）：越过同排端再落回。
      var maxBackOvershoot = 0.0;
      for (var i = 1; i <= 30; i++) {
        final t = i / 100;
        final over = origin.left - back(t).left;
        if (over > maxBackOvershoot) maxBackOvershoot = over;
      }
      expect(maxBackOvershoot, greaterThan(0.0), reason: '返程末端应有超出回弹');
      expect(
        maxBackOvershoot,
        lessThanOrEqualTo(travelSpan * 0.0068 + 1e-9),
        reason: 'iOS snappy 过冲约 0.63% 行程（不再是旧包络的 5%）',
      );
      expect(
        maxBackOvershoot,
        greaterThan(travelSpan * 0.003),
        reason: '过冲应可见（不是 0.1% 以下的装饰数值）',
      );
    });

    test('去程 / 返程的过冲方向相反（都是「冲过头」而非「往回拽」）', () {
      final origin = at(0);
      final target = at(1);
      // 去程的过冲落在弹簧自然峰值 ≈ t=0.95（接近堆叠端）。
      final forward = at(0.95, bounce: true).left;
      // 返程镜像：峰值落在 t = 0.05（接近同排端）。
      final backward = resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: 0.05,
        dockBase: 0.5,
        maxTrackWidth: padMax,
        dockRaise: 0,
        bounce: true,
        ascending: false,
      ).left;
      // 去程末端越过 target（朝远处）；返程末端越过 origin（朝近处）。
      expect(forward, greaterThan(target.left), reason: '去程应冲过堆叠端');
      expect(backward, lessThan(origin.left), reason: '返程应冲过同排端');
    });

    test('端点精确：t=0 / t=1 与线性完全相同', () {
      for (final t in [0.0, 1.0]) {
        final withBounce = at(t);
        final linear = at(t, bounce: false);
        expect(withBounce.left, closeTo(linear.left, 1e-9), reason: 't=$t');
        expect(withBounce.width, closeTo(linear.width, 1e-9), reason: 't=$t');
        expect(
          withBounce.bottomOffset,
          closeTo(linear.bottomOffset, 1e-9),
          reason: 't=$t',
        );
      }
    });

    test('弹簧起步即走、末端收束：t=0.3 已走六成、t=0.5 近九成', () {
      final first = at(0);
      final last = at(1);
      final total = (last.left - first.left).abs();
      final movedEarly = (at(0.3).left - first.left).abs();
      final movedHalf = (at(0.5).left - first.left).abs();
      expect(movedEarly, greaterThan(total * 0.5),
          reason: 'snappy 起步即走（旧实现刻意缓入到 17% 的做法已换掉）');
      expect(movedHalf, greaterThan(total * 0.85));
      expect(movedEarly, lessThan(total), reason: '还没到位');
    });

    test('存在过冲：中后段越过堆叠端点（snappy 自然过冲 ≈ 0.63%）', () {
      final first = at(0);
      final last = at(1);
      final travelSpan = (last.left - first.left).abs();
      var maxOvershoot = 0.0;
      for (var i = 70; i <= 99; i++) {
        final s = at(i / 100);
        // 行程方向：left 增大 → 过冲表现为超过 last.left。
        final over = s.left - last.left;
        if (over > maxOvershoot) maxOvershoot = over;
      }
      expect(maxOvershoot, greaterThan(0.0), reason: '应存在超出回弹');
      expect(
        maxOvershoot,
        lessThanOrEqualTo(travelSpan * 0.0068 + 1e-9),
        reason: 'snappy 过冲约 0.63% 行程（不再叠 5% 自定义包络）',
      );
      expect(
        maxOvershoot,
        greaterThan(travelSpan * 0.003),
        reason: '过冲应可见',
      );
    });

    test('过冲随行程等比缩放：长行程也按 0.63% 走（不再设 24dp 上限）', () {
      // dockBase = 1（右停靠）时行程最长（≈653dp）。
      GlassCapsuleSlot atRight(double t) => resolveGlassCapsuleSlot(
        screen: pad,
        dockCount: 5,
        safeBottom: 24,
        collapse: t,
        dockBase: 1,
        maxTrackWidth: padMax,
        dockRaise: 0,
        bounce: true,
      );
      final first = atRight(0);
      final last = atRight(1);
      final travelSpan = (last.left - first.left).abs();
      expect(travelSpan, greaterThan(500.0), reason: '长行程样本');
      var maxOver = 0.0;
      for (var i = 70; i <= 99; i++) {
        final over = atRight(i / 100).left - last.left;
        if (over > maxOver) maxOver = over;
      }
      expect(maxOver, greaterThan(0.0), reason: '长行程应有可见回弹');
      expect(
        maxOver / travelSpan,
        closeTo(1.00629 - 1, 0.0005),
        reason: '过冲比例与 snappy(bounce 0.15) 的一致',
      );
    });

    test('边界收口：任意 t 下都不溢出屏幕', () {
      for (var i = 0; i <= 100; i++) {
        final s = at(i / 100);
        expect(s.left, greaterThanOrEqualTo(-1e-9), reason: 't=${i / 100}');
        expect(
          s.left + s.width,
          lessThanOrEqualTo(pad.width + 1e-9),
          reason: 't=${i / 100}',
        );
        expect(s.width, greaterThanOrEqualTo(0.0));
      }
    });

    test('竖直方向全程恒定（回弹只作用于横向）', () {
      // 2026-11-28 报障「动画过程中会向上跳一下」：旧实现按 t 插值底距，而堆叠端
      // 含 raise，相乘形成驼峰。现在横排形态下底距与 collapse 完全无关。
      final base = at(0).bottomOffset;
      for (var i = 0; i <= 100; i++) {
        expect(
          at(i / 100).bottomOffset,
          closeTo(base, 1e-9),
          reason: 't=${i / 100}：竖直方向不得有任何位移',
        );
      }
    });

    test('glassCapsuleTravel：端点精确、snappy 过冲 0.63%', () {
      expect(glassCapsuleTravel(0), 0.0);
      expect(glassCapsuleTravel(1), 1.0);
      expect(glassCapsuleTravel(double.nan), 0.0);
      var peak = 0.0;
      for (var i = 0; i <= 100; i++) {
        final v = glassCapsuleTravel(i / 100);
        if (v > peak) peak = v;
      }
      // iOS snappy（bounce 0.15）的过冲 = exp(−πζ/√(1−ζ²)) ≈ 0.63%。
      expect(peak, closeTo(1.00629, 5e-4), reason: '过冲峰值');
      // 弹簧末端自然末值不落在 1，靠最后 4% 线性收口保证端点精确。
      expect(glassCapsuleTravel(0.96), greaterThan(1.0));
      expect(glassCapsuleTravel(1.0), 1.0);
    });

    test('wide 字段：横屏玻璃为真；竖屏 / 玻璃关为假', () {
      expect(at(0.5).wide, isTrue);
      expect(
        resolveGlassCapsuleSlot(
          screen: const Size(800, 1280),
          dockCount: 5,
          safeBottom: 24,
          collapse: 0.5,
          dockBase: 0.5,
          maxTrackWidth: padMax,
        ).wide,
        isFalse,
        reason: '竖屏不进同排',
      );
    });

    test('wide / 非 wide 的底距口径不同（卡片自留 12dp 与否）', () {
      // 横屏玻璃：卡片内边距被清零，底距 = max(同排基线, 系统净空)。
      expect(at(1).bottomOffset, closeTo(24, 1e-9));
      // 竖屏：卡片自带 12 → 槽位只给 safeBottom（同样是 24）。
      expect(
        resolveGlassCapsuleSlot(
          screen: const Size(800, 1280),
          dockCount: 5,
          safeBottom: 24,
          collapse: 1,
          dockBase: 0.5,
          maxTrackWidth: padMax,
          dockRaise: 0,
        ).bottomOffset,
        closeTo(24, 1e-9),
      );
    });
  });
}
