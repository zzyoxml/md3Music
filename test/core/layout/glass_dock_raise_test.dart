import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/layout/glass_dock_raise.dart';

void main() {
  const double dock = 99.0; // 代表典型 glassDockSlotHeight（62+21+8+缩放增量量级）

  group('resolveGlassDockRaise', () {
    test('玻璃开、Dock 完整在场 → 完整抬升', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.0,
          dockSlotHeight: dock,
        ),
        dock,
      );
    });

    test('收起进度 0.5 → 线性减半（连续过渡，无帧间跳变）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.5,
          dockSlotHeight: dock,
        ),
        dock * 0.5,
      );
    });

    test('collapse=1（Dock 已完全让位）→ 归零', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 1.0,
          dockSlotHeight: dock,
        ),
        0.0,
      );
    });

    test('进度越界按端点钳制（-0.2 → 全抬 / 1.4 → 归零）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: -0.2,
          dockSlotHeight: dock,
        ),
        dock,
      );
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 1.4,
          dockSlotHeight: dock,
        ),
        0.0,
      );
    });

    test('非有限进度按「Dock 在场」兜底（全抬，与 chromeCollapseOf 口径一致）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: double.nan,
          dockSlotHeight: dock),
        dock,
      );
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: double.infinity,
          dockSlotHeight: dock),
        dock,
      );
    });

    test('非有限槽位高归零（含负值）', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.25,
          dockSlotHeight: double.nan),
        0.0,
      );
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.25,
          dockSlotHeight: -1.0),
        0.0,
      );
    });

    test('玻璃关（TV / 非玻璃一切路径）→ 恒零', () {
      for (final collapse in [0.0, 0.5, 1.0]) {
        expect(
          resolveGlassDockRaise(
            glassShell: false,
            chromeCollapse: collapse,
            dockSlotHeight: dock,
          ),
          0.0,
          reason: 'collapse=$collapse 时非玻璃也须零抬升',
        );
      }
    });

    test('槽位高为零 → 零抬升', () {
      expect(
        resolveGlassDockRaise(
          glassShell: true,
          chromeCollapse: 0.0,
          dockSlotHeight: 0.0,
        ),
        0.0,
      );
    });
  });

  // ── 系统底部净空的稳定读数 ──
  //
  // 2026-11-28 报障：竖屏上划收起 navbar 时胶囊跟随下移、被底部导航栏压住，
  // 触到屏幕底边后瞬移到导航栏上方。根因是旧的 `padding > viewPadding ?
  // viewPadding : padding` 在底栏在场时读到 0（Scaffold 移除了 body 的
  // padding.bottom），槽位移除那一帧才突然变回真实净空。
  group('glassSystemBottomInset', () {
    MediaQueryData mq({double padding = 48, double viewPadding = 48}) =>
        MediaQueryData(
          size: const Size(400, 869),
          padding: EdgeInsets.only(bottom: padding),
          viewPadding: EdgeInsets.only(bottom: viewPadding),
        );

    test('常规：padding 与 viewPadding 相等 → 取系统净空', () {
      expect(glassSystemBottomInset(mq()), 48.0);
    });

    test('宿主预留撑大 padding → 仍取 viewPadding（不双抬升）', () {
      // 旧写法在 padding=124 / viewPadding=48 时同样取 48，逐值不变。
      expect(glassSystemBottomInset(mq(padding: 124)), 48.0);
    });

    test('底栏在场时 Scaffold 移除 padding → 仍取 viewPadding（修 bug 的关键）', () {
      // 旧写法这里读到 0，导致胶囊下沉到屏幕底边、末帧瞬移。
      expect(glassSystemBottomInset(mq(padding: 0.0)), 48.0);
    });

    test('Windows（viewPadding=0）→ 0，由调用方的 max(21,·) 兜底', () {
      expect(glassSystemBottomInset(mq(padding: 0, viewPadding: 0)), 0.0);
      expect(glassSystemBottomInset(mq(padding: 76, viewPadding: 0)), 0.0);
    });

    test('非有限 viewPadding 归零（不把 NaN 传进几何）', () {
      expect(glassSystemBottomInset(mq(viewPadding: double.nan)), 0.0);
      expect(glassSystemBottomInset(mq(viewPadding: double.infinity)), 0.0);
    });
  });

  // ── 非玻璃路径的平滑净空 ──
  //
  // 2026-11-28 报障：关闭液态玻璃后，上划收起 navbar 时胶囊跟随下移、被导航栏
  // 压住，触底后瞬移到导航栏上方。根因是壳层把 padding.bottom 做成阶跃（跟手
  // 恒 0、末帧补回 inset），而非玻璃胶囊卡片的 SafeArea 读的正是它。
  group('resolveSmoothBottomInset', () {
    test('页面级宿主（ambient=0）：从 0 线性平滑到系统 inset', () {
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(
          resolveSmoothBottomInset(
            ambientPadding: 0.0,
            systemInset: 48.0,
            collapse: t,
          ),
          closeTo(48.0 * t, 1e-9),
          reason: 'collapse=$t 必须线性，不能阶跃',
        );
      }
    });

    test('应用级宿主（ambient==inset）：全程恒定，不凭空加高', () {
      for (final t in [0.0, 0.5, 1.0]) {
        expect(
          resolveSmoothBottomInset(
            ambientPadding: 48.0,
            systemInset: 48.0,
            collapse: t,
          ),
          closeTo(48.0, 1e-9),
          reason: 'collapse=$t 时不应改变这类宿主的净空',
        );
      }
    });

    test('端点与旧实现逐值相同：t=1 → inset，t=0 → ambient', () {
      expect(
        resolveSmoothBottomInset(
          ambientPadding: 0.0,
          systemInset: 48.0,
          collapse: 1.0,
        ),
        48.0,
      );
      expect(
        resolveSmoothBottomInset(
          ambientPadding: 12.0,
          systemInset: 48.0,
          collapse: 0.0,
        ),
        12.0,
      );
    });

    test('宿主预留撑大 ambient（>inset）：保留 ambient，不凭空降低', () {
      expect(
        resolveSmoothBottomInset(
          ambientPadding: 76.0,
          systemInset: 48.0,
          collapse: 0.0,
        ),
        76.0,
        reason: 'ambient > 理想值时取 max，逐值保留现状',
      );
    });

    test('路由转场路径（ambient=inset×collapse）：逐值不变，零回归', () {
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(
          resolveSmoothBottomInset(
            ambientPadding: 48.0 * t,
            systemInset: 48.0,
            collapse: t,
          ),
          closeTo(48.0 * t, 1e-9),
          reason: 'collapse=$t：本来已平滑的路径不该被改动',
        );
      }
    });

    test('全程单调不减、无跳变（相邻步长 ≤ inset/20）', () {
      const inset = 48.0;
      double? prev;
      for (var i = 0; i <= 20; i++) {
        final v = resolveSmoothBottomInset(
          ambientPadding: 0.0,
          systemInset: inset,
          collapse: i / 20,
        );
        if (prev != null) {
          expect(v - prev, lessThanOrEqualTo(inset / 20 + 1e-9));
          expect(v, greaterThanOrEqualTo(prev - 1e-9));
        }
        prev = v;
      }
    });

    test('非有限输入不产生 NaN / 负值', () {
      expect(
        resolveSmoothBottomInset(
          ambientPadding: double.nan,
          systemInset: 48.0,
          collapse: 0.5,
        ),
        24.0,
      );
      expect(
        resolveSmoothBottomInset(
          ambientPadding: 0.0,
          systemInset: double.nan,
          collapse: 0.5,
        ),
        0.0,
      );
      expect(
        resolveSmoothBottomInset(
          ambientPadding: 0.0,
          systemInset: 48.0,
          collapse: double.nan,
        ),
        0.0,
      );
    });
  });
}