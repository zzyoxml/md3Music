import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../core/theme/app_dimens.dart';
import '../../widgets/app_animation.dart';
import '../../widgets/discover_song_card.dart'
    show DiscoverCarouselMetrics;
import 'discover_sections.dart' show DiscoverSectionSize;
import 'discover_tile.dart' show discoverTileRadius;

/// 发现页冷启动骨架积木：几何尺寸对齐真实内容，替换时布局抖动最小。
///
/// - [DiscoverSongRowsSkeleton] 对齐 [SongListItem]（封面 52、内边距 h10/v6、
///   图文间距 12、标题 + 副标题两行），行高 ≈ 52 + 6*2 = 64。
/// - [DiscoverAlbumGridSkeleton] 对齐 [CompactAlbumGrid] 的
///   「方块封面 + 两行标题」单元格与 16dp 页边距、格间 12dp 缝。
///
/// 骨架只放占位块，不放按钮 / TvCardFocus：冷启动期间无可聚焦对象，
/// TV 焦点链路不受影响（真实内容到达淡入后焦点自然落在新版式上）。
///
/// 文字条：标题撑满行宽、副标题给固定宽度（比标题短一截）——骨架行高由
/// 52dp 封面唯一决定，文字条宽度只影响观感不影响布局。

/// 整行区块的底板：底色、圆角与私人 FM 卡、紧凑档方形卡同一套，
/// 让发现页每个区块都有可辨识的边界。
///
/// 骨架与真实内容（_SectionBlock）都套这一层，交叉淡入时外框几何不变。
/// 必须用 [Material] 而不是 DecoratedBox：歌曲行的 InkWell 水波画在最近的
/// Material 上，换成 DecoratedBox 会把水波盖住。
class DiscoverSectionPanel extends StatelessWidget {
  const DiscoverSectionPanel({super.key, required this.child});

  /// 标题行内边距；骨架与真实内容共用，避免淡入替换时上下跳。
  static const EdgeInsets titlePadding = EdgeInsets.fromLTRB(
    AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.sm,
  );

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // 顶部 12 与方形卡之间的格缝（DiscoverGridMetrics.gap）一致。
      padding: const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.sm),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius:
            BorderRadius.circular(discoverTileRadius(DiscoverSectionSize.full)),
        // 行的按压底色贴齐外框，末行会碰到底部圆角，裁掉多出来的角。
        // TV 不裁：焦点框会画到行外，裁了会缺边。
        clipBehavior: kTvBuild ? Clip.none : Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.md),
          child: child,
        ),
      ),
    );
  }
}

/// 区块「骨架 → 真实内容」的淡入替换容器（发现页冷启动用）。
///
/// [loading] 为 true 且 [skeleton] 给了占位时，渲染「真实标题 + 骨架内容」；
/// 翻回 false 后整块 320ms 淡入换成 [content]。
///
/// 骨架版**只带标题、不带调用方内容里的 trailing「›」等 GlobalKey 节点**：
/// AnimatedSwitcher 交叉淡入期间新旧两棵子树同时挂载，若两边都持有同一个
/// GlobalKey 会当场撞 key（重复 GlobalKey 直接抛异常）。标题文本走参数，
/// 因为它不依赖网络、冷启动就能定稿。
class DiscoverSectionFadeSwap extends StatelessWidget {
  const DiscoverSectionFadeSwap({
    super.key,
    required this.title,
    required this.loading,
    required this.skeleton,
    required this.content,
  });

  final String title;
  final bool loading;
  final Widget skeleton;
  final Widget content;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 320),
      switchInCurve: Curves.easeOut,
      switchOutCurve: Curves.easeIn,
      // 交叉淡入期间新旧两棵树同时在布局里，默认 layoutBuilder 居中堆叠
      // 会让区块在淡入过程中上下跳；钉住顶边才只有透明度在动。
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: AlignmentDirectional.topStart,
        children: [...previousChildren, ?currentChild],
      ),
      child: loading
          ? KeyedSubtree(
              key: ValueKey('discover-skeleton-$title'),
              child: DiscoverSectionPanel(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 与 _SectionBlock 的标题行同规格：同 padding、同字号，且
                  // 用 48dp 空位顶住 trailing「›」（真实内容里是 IconButton）
                  // ——否则骨架标题行比内容矮一截，淡入时整块上下跳。
                  Padding(
                    // 与 _SectionBlock 标题行共用同一份内边距：两边若不一致，
                    // AnimatedSwitcher 交叉淡入替换的瞬间整块会跳。
                    padding: DiscoverSectionPanel.titlePadding,
                    child: Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.xs),
                            child: Text(
                              title,
                              style: tt.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w600),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 48, height: 48),
                      ],
                    ),
                  ),
                  skeleton,
                ],
              )),
            )
          : KeyedSubtree(key: ValueKey('discover-content-$title'), child: content),
    );
  }
}

/// 「center-aligned hero 轮播」骨架（每日推荐 / 刷歌推荐 / 新歌速递用）。
///
/// 与内容版同构：两侧窄条 + 居中大卡（大卡占约 5/7 宽，与
/// DiscoverCarouselMetrics.flexWeights 的 [1,5,1] 对齐）。同构是必须的——
/// 否则加载→内容的交叉淡入会跳版。
class DiscoverSongCardsSkeleton extends StatelessWidget {
  const DiscoverSongCardsSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    // 宽度取**父容器真实宽度**（LayoutBuilder），不用 MediaQuery：
    // 发现页在宽屏双栏 / 分屏下可用宽度远小于屏幕宽度，按屏幕宽度算会把
    // 三块撑出容器（左窄条被裁掉、主卡错位），加载→内容的交叉淡入跳版。
    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth.isFinite
            ? c.maxWidth
            : MediaQuery.sizeOf(context).width;
        // 与 flexWeights [1,5,1] 同比例：侧卡 1/7、主卡 5/7（各留 4dp 缝）。
        final sideWidth = (width / 7 - 8).clamp(0.0, double.infinity);
        final heroWidth = (width * 5 / 7 - 8).clamp(0.0, double.infinity);
        final sideHeight = DiscoverCarouselMetrics.heroHeight *
            DiscoverCarouselMetrics.sideCardHeightFactor;
        const gap = 4.0;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // 左侧窄条（高度按 sideCardHeightFactor 缩短）
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: gap),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: ShimmerLoading(
                    width: sideWidth,
                    height: sideHeight,
                    radius: 16,
                    diagonal: true,
                  ),
                ),
              ),
              // 居中大卡
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: gap),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(24),
                  child: ShimmerLoading(
                    width: heroWidth,
                    height: DiscoverCarouselMetrics.heroHeight,
                    radius: 24,
                    diagonal: true,
                  ),
                ),
              ),
              // 右侧窄条
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: gap),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: ShimmerLoading(
                    width: sideWidth,
                    height: sideHeight,
                    radius: 16,
                    diagonal: true,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 竖排 N 行「歌曲行」骨架（每日推荐 / 刷歌推荐 / 新歌速递区块用）。
class DiscoverSongRowsSkeleton extends StatelessWidget {
  const DiscoverSongRowsSkeleton({super.key, this.rows = 4});

  final int rows;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        children: [
          for (var i = 0; i < rows; i++)
            // 与内容版一致地给每行稳定 key（AnimatedSwitcher 交叉淡入期间
            // 新旧两棵树会同时挂载）。
            KeyedSubtree(
              key: ValueKey('discover-skeleton-row-$i'),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 10, vertical: 6),
                child: Row(
                  children: [
                    const ShimmerLoading(
                        width: 52, height: 52, radius: 8, diagonal: true),
                    const Gap(AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: const [
                          ShimmerLoading(
                              width: double.infinity, height: 14, radius: 6,
                              diagonal: true),
                          Gap(4),
                          ShimmerLoading(
                              width: 150, height: 12, radius: 6,
                              diagonal: true),
                        ],
                      ),
                    ),
                    const Gap(AppSpacing.md),
                    const ShimmerLoading(
                        width: 24, height: 24, radius: 12, diagonal: true),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 2 列「专辑格」骨架（新碟上架区块用）。
class DiscoverAlbumGridSkeleton extends StatelessWidget {
  const DiscoverAlbumGridSkeleton({super.key, this.cells = 4, this.columns = 1});

  final int cells;

  /// 每行格子数，**必须与实际内容一致**。
  ///
  /// 发现页「新碟上架」的内容是 CompactAlbumGrid(columns: 1)，骨架若仍按
  /// 每行 2 格画，加载态是两行、内容就绪后变四行 —— 交叉淡入的瞬间高度跳变。
  /// 默认 1 与发现页的现状对齐；其它调用点需要两列时显式传 2。
  final int columns;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    final perRow = columns < 1 ? 1 : columns;
    for (var i = 0; i < cells; i += perRow) {
      final rowCells = <Widget>[];
      for (var j = 0; j < perRow; j++) {
        final idx = i + j;
        if (j > 0) rowCells.add(const Gap(AppSpacing.md));
        rowCells.add(
          Expanded(
            child: idx < cells ? _cell(idx) : const SizedBox.shrink(),
          ),
        );
      }
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: rowCells,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }

  Widget _cell(int index) {
    return KeyedSubtree(
      key: ValueKey('discover-skeleton-album-$index'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xs),
        child: Row(
          children: [
            const ShimmerLoading(
                width: 52, height: 52, radius: 8, diagonal: true),
            // 与 CompactAlbumGrid 内容侧的 Gap(AppSpacing.md) 同值，
            // 否则骨架与内容切换时缩略图到文字的距离会变。
            const Gap(AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: const [
                  ShimmerLoading(
                      width: double.infinity, height: 13, radius: 6,
                      diagonal: true),
                  Gap(4),
                  ShimmerLoading(
                      width: 110, height: 13, radius: 6, diagonal: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
