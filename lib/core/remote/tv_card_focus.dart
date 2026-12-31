import 'package:dpad/dpad.dart';
import 'package:flutter/widgets.dart';

import '../build_flags.dart';
import 'tv_double_select.dart';

/// TV 构建下的「可点卡片/行」焦点停点包装。
///
/// 本仓口径（AGENTS §0.5）：每个可点卡片/行/按钮都要有一个 `DpadFocusable`
/// 单停点，`onSelect` 接原来的 `onTap`、`onLongSelect` 接原来的 `onLongPress`。
/// 裸 `InkWell` 卡片不满足这条：它 `enableFocusHighlight` 默认 false，
/// 落到它身上时卡片自身**没有任何聚焦反馈**，dpad 的聚焦特效与 `onSelect`
/// 链路也不归它管，真机表现为「焦点落不下去」——
/// 2026-10-08 频道详情页相似频道带、场景专区「音乐/歌单/视频」标签带即此缺陷
/// （上方的 ListTile 行能选，行是自带聚焦反馈与 ActivateIntent 的 Material 组件）。
///
/// `DpadFocusable` 的 `excludeChildFocus` 默认 true，内层 InkWell 会被
/// `ExcludeFocus` 关掉，**不会**产生第二个停点，因此调用方不需要
/// `canRequestFocus: false` 之类的手法。
///
/// 刻意不默认开启 [autofocus]：卡片位于懒加载列表里，异步数据到达/重建时
/// autofocus 会抢焦点（AGENTS §12.4 规则 7）。进页首落点交给 dpad 自己的
/// `_focusInitial`（取 scope 内的初始候选）。只有「画面里本就只有一个活动项」
/// 的场景（如刷刷竖屏流的当前视频格）才传 `autofocus: isActive`。
///
/// 非 TV 构建（`kTvBuild` 为 const false，AOT 树摇）原样返回 child，零开销；
/// `onSelect`/`onLongSelect` 全为 null 时同样原样返回（不制造死停点）。
class TvCardFocus extends StatelessWidget {
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;

  /// tv: 遥控连按两次 OK / 指针双击时触发的二级动作（如歌曲卡直接进播放器）。
  final VoidCallback? onDoubleSelect;

  /// 焦点排障用的标签（出现在 dpad 调试叠层与 TvFocusDebug 日志里）。
  final String? debugLabel;

  /// 自绘卡片 / 按钮的读屏名称；为 null 时不额外提供 label。
  final String? semanticLabel;

  /// 页面需要**程序化移交焦点**时传入自有节点（如切页后把焦点交给新的活动格）。
  /// 生命周期归调用方，必须自行 dispose。
  final FocusNode? focusNode;

  final bool autofocus;

  /// 是否作为所在 DpadRegion 的默认入口项（`DpadEnterBehavior.restore`
  /// 无焦点记忆时优先落到它，而不是按几何最近命中带内靠右的卡片）。
  final bool entry;

  final Widget child;

  const TvCardFocus({
    super.key,
    this.onSelect,
    this.onLongSelect,
    this.onDoubleSelect,
    this.debugLabel,
    this.semanticLabel,
    this.focusNode,
    this.autofocus = false,
    this.entry = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    if (!kTvBuild) return child;
    // 两个动作都没有时不制造「死停点」：遥控焦点落上去却什么都做不了，
    // 比根本没有这个停点更难排查（调用方常见于 onTap 可空的卡片）。
    if (onSelect == null && onLongSelect == null) return child;
    final doubleSelect = onDoubleSelect;
    if (doubleSelect != null && onSelect != null) {
      final wrapped = TvDoubleSelectDetector(
        onSingle: onSelect,
        onDouble: doubleSelect,
        builder: (context, selectCallback) => DpadFocusable(
          focusNode: focusNode,
          autofocus: autofocus,
          entry: entry,
          debugLabel: debugLabel,
          semanticLabel: semanticLabel,
          onSelect: selectCallback,
          onLongSelect: onLongSelect,
          child: child,
        ),
      );
      return entry ? TvFocusEntry(child: wrapped) : wrapped;
    }
    final focusable = DpadFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      entry: entry,
      debugLabel: debugLabel,
      semanticLabel: semanticLabel,
      onSelect: onSelect,
      onLongSelect: onLongSelect,
      child: child,
    );
    return entry ? TvFocusEntry(child: focusable) : focusable;
  }
}

/// 标记一个焦点停点为其所在页面的优先入口。
///
/// `ResponsiveShell.focusActiveTabContent`（顶栏按下方向键进入内容区）在按
/// 顺序挑候选时会把包了本标记的停点排到最前：发现页的第一屏是可直接聚焦
/// 的 FM 卡片控件，若按普通遍历顺序挑候选会先落进 FM 卡片，随后被 dpad 的
/// 同区域优先规则困在 FM / 页尾，进不到下面的货架卡片。让货架首卡作为
/// 入口项，顶栏 ↓ 直接落第一张每天推荐卡片。
class TvFocusEntry extends StatelessWidget {
  const TvFocusEntry({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
