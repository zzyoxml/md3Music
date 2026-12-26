import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../glass/glass_mode.dart';
import 'covered_navigation.dart' show RootNavigationScope;
import 'glass_dock_raise.dart' show glassSystemBottomInset;
import 'responsive_layout.dart'
    show SecondaryPlayerDockSide, kSecondaryPlayerDock;

/// 懸浮播放器縮成圓形的進度：0 = 膠囊、1 = 圓形。由播放器逐幀寫入。
final ValueNotifier<double> kPlayerDiscProgress = ValueNotifier<double>(1);

/// 標記「底部懸浮著底欄」的一級頁內容。
///
/// 頁面的 `padding.bottom` 固定按底欄與播放器都展開來留，滑動時不變（否則整頁
/// 逐幀重排）；要跟著下移的按鈕改用 [FloatingChromeDrop]。
class FloatingNavScope extends InheritedWidget {
  const FloatingNavScope({
    super.key,
    required this.extent,
    required this.hidden,
    required super.child,
  });

  /// 底欄佔用的高度（不含系統手勢條）。
  final double extent;

  /// 底欄滑出畫面的進度。
  final ValueListenable<double> hidden;

  static FloatingNavScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FloatingNavScope>();

  @override
  bool updateShouldNotify(FloatingNavScope oldWidget) =>
      oldWidget.extent != extent || !identical(oldWidget.hidden, hidden);
}

/// 逐幀告訴底部的按鈕現在能比「全部展開」低多少。
class FloatingChromeDrop extends StatelessWidget {
  const FloatingChromeDrop({
    super.key,
    required this.builder,
    this.besidePlayer = false,
    this.gap = 0,
    this.reserve,
    this.child,
  });

  /// 按鈕靠右：播放器縮成圓形後可以落到它旁邊同一排。播放器停在右邊時不行。
  final bool besidePlayer;

  /// 落到同一排時，要一併收掉的按鈕自身間距。
  final double gap;

  /// 頁面替底欄與播放器留的高度（不含系統手勢條）。放在 `Scaffold` 的
  /// floatingActionButton 裡時必須由頁面傳入：那一格的底部 padding 會被歸零。
  final double? reserve;

  final Widget Function(BuildContext context, double drop, Widget? child)
  builder;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final nav = FloatingNavScope.of(context);
    if (RootNavigationScope.of(context) == null ||
        (kLiquidGlassSupported && kLiquidGlassEnabled.value)) {
      return builder(context, 0, child);
    }
    final double navPart = nav?.extent ?? 0;
    final double playerPart =
        ((reserve ?? mq.padding.bottom - glassSystemBottomInset(mq)) - navPart)
            .clamp(0.0, double.infinity);
    return ListenableBuilder(
      listenable: Listenable.merge([
        nav?.hidden,
        kPlayerDiscProgress,
        kSecondaryPlayerDock,
      ]),
      child: child,
      builder: (context, child) {
        final double hidden = nav?.hidden.value.clamp(0.0, 1.0) ?? 1;
        double drop = navPart * hidden;
        if (besidePlayer) {
          if (playerPart <= 0) {
            drop += gap * hidden;
          } else if (kSecondaryPlayerDock.value !=
              SecondaryPlayerDockSide.right) {
            // 膠囊先收窄一些再落下，途中才不會碰到它的右端。
            drop +=
                (playerPart + gap) *
                ((kPlayerDiscProgress.value - 0.2) / 0.8).clamp(0.0, 1.0);
          }
        }
        return builder(context, drop, child);
      },
    );
  }
}
