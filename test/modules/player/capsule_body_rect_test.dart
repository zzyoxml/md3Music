import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/bottom_chrome_dimens.dart';
import 'package:kupod_musicdisk/core/layout/responsive_layout.dart';
import 'package:kupod_musicdisk/modules/player/player_bar_widgets.dart';

void main() {
  const inset = BottomChromeDimens.capsuleSideInset;
  const disc = BottomChromeDimens.discDiameter;
  const phone = Size(400, 869);
  const wide = Size(800, 400);
  const rail = kNavigationRailDefaultWidth + kNavigationRailDividerWidth;

  test('展开胶囊占满轨道，与停靠位无关', () {
    for (final side in SecondaryPlayerDockSide.values) {
      expect(
        resolveCapsuleBodyRect(screenSize: phone, safeBottom: 0, dockSide: side),
        const Rect.fromLTWH(inset, 869 - 12 - disc, 400 - inset * 2, disc),
      );
    }
  });

  test('圆盘按停靠位收拢，横屏让出侧栏', () {
    Rect at(SecondaryPlayerDockSide side, {Size size = phone, double lead = 0}) =>
        resolveCapsuleBodyRect(
          screenSize: size,
          safeBottom: 0,
          collapse: 1,
          dockSide: side,
          leadingReserve: lead,
        );
    expect(at(SecondaryPlayerDockSide.left).left, inset);
    expect(at(SecondaryPlayerDockSide.right).right, 400 - inset);
    expect(at(SecondaryPlayerDockSide.center).center.dx, 200);
    expect(at(SecondaryPlayerDockSide.left).size, const Size(disc, disc));
    expect(
      at(SecondaryPlayerDockSide.left, size: wide, lead: rail).left,
      rail + inset,
    );
    expect(
      at(SecondaryPlayerDockSide.right, size: wide, lead: rail).right,
      800 - inset,
    );
  });

  test('底栏在场时抬升一个槽位；Pad 限宽轨道居中于内容区', () {
    const cap = BottomChromeDimens.discTrackMaxWidth;
    final r = resolveCapsuleBodyRect(
      screenSize: wide,
      safeBottom: 0,
      navBarHeight: 64,
      navVisibleAtSettle: true,
      leadingReserve: rail,
      maxTrackWidth: cap,
    );
    expect(r.bottom, 400 - 12 - 64);
    expect(r.width, cap);
    expect(r.left, rail + (800 - rail - cap) / 2);
  });
}
