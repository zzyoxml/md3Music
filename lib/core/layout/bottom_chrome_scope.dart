/// 声明「当前子树之下是否还有占据屏幕底部的固定 chrome（底部导航栏）」，
/// 以及该 chrome **正在被收起的进度**。
///
/// 用途：
/// - MiniPlayer 只有在自身就是屏幕最底部元素时，才需要为屏幕圆角与系统手势条
///   预留底部净空、并加宽左右内边距（见 `resolveMiniPlayerCornerClearance`）；
///   当它下方还压着 NavigationBar 时，那段空间已由导航栏占据，再留就是一条多余的
///   空带，左右加宽也没有意义；
/// - 底栏收起是**逐帧**的（进出二级页面各约 500ms），净空口径若按 bool 二选一，
///   转场末帧会连同底栏高度一起突变。故这里同时暴露 [bottomChromeCollapse]
///   （快照）与 [collapseProgress]（逐帧进度源），让消费方在这两套口径之间线性过渡。
///
/// 两种交付方式的分工（重要，别混用）：
/// - **快照**（[bottomChromeCollapse] / [chromeCollapseOf]）：一次性读数用 ——
///   转场闸门 `waitUntilBottomChromeSettled`、widget test、build 期快照；
/// - **逐帧源**（[collapseProgress] / [collapseStateOf]）：**逐帧**消费专用。消费方
///   订阅它（`AnimatedBuilder`）而不是对本 InheritedWidget 建立依赖：坞位收起期间
///   快照字段每帧都变，一旦在 build 里读 [chromeCollapseOf]（`dependOn…`），整棵
///   消费子树就会被拖去逐帧重建 —— MiniPlayer 的圆角避让净空层正是为此重写的
///   （见 `lib/modules/player/mini_player.dart` 的留白层注释）。
///
/// 由 [ResponsiveScaffold] 独家提供：
/// - 竖屏紧凑布局且底栏还在槽位里 → `hasBottomChrome = true`，进度为 0（在场）
///   到 <1（收起中）；
/// - 横屏（侧栏 NavigationRail）、沉浸态、底栏已完全收起 → `false`；
/// - 无 scope 祖先（push 出来的二级路由）→ 读取结果默认"按最底部处理"。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'bottom_chrome_dimens.dart';
import 'glass_wide_row.dart';

/// 坞位状态 + 逐帧进度源的**一次性读数**（见 [BottomChromeScope] 的分工说明）。
typedef BottomChromeState = ({
  Animation<double>? animation,
  bool hasBottomChrome,
  bool ascending,
  ValueListenable<double>? scrollAnimation,
});

/// 上划下沉「形变叠加层」的宿主槽（2026-12-26 层叠关系调整）。
///
/// **为什么需要它**：胶囊画在 Scaffold body 里（`SecondaryMiniPlayerHost` 的
/// Stack），而壳层的外层 Stack 在 Scaffold 之上 —— 形变层若直接挂外层 Stack，
/// 胶囊落下时会从收缩中的 Dock 轮廓**下面**穿过（被轮廓盖住）。参考视频里是
/// 胶囊浮在 Dock 之上，所以壳层只把 builder 放进本槽，由子树里真正承载胶囊的
/// 宿主把它插在「页面内容」与「胶囊」之间；壳体只在**没有宿主**（如单测裸挂
/// `ResponsiveScaffold`）时回落到外层 Stack。
class BottomChromeSinkOverlaySlot {
  /// 壳层每帧写入的形变层构造器；null = 本帧不需要形变层（未滚动 / 非玻璃）。
  WidgetBuilder? builder;

  /// 子树里是否有正在承载胶囊的宿主（由宿主在 `_buildHost` 渲染 Stack 时置真，
  /// 退役 / 卸载时复位）。壳层据此决定要不要自己挂兜底。
  bool hasHost = false;

  Widget? build(BuildContext context) => builder?.call(context);
}

class BottomChromeScope extends InheritedWidget {
  const BottomChromeScope({
    super.key,
    required this.hasBottomChrome,
    this.bottomChromeCollapse = 0.0,
    this.collapseProgress,
    this.scrollCollapseProgress,
    this.collapseAscending = true,
    this.sinkOverlaySlot,
    required super.child,
  });

  /// 子树下方是否有占据屏幕底部的 chrome（**坞位存在性**，不表示它此刻完全在场：
  /// 收起动画期间坞位仍在、进度 > 0）。
  final bool hasBottomChrome;

  /// 底栏**收起进度**：0 = 完整在场，1 = 已完全让位。
  ///
  /// 只在「进/出二级页面」这类转场期间取中间值；坞位不存在时本字段无意义
  /// （消费方一律经 [chromeCollapseOf] 读取）。
  final double bottomChromeCollapse;

  /// 底栏收起的**逐帧进度源**（`ResponsiveScaffold` 的收起动画本体，与
  /// [bottomChromeCollapse] 是同一份进度的两种交付方式）。
  ///
  /// 逐帧消费方订阅它即可，无需对本 InheritedWidget 建立依赖；坞位不存在
  /// （横屏侧栏 / 已收起）或无祖先时，消费方按「自身即屏幕最底部」（t = 1）
  /// 处理，与 [chromeCollapseOf] 的兜底口径一致。
  final Animation<double>? collapseProgress;

  /// **只含滚动跟手那一位**的逐帧进度源（`ResponsiveScaffold` 的
  /// `_scrollCollapse`，0 = 底栏完整在场，1 = 已完全让位）。
  ///
  /// 与 [collapseProgress]（路由 ∨ 滚动，逐帧取大）的区别：本字段**不含路由
  /// 转场**。需要「只有用户上划才生效」的消费方读它 —— 悬浮胶囊的左右内收、
  /// 只留播放键、以及沉底后补位的两颗圆钮都必须由**滚动**驱动，进二级页的
  /// 路由转场不得触发（见 `glass_sink_row.dart`）。
  ///
  /// 无 scope 祖先时为 null，消费方按「没人在滚动」处理。与 [collapseProgress]
  /// 一样**只走 [collapseStateOf] 的一次性读数**，不要在 build 里 `dependOn`。
  final ValueListenable<double>? scrollCollapseProgress;

  /// 收起进度此刻的**运动方向**：`true` = 正在递增（去程，Dock 下沉），
  /// `false` = 正在递减（返程，Dock 回来）。
  ///
  /// 只有需要区分「去程 / 返程」的消费方用它（目前只有胶囊的水平回弹包络，
  /// 见 `glass_wide_row.dart` 的 `resolveGlassCapsuleSlot`）：同一个进度值在
  /// 来回两个方向上，视觉终点不同，回弹必须发生在各自的**末端**。
  /// 恒为标量的进度本身不带方向，故由壳层额外给出。
  ///
  /// 缺省 `true`（尚未开始任何动画，按去程处理），与无方向的旧行为一致。
  final bool collapseAscending;

  /// 上划下沉形变层的宿主槽（见 [BottomChromeSinkOverlaySlot]）。仅壳层传入；
  /// 消费方走 [sinkOverlaySlotOf] 一次性读取，不建立依赖。
  final BottomChromeSinkOverlaySlot? sinkOverlaySlot;

  /// 读取形变层宿主槽（不建立 InheritedWidget 依赖）；无 scope 祖先返回 null。
  static BottomChromeSinkOverlaySlot? sinkOverlaySlotOf(BuildContext context) {
    final BuildContext? element = context
        .getElementForInheritedWidgetOfExactType<BottomChromeScope>();
    return (element?.widget as BottomChromeScope?)?.sinkOverlaySlot;
  }

  /// 读取当前子树下方是否有底部 chrome；无 scope 祖先时返回 `false`。
  ///
  /// 在 build 内调用会建立依赖：竖屏↔横屏切换导致取值变化时子树自动重建。
  static bool hasBottomChromeOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<BottomChromeScope>()
          ?.hasBottomChrome ??
      false;

  /// 读取底栏收起进度：无 scope 祖先、或坞位不存在（侧栏 / 底栏已收起）时返回 1.0
  /// —— 即「按自身就是屏幕最底部处理」，与 [hasBottomChromeOf] 的兜底口径一致。
  ///
  /// 适合**一次性读数**（转场闸门、测试、build 期快照）。逐帧消费请改订阅
  /// [collapseProgress]（经 [collapseStateOf] 取），不要在 build 里读本方法 ——
  /// 它会对本 InheritedWidget 建立依赖，而收起进度每帧都变，整棵子树会被拖去
  /// 逐帧重建。
  static double chromeCollapseOf(BuildContext context) {
    final BottomChromeScope? scope = context
        .dependOnInheritedWidgetOfExactType<BottomChromeScope>();
    if (scope == null || !scope.hasBottomChrome) return 1.0;
    final double t = scope.bottomChromeCollapse;
    return t.isFinite ? t.clamp(0.0, 1.0) : 0.0;
  }

  /// 一次性读取「坞位存在性 + 逐帧进度源」，**不建立 InheritedWidget 依赖**。
  ///
  /// 用 `getElementFor…` 而非 `dependOn…`，理由同
  /// `entry_transition_gate.dart` 的注释：需要逐帧跟着收起进度动的消费方（如
  /// MiniPlayer 的净空层）订阅 [BottomChromeScope.collapseProgress] 就够了，
  /// 建立依赖只会让它被快照字段的每帧变化拖去整棵重建。
  static BottomChromeState collapseStateOf(BuildContext context) {
    final BuildContext? element =
        context.getElementForInheritedWidgetOfExactType<BottomChromeScope>();
    final BottomChromeScope? scope = element?.widget as BottomChromeScope?;
    return (
      animation: scope?.collapseProgress,
      hasBottomChrome: scope?.hasBottomChrome ?? false,
      ascending: scope?.collapseAscending ?? true,
      scrollAnimation: scope?.scrollCollapseProgress,
    );
  }

  /// 一次性读取收起进度此刻的运动方向（不建立依赖；无 scope 时按去程）。
  static bool collapseAscendingOf(BuildContext context) {
    final BuildContext? element =
        context.getElementForInheritedWidgetOfExactType<BottomChromeScope>();
    final BottomChromeScope? scope = element?.widget as BottomChromeScope?;
    return scope?.collapseAscending ?? true;
  }

  /// 滚动内容需要避让的底部固定栏高度（播放条 + 仍在场的导航栏）。
  ///
  /// 在导航栏仍占据屏幕底部时，详情内容可能位于 Navigator 的 body 里，不能
  /// 只依赖 Scaffold 的底栏布局自动缩小视口；此处按播放条 76dp、导航栏最大
  /// 高度及系统手势区合并计算。使用 [collapseStateOf] 快照，避免订阅导航栏
  /// 收起动画而令整页随每帧重建。
  ///
  /// **宽屏同排（玻璃 + 宽 > 高）恒返回 0**：那条胶囊与 Dock 并排坐在同一段
  /// Dock 槽位里，页面按 `MediaQuery.padding.bottom` 避让一次就够；再叠 76dp
  /// 会让列表底部露出一整条空带（见 `glass_wide_row.dart`）。
  static double playerContentBottomInsetOf(
    BuildContext context, {
    required bool hasPlayer,
  }) {
    if (!hasPlayer) return 0.0;
    if (glassWideRowActive(MediaQuery.sizeOf(context))) return 0.0;
    final state = collapseStateOf(context);
    final navigationInset = state.hasBottomChrome
        ? BottomChromeDimens.navBarWithLabelHeight +
              MediaQuery.viewPaddingOf(context).bottom
        : 0.0;
    return BottomChromeDimens.discReservedBottom + navigationInset;
  }

  @override
  bool updateShouldNotify(BottomChromeScope oldWidget) =>
      oldWidget.hasBottomChrome != hasBottomChrome ||
      oldWidget.bottomChromeCollapse != bottomChromeCollapse;
}
