import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/layout/page_layout.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/layout/responsive_layout.dart' show gridColumnsForWidth;
import '../../core/theme/app_dimens.dart';
import '../../providers/tab_config_provider.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/ink/long_press_ripple.dart';
import '../settings/home_tab_manager.dart';
import '_launchpad_card.dart';

/// LaunchPad 导航页：以"导航网站"的形式列出所有可用 Tab（除"我的"和自身），
/// 按「未固定 / 已固定」两个分区展示（固定 = 出现在底部导航栏，置底显示）。
///
/// 交互规则：
/// - 点击可见 tab：直接切换主 tab；
/// - 点击隐藏 tab：以二级页面路由打开对应功能页；
/// - **长按任意 tab**：卡片是 MD3 原生 `InkWell`（水波纹由主题 `splashFactory`
///   决定，Android 为 `InkSparkle`；见 `_launchpad_card.dart` 的说明）；长按
///   约 2 秒（系统长按识别 ≈500ms + 本页定时器 1.5s）动作自动执行：
///   隐藏 tab → 启用并切换；已固定 tab → 取消固定。提前松手动作不触发。
/// 点击/长按/滑动由手势竞技场裁决，滚动时不会误触。
class LaunchPadPage extends StatefulWidget {
  final ValueChanged<String> onTabSelected;
  final ValueChanged<String> onTabEnabled;
  final ValueChanged<String> onTabUnpinned;
  final ValueChanged<String> onTabOpened;

  const LaunchPadPage({
    super.key,
    required this.onTabSelected,
    required this.onTabEnabled,
    required this.onTabUnpinned,
    required this.onTabOpened,
  });

  @override
  State<LaunchPadPage> createState() => _LaunchPadPageState();
}

class _LaunchPadPageState extends State<LaunchPadPage> {
  /// 正在长按的 tab id（用于到点时核对「动作是不是还给这一格落地」）。
  ///
  /// 只是身份校验，**不驱动任何视觉**：长按进度由卡片自己的 ink 波纹表达
  /// （见 `widgets/ink/long_press_ripple.dart`），因此这里不再 setState ——
  /// 早前它曾驱动自绘波的进度环/文案，那套绘制已随波一起删除。
  String? _pressingTabId;
  Timer? _pressTimer;

  /// 系统长按识别阈值之后，再按住多久执行动作。
  ///
  /// 与 [kLongPressRippleTotal] 一起构成「波纹铺满 = 动作落地」：
  /// 500ms 识别 + 1500ms = 2000ms，正是波纹的扩散总时长。
  static const Duration _pressDuration = Duration(milliseconds: 1500);

  @override
  void deactivate() {
    // 本页被切走（ResponsiveShell 的 IndexedStack 会把它移出可见子树）时，
    // 长按定时器必须作废：`Timer` 不受 `TickerMode` 约束，仍会在到点时刻
    // 对**已经不可见的页面**执行启用 / 取消固定，用户会看到"没按的东西变了"。
    _pressTimer?.cancel();
    _pressTimer = null;
    _pressingTabId = null;
    // 兜底复位「手指按着」的全局标志：页面在按住期间被切走 / 卡片被移除时，
    // 卡片的 onPointerUp 不会触发，标志会永久停在 true —— 那样之后所有波纹
    // 都不会再回缩（它们以为手指还按着）。
    kLaunchPadCardPressed.value = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _pressTimer?.cancel();
    super.dispose();
  }

  void _onLongPressStart(String tabId, bool hidden) {
    _pressTimer?.cancel();
    _pressingTabId = tabId;
    _pressTimer = Timer(_pressDuration, () {
      if (!mounted || _pressingTabId != tabId) return;
      // 到点再核一次可见性：deactivate 之外的长按期间切走（切后台再回来、
      // 或壳层把本 tab 的 TickerMode 关掉但尚未 deactivate）同样不该执行动作。
      if (!TickerMode.valuesOf(context).enabled) {
        _pressTimer = null;
        _pressingTabId = null;
        return;
      }
      _pressTimer = null;
      _pressingTabId = null;
      if (hidden) {
        widget.onTabEnabled(tabId);
      } else {
        widget.onTabUnpinned(tabId);
      }
    });
  }

  void _onLongPressEnd(String tabId) {
    _pressTimer?.cancel();
    _pressTimer = null;
    if (_pressingTabId == tabId) {
      _pressingTabId = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tabConfig = context.watch<TabConfigProvider>();
    final tabs = tabConfig.allTabs
        .where((t) => t.id != 'user' && t.id != 'launchpad')
        .toList();
    final pinned =
        tabs.where((t) => !tabConfig.hiddenTabs.contains(t.id)).toList();
    final unpinned =
        tabs.where((t) => tabConfig.hiddenTabs.contains(t.id)).toList();

    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final minColumns = isLandscape ? 4 : 3;
    final windowWidth = MediaQuery.sizeOf(context).width;
    final sideGutter =
        (windowWidth - ContentWidth.resolveWidth(context, windowWidth)) / 2;

    final Widget bodyContent = ContentWidth(
      child: CustomScrollView(
        slivers: [
          // 液态玻璃：让出顶栏高度（CustomScrollView 不自动消费 padding）。
          // TV 无大标题栏时留右上角「编辑固定项」按钮位（56px）。
          SliverToBoxAdapter(
            child: SizedBox(
              height: kTvBuild ? 56 : glassTopContentInset(context),
            ),
          ),
          if (unpinned.isNotEmpty) ...[
            _buildSectionHeader('未固定', unpinned.length, first: true),
            _buildGrid(tabConfig, unpinned, minColumns),
          ],
          if (pinned.isNotEmpty) ...[
            _buildSectionHeader('已固定', pinned.length, first: unpinned.isEmpty),
            _buildGrid(tabConfig, pinned, minColumns),
          ],
          // 玻璃模式下底部还要让出悬浮 Dock 与悬浮播放器（取较大者）。
          SliverToBoxAdapter(
            child: SizedBox(
              height: glassBottomContentInset(context, min: 88),
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      extendBodyBehindAppBar: !kTvBuild && appBarFloats(context),
      appBar: kTvBuild ? null : ScrollAwareAppBar(
        title: 'LaunchPad',
        tabId: 'launchpad',
        opaque: true,
        titleSpacing: sideGutter + AppSpacing.lg,
        actions: [
          // 液态玻璃：编辑入口与其它顶栏图标按钮同一套正圆玻璃；外层留出与内容
          // 同宽的边距（对齐主线 sideGutter 约定）。
          Padding(
            padding: EdgeInsets.only(right: sideGutter),
            child: AppIconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: '编辑固定项',
              onPressed: _showEditSheet,
            ),
          ),
        ],
      ),
      body: kTvBuild
          // TV 去大标题行后把「编辑固定项」单独留在右上角，仍可遥控聚焦打开管理面板。
          ? Stack(
              children: [
                bodyContent,
                Positioned(
                  top: 6,
                  right: sideGutter + AppSpacing.lg,
                  child: TvCardFocus(
                    onSelect: _showEditSheet,
                    debugLabel: 'launchpad-edit',
                    semanticLabel: '编辑固定项',
                    child: AppIconButton(
                      icon: const Icon(Icons.edit_outlined),
                      tooltip: '编辑固定项',
                      onPressed: _showEditSheet,
                    ),
                  ),
                ),
              ],
            )
          : bodyContent,
    );
  }

  void _showEditSheet() {
    showGlassM3EModalSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => const _LaunchPadEditPanel(),
    );
  }

  Widget _buildSectionHeader(String title, int count, {bool first = false}) {
    final cs = Theme.of(context).colorScheme;
    return SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          first ? AppSpacing.sm : AppSpacing.xl,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Row(
          children: [
            Text(title,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: cs.onSurface,
                    )),
            const Gap(AppSpacing.sm),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: AppSpacing.xxs),
              decoration: ShapeDecoration(
                color: cs.surfaceContainerHighest,
                shape: const StadiumBorder(),
              ),
              child: Text('$count',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                      )),
            ),
            const Gap(AppSpacing.md),
            Expanded(
              child: Divider(color: cs.outlineVariant.withValues(alpha: 0.6), height: 1),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGrid(TabConfigProvider tabConfig, List<TabItem> items, int minColumns) {
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          // 列数仍按宽度自适应（不动壁纸模式的布局口径）；只把格子改成
          // 正方形（宽=高），外观回到一周前大色块那种高度，间距 12。
          final columns = gridColumnsForWidth(constraints.crossAxisExtent,
              targetExtent: 148, min: minColumns, max: 7);
          return SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 1.0,
            ),
            delegate: SliverChildBuilderDelegate((context, i) {
              final tab = items[i];
              final hidden = tabConfig.hiddenTabs.contains(tab.id);
              return LaunchPadCard(
            icon: homeTabIcon(tab.id),
            label: tab.label,
            hidden: hidden,
            onTap: hidden
                ? () => widget.onTabOpened(tab.id)
                : () => widget.onTabSelected(tab.id),
            onLongPressStart: () => _onLongPressStart(tab.id, hidden),
            onLongPressEnd: () => _onLongPressEnd(tab.id),
          );
        }, childCount: items.length),
      );
    },
      ),
  );
  }
}

class _LaunchPadEditPanel extends StatelessWidget {
  const _LaunchPadEditPanel();

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: const HomeTabManagerList(title: 'LaunchPad 管理', embedded: false),
      ),
    );
  }
}