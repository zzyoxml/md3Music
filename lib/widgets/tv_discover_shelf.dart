import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../core/remote/tv_card_focus.dart';
import '../core/remote/tv_menu_key_shortcuts.dart';
import '../core/remote/tv_scroll_region.dart';
import '../data/models/album.dart';
import 'album_card.dart';
import 'm3e_decor.dart';

/// TV 发现页货架里的单张内容卡。
class TvDiscoverShelfItem {
  const TvDiscoverShelfItem({
    required this.album,
    this.onTap,
    this.onLongSelect,
    this.onDoubleSelect,
    this.onMenu,
    this.heroTag,
  });

  final Album album;
  final VoidCallback? onTap;
  final VoidCallback? onLongSelect;

  /// tv: 遥控连按两次 OK / 双击歌曲卡时直接进入播放器。
  final VoidCallback? onDoubleSelect;

  /// 遥控菜单键动作（行级上下文动作，如收藏 / 更多）。
  final VoidCallback? onMenu;
  final String? heroTag;
}

/// TV 发现页横向货架：复用 [AlbumCard]。
///
/// 每行最多 9 张内容卡 + 最右侧第 10 张「查看全部」卡；一屏不要求全部展示，
/// 卡片宽度按可用宽度换算（960 设计坐标下约 4.5 张/屏，卡宽约 195dp），
/// 其余由横向滚动 / 遥控焦点移动自动滚出。无详情页的区块不传 [onViewAll]。
class TvDiscoverShelf extends StatelessWidget {
  const TvDiscoverShelf({
    super.key,
    required this.regionKey,
    required this.items,
    this.onViewAll,
    this.viewAllDebugLabel = 'tv/discover-view-all',
  });

  final String regionKey;
  final List<TvDiscoverShelfItem> items;
  final VoidCallback? onViewAll;
  final String viewAllDebugLabel;

  /// 内容卡上限（第 10 个槽位留给「查看全部」卡）。
  static const int maxContentCards = 9;

  /// 一屏展示约 4 张完整卡 + 半张下一张（960×540 设计坐标下的卡宽约 195dp）。
  static const double _cardsPerScreen = 4.5;
  static const double _horizontalPadding = 16;
  static const double _cardGap = 12;
  static const double _minCardWidth = 72;

  @override
  Widget build(BuildContext context) {
    final content = items.take(maxContentCards).toList();
    final showViewAll = onViewAll != null;
    if (content.isEmpty && !showViewAll) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 960.0;
        // 4 张完整卡 + 半张第 5 卡 + 4 个卡间距恰好占满去掉左右 16dp 内边距的视口。
        final usableWidth = width - _horizontalPadding * 2;
        final cardWidth =
            ((usableWidth - _cardGap * 4) / _cardsPerScreen)
                .clamp(_minCardWidth, double.infinity)
                .toDouble();
        // 封面为正方形 + AlbumCard 信息区（minHeight 40 + 上下 12 内边距）。
        final cardHeight = cardWidth + 56;
        final count = content.length + (showViewAll ? 1 : 0);
        // 最多 10 个槽位：一次性构建（不懒加载），保证遥控焦点能连续移到
        // 屏幕外的第 6~10 张；焦点进入视野外卡片时由 dpad 的 DpadScroll 滚出。
        return TvScrollRegion(
          memoryKey: regionKey,
          horizontalEdge: DpadEdgeBehavior.wrap,
          verticalEdge: DpadEdgeBehavior.leave,
          child: SizedBox(
            height: cardHeight + 16,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: _horizontalPadding,
                vertical: 8,
              ),
              child: Row(
                children: [
                  for (var index = 0; index < count; index++) ...[
                    Builder(
                      builder: (context) {
                        final Widget card;
                        if (index < content.length) {
                          final item = content[index];
                          card = TvMenuKeyShortcuts(
                            onMenu: item.onMenu,
                            child: AlbumCard(
                              album: item.album,
                              heroTag: item.heroTag,
                              tvEntry: index == 0,
                              onTap: item.onTap,
                              onLongSelect: item.onLongSelect,
                              onDoubleSelect: item.onDoubleSelect,
                            ),
                          );
                        } else {
                          card = _TvViewAllCard(
                            onSelect: onViewAll,
                            debugLabel: viewAllDebugLabel,
                            entry: content.isEmpty,
                          );
                        }
                        return SizedBox(
                          width: cardWidth,
                          height: cardHeight,
                          child: card,
                        );
                      },
                    ),
                    if (index != count - 1) const SizedBox(width: _cardGap),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 第 10 张「查看全部」卡：与 [AlbumCard] 同尺寸、同圆角与信息区高度。
class _TvViewAllCard extends StatelessWidget {
  const _TvViewAllCard({
    required this.onSelect,
    required this.debugLabel,
    this.entry = false,
  });

  final VoidCallback? onSelect;
  final String debugLabel;
  final bool entry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return TvCardFocus(
      onSelect: onSelect,
      entry: entry,
      debugLabel: debugLabel,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Material(
          color: cs.surfaceContainerHigh,
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: M3EDecorIconPlate(
                    key: const ValueKey('tv-discover-view-all-shape'),
                    icon: Icons.grid_view_rounded,
                    plateSize: 64,
                    iconSize: 30,
                    plateColor: cs.primaryContainer,
                    iconColor: cs.onPrimaryContainer,
                  ),
                ),
              ),
              Container(
                constraints: const BoxConstraints(minHeight: 40),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '查看全部',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}