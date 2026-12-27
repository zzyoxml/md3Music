import 'dart:async' show scheduleMicrotask;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../widgets/page_reveal_backdrop.dart';
import 'bottom_chrome_scope.dart';
import 'bottom_chrome_sink.dart' show PlayerPanelSignal;
import 'floating_chrome_drop.dart' show FloatingNavScope;
import 'glass_dock_raise.dart' show glassSystemBottomInset;

/// 二級頁蓋住一級頁的進度：0 = 一級頁完整可見，1 = 完全蓋住。
///
/// 直接取自二級頁自己的轉場動畫，所以進場、退場與返回手勢都是同一條進度；
/// 播放器縮成圓形就是跟著它走。由 `ResponsiveShell` 寫入。
final ValueNotifier<double> kSecondaryCoverProgress = ValueNotifier<double>(0);

/// 二級頁推入或離開時各變一次。
final ValueNotifier<int> kSecondaryRouteChanges = ValueNotifier<int>(0);

/// 返回手勢拉到底時，覆蓋進度最多退回多少。
///
/// 手勢期間頁面只是縮小預覽、還蓋著大半個畫面，播放器只需表示「準備展開」。
const double kCoverGestureShare = 0.35;

/// 追蹤一個 Navigator 上二級頁的覆蓋進度。
class SecondaryCoverObserver extends NavigatorObserver {
  SecondaryCoverObserver(this.onChanged);

  final VoidCallback onChanged;
  final Map<Route<dynamic>, _RouteCover> _routes = {};

  double get value =>
      _routes.values.fold(0.0, (max, c) => c.value > max ? c.value : max);

  void forgetRoutes() {
    for (final cover in _routes.values) {
      cover.detach();
    }
    _routes.clear();
  }

  void _track(Route<dynamic> route, {bool settled = false}) {
    if (route is PopupRoute || route is! TransitionRoute<dynamic>) return;
    final animation = route.animation;
    if (animation == null) return;
    _routes[route] = _RouteCover(
      route: route,
      animation: animation,
      settled: settled,
      onChanged: onChanged,
      onGone: () => _drop(route),
    )..attach();
    onChanged();
    _announce();
  }

  static void _announce() {
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => kSecondaryRouteChanges.value++,
      );
    } else {
      kSecondaryRouteChanges.value++;
    }
  }

  void _drop(Route<dynamic> route) {
    final cover = _routes.remove(route);
    if (cover == null) return;
    cover.detach();
    onChanged();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (previousRoute != null) _track(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes[route]?.popped();
    _announce();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _drop(route);
    _announce();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    // 二級頁換成另一個二級頁：底下始終有頁面蓋著，不重播覆蓋過程。
    final wasCovering = _routes.containsKey(oldRoute);
    if (wasCovering && newRoute != null) _track(newRoute, settled: true);
    if (oldRoute != null) _drop(oldRoute);
  }
}

class _RouteCover {
  _RouteCover({
    required this.route,
    required this.animation,
    required this.settled,
    required this.onChanged,
    required this.onGone,
  });

  final TransitionRoute<dynamic> route;
  final Animation<double> animation;
  final VoidCallback onChanged;
  final VoidCallback onGone;

  /// 取代別的二級頁進場：自己的進場動畫不算覆蓋進度。
  bool settled;
  bool _popped = false;

  /// 手勢提交時的覆蓋進度。框架會把路由動畫重設回 1 再倒放，若直接照讀，
  /// 播放器會先跳回圓形；改成從手指放開的位置接著走。
  double? _releasedAt;
  double value = 0;

  void attach() {
    value = settled ? 1 : 0;
    animation.addListener(_tick);
    animation.addStatusListener(_onStatus);
    _tick();
  }

  void detach() {
    animation.removeListener(_tick);
    animation.removeStatusListener(_onStatus);
  }

  bool get _gesture => route.navigator?.userGestureInProgress ?? false;

  void popped() {
    _popped = true;
    settled = false;
    if (_gesture) _releasedAt = value;
    _leaveIfDismissed();
  }

  /// 手勢提交時框架會先收到一次 dismissed、再從 1 重新倒放，所以等這一輪同步
  /// 呼叫結束後再確認是不是真的離場。
  void _leaveIfDismissed() {
    if (animation.status != AnimationStatus.dismissed) return;
    scheduleMicrotask(() {
      if (_popped && animation.status == AnimationStatus.dismissed) onGone();
    });
  }

  void _onStatus(AnimationStatus status) {
    // Hero 量測那一幀會把動畫暫時換成「已完成」，不是真的轉場結束。
    if (_measuring) return;
    if (status == AnimationStatus.completed) settled = false;
    if (status == AnimationStatus.dismissed && _popped) {
      _leaveIfDismissed();
    } else {
      _tick();
    }
  }

  bool get _measuring {
    final Object r = route;
    return r is ModalRoute && r.offstage;
  }

  void _tick() {
    if (_measuring) return;
    final next = _resolve(animation.value.clamp(0.0, 1.0));
    if (next == value) return;
    value = next;
    onChanged();
  }

  double _resolve(double v) {
    if (settled) return 1;
    final released = _releasedAt;
    if (released != null) {
      return released * Curves.easeInOutCubicEmphasized.transform(v);
    }
    if (_gesture) return 1 - kCoverGestureShare * (1 - v);
    return Curves.easeInOutCubicEmphasized.transform(v);
  }
}

/// 把 [value] 寫進 [kSecondaryCoverProgress]；build 期間改到幀末再寫。
void publishSecondaryCover(double Function() value) {
  if (SchedulerBinding.instance.schedulerPhase ==
      SchedulerPhase.persistentCallbacks) {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => kSecondaryCoverProgress.value = value(),
    );
  } else {
    kSecondaryCoverProgress.value = value();
  }
}

/// 目前選中的 tab：底欄只有一份，掛在這個 tab 的一級頁裡。
class ActiveTabScope extends InheritedWidget {
  const ActiveTabScope({super.key, required this.tabId, required super.child});

  final String tabId;

  static bool isActive(BuildContext context, String tabId) =>
      context.dependOnInheritedWidgetOfExactType<ActiveTabScope>()?.tabId ==
      tabId;

  @override
  bool updateShouldNotify(ActiveTabScope oldWidget) => oldWidget.tabId != tabId;
}

/// 標記子樹屬於哪個 tab（不論一級頁或推入的二級頁）。
class ShellTabScope extends InheritedWidget {
  const ShellTabScope({super.key, required this.tabId, required super.child});

  final String tabId;

  static String? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ShellTabScope>()?.tabId;

  @override
  bool updateShouldNotify(ShellTabScope oldWidget) => oldWidget.tabId != tabId;
}

/// 底欄交給一級頁自己擺放所需的內容。
class RootNavigation {
  const RootNavigation({
    required this.navBar,
    required this.navBarKey,
    required this.visibleHeight,
    required this.scrollCollapse,
    required this.cover,
    required this.playerShrink,
    required this.onExpand,
    this.hidden,
    this.kept = false,
    this.slotHeight = 0,
    this.keyboard = 0,
    this.systemInset = 0,
  });

  /// 底欄浮在所有頁面上方（「二級頁隱藏底欄」關閉），由播放器宿主擺放；
  /// false = 放在一級頁裡，由二級頁蓋住。
  final bool kept;

  /// 已含槽位收縮與面板下沉的底欄。
  final Widget navBar;

  /// 切換 tab 時底欄在各一級頁間搬移，靠這把 key 保住選中動畫。
  final GlobalKey navBarKey;

  /// 目前佔用的高度（含系統手勢條，扣除滾動收起與鍵盤）。
  final double visibleHeight;

  /// 底欄完整的槽位高（含系統手勢條），不受鍵盤影響。
  final double slotHeight;

  /// 鍵盤佔掉的高度：頁面底部已上移這麼多。
  final double keyboard;

  /// 系統手勢條高度。Scaffold 會從頁面讀到的值扣掉鍵盤高度，這份是未扣的。
  final double systemInset;

  /// 滾動收起進度。
  final Animation<double> scrollCollapse;

  final ValueListenable<double> cover;

  /// 播放器縮成圓形的進度：二級頁覆蓋，懸浮底欄還要加上滑動收起。
  final ValueListenable<double> playerShrink;

  /// 懸浮底欄滑出畫面的進度；液態玻璃為 null。
  final ValueListenable<double>? hidden;

  /// 滑動收起後把底欄與播放器還原。
  final VoidCallback onExpand;

  /// 播放器底緣離螢幕底部的距離：有底欄時貼著底欄，蓋住後落到手勢條上方。
  double playerBottom(double systemInset, double t) {
    final above = visibleHeight > systemInset ? visibleHeight : systemInset;
    return lerpDouble(above, systemInset, t)!;
  }

  /// 播放器底緣離**頁面底部**的距離。鍵盤彈出時頁面底部上移，這裡等量扣回，
  /// 播放器和底欄一樣留在原位、由鍵盤蓋住（結果可以是負的）。
  double playerOffset(double t) {
    final above = slotHeight > systemInset ? slotHeight : systemInset;
    return lerpDouble(above, systemInset, t)! - keyboard;
  }
}

/// 向下提供 [RootNavigation]；null = 底欄仍由外層 Scaffold 擺放。
class RootNavigationScope extends InheritedWidget {
  const RootNavigationScope({
    super.key,
    required this.navigation,
    required super.child,
  });

  final RootNavigation? navigation;

  static RootNavigation? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<RootNavigationScope>()
      ?.navigation;

  /// 頁面的 `padding.bottom` 是否已含底欄高度。只讀目前的值，不建立依賴。
  static bool paddingIncludesNavigation(BuildContext context) =>
      context
          .getInheritedWidgetOfExactType<RootNavigationScope>()
          ?.navigation !=
      null;

  @override
  bool updateShouldNotify(RootNavigationScope oldWidget) =>
      !identical(navigation, oldWidget.navigation);
}

/// 一級頁的底部：頁面內容 + 常駐播放條 + 底欄。
///
/// 底欄放在一級頁**裡面**，二級頁推入時就和其他內容一樣被整頁蓋住，返回時原樣
/// 露出，不需要另外的收起動畫，頁面高度也不會在轉場後改變。
class RootPageChrome extends StatefulWidget {
  const RootPageChrome({
    super.key,
    required this.tabId,
    required this.child,
  });

  final String tabId;
  final Widget child;

  @override
  State<RootPageChrome> createState() => _RootPageChromeState();
}

class _RootPageChromeState extends State<RootPageChrome> {
  // 播放頁展開時內容外面會多包一層縮放，靠 key 搬移而不是重建整頁。
  final GlobalKey _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final navigation = RootNavigationScope.of(context);
    final tabId = widget.tabId;
    final active = ActiveTabScope.isActive(context, tabId);
    final mq = MediaQuery.of(context);

    MediaQueryData withBottom(double bottom) =>
        mq.copyWith(padding: mq.padding.copyWith(bottom: bottom));

    final systemInset = glassSystemBottomInset(mq);
    var contentData = mq;
    Widget? nav;
    double? base;
    if (navigation != null && !navigation.kept) {
      // 底欄與膠囊都浮在內容上，要替它們留位置。
      final reserve = (mq.padding.bottom - systemInset).clamp(
        0.0,
        double.infinity,
      );
      base = navigation.playerBottom(systemInset, 0);
      contentData = withBottom(base + reserve);
      nav = active
          ? MediaQuery(
              // NavigationBar 內部的 SafeArea 也會補頂端；不去掉狀態列高度，
              // 圖示會被往下推出槽位（掛在 Scaffold 上時由 Scaffold 去掉）。
              data: withBottom(systemInset).removePadding(removeTop: true),
              child: KeyedSubtree(
                key: navigation.navBarKey,
                child: navigation.navBar,
              ),
            )
          : SizedBox(height: navigation.visibleHeight);
    }

    final page = Stack(
      fit: StackFit.expand,
      children: [
        MediaQuery(
          data: contentData,
          child: navigation == null
              ? KeyedSubtree(key: _contentKey, child: widget.child)
              : PageRevealBackdrop(
                  expansion: PlayerPanelSignal.expansion,
                  clipBottom: true,
                  child: KeyedSubtree(
                    key: _contentKey,
                    child: navigation.hidden == null || navigation.kept
                        ? widget.child
                        : FloatingNavScope(
                            extent: base! - systemInset,
                            hidden: navigation.hidden!,
                            child: widget.child,
                          ),
                  ),
                ),
        ),
        if (nav != null)
          Positioned(left: 0, right: 0, bottom: 0, child: nav),
      ],
    );
    if (navigation == null || navigation.kept) return page;
    // 一級頁自己的底欄不受覆蓋進度影響，只隨滾動收起；不攔下外層的進度，
    // 手勢期間露出的一級頁會跟著改版面。
    return BottomChromeScope(
      hasBottomChrome: navigation.scrollCollapse.value < 1.0,
      bottomChromeCollapse: navigation.scrollCollapse.value,
      collapseProgress: navigation.scrollCollapse,
      scrollCollapseProgress: navigation.scrollCollapse,
      child: page,
    );
  }
}
