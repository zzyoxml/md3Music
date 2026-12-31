import 'package:material_ui/material_ui.dart';

import '../../data/models/song.dart';
import 'mv_player_page.dart';
import 'tv_playlist_page.dart';

/// TV 播放页二级路由动效口径（与 `2026-12-30-tv-md3e-refinement-preview.html` 一致）：
/// 入场 400ms emphasized decelerate，退场 300ms emphasized accelerate。
/// - MV：整页位移推入，不缩放、不淡入，底层播放页保持挂载；
/// - 播放列表：一镜到底，背景固定，仅前景 UI 淡入 / 上浮。
const Duration kTvPlayerPushEnterDuration = Duration(milliseconds: 400);
const Duration kTvPlayerPushExitDuration = Duration(milliseconds: 300);
const Curve kTvPlayerPushEnterCurve = Cubic(0.05, 0.7, 0.1, 1);
const Curve kTvPlayerPushExitCurve = Cubic(0.3, 0, 0.8, 0.15);

enum TvPlayerPushDirection { fromRight, fromBottom }

/// 通用整页位移路由（MV 从右推入；`fromBottom` 保留给需要底部整页推入的页面）。
PageRouteBuilder<T> tvPlayerPushRoute<T>({
  required WidgetBuilder builder,
  required TvPlayerPushDirection direction,
  RouteSettings? settings,
}) {
  final begin = switch (direction) {
    TvPlayerPushDirection.fromRight => const Offset(1, 0),
    TvPlayerPushDirection.fromBottom => const Offset(0, 1),
  };
  return PageRouteBuilder<T>(
    settings: settings,
    opaque: true,
    transitionDuration: kTvPlayerPushEnterDuration,
    reverseTransitionDuration: kTvPlayerPushExitDuration,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: kTvPlayerPushEnterCurve,
        reverseCurve: kTvPlayerPushExitCurve,
      );
      return SlideTransition(
        position: Tween<Offset>(begin: begin, end: Offset.zero).animate(curved),
        child: child,
      );
    },
  );
}

/// TV：进入 MV 页（从右整页推入）。
PageRouteBuilder<void> buildTvMvPushRoute({required Song song}) {
  return tvPlayerPushRoute<void>(
    direction: TvPlayerPushDirection.fromRight,
    builder: (_) => MvPlayerPage(song: song),
  );
}

/// TV：进入播放列表页（一镜到底：背景固定，仅 UI 元素入场）。
///
/// [backgroundBuilder] 由播放页注入，用来把当前 MD / AM 播放页的背景层
/// （写真 / 频谱 / 模糊封面 / 流光）带进播放列表页，而不是退回纯色底。
///
/// 路由本身不再整页滑动：页面第一帧就把同源背景铺满，只有前景 UI 跟随
/// 路由动画淡入/上浮（见 `TvPlaylistPage` 的 `_routeCurved`），因此视觉上
/// 背景保持不动，封面流/顶栏等元素在固定背景上完成切换。
PageRouteBuilder<void> buildTvPlaylistPushRoute({
  bool useAmColors = false,
  WidgetBuilder? backgroundBuilder,
}) {
  return PageRouteBuilder<void>(
    transitionDuration: kTvPlayerPushEnterDuration,
    reverseTransitionDuration: kTvPlayerPushExitDuration,
    opaque: true,
    pageBuilder: (context, animation, secondaryAnimation) => TvPlaylistPage(
      useAmColors: useAmColors,
      backgroundBuilder: backgroundBuilder,
    ),
    transitionsBuilder: (context, animation, secondaryAnimation, child) =>
        child,
  );
}