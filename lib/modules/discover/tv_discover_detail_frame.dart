import 'package:material_ui/material_ui.dart';

import '../../data/models/song.dart';
import '../../widgets/tv_detail_hero_rail.dart';

/// TV 发现页详情页外框：左侧 MD3E 主视觉栏 + 右侧原歌曲列表。
///
/// 每日推荐 / 刷歌推荐 / 新歌速递 / 概念新歌速递 / 概念卡片详情共用。
/// 左侧面板承载返回钮、M3E 形状封面、标题与元数据，以及「播放全部 / 随机播放」
/// 两个主操作；右侧不再保留 AppBar，把全部顶栏入口收进左栏。
class TvDiscoverDetailFrame extends StatelessWidget {
  const TvDiscoverDetailFrame({
    super.key,
    required this.title,
    required this.kicker,
    required this.metadata,
    required this.songs,
    required this.onPlayAll,
    required this.onShuffle,
    required this.child,
    this.keyPrefix = 'tv-discover-detail',
    this.autofocusPlayAll = true,
  });

  final String title;
  final String kicker;
  final String metadata;
  final List<Song> songs;
  final VoidCallback? onPlayAll;
  final VoidCallback? onShuffle;
  final Widget child;
  final String keyPrefix;
  final bool autofocusPlayAll;

  @override
  Widget build(BuildContext context) {
    final artworks = [for (final song in songs.take(4)) song.artworkUri];
    final mainArtwork = artworks.isEmpty ? null : artworks.first;
    final miniArtworks = artworks.length <= 1 ? <String?>[] : artworks.skip(1).toList();
    return TvDetailSplitLayout(
      padding: const EdgeInsets.fromLTRB(16, 16, 0, 16),
      railPadding: EdgeInsets.zero,
      contentPadding: const EdgeInsets.only(right: 16),
      rail: TvDetailHeroRail(
        keyPrefix: keyPrefix,
        title: title,
        kicker: kicker,
        metadata: metadata,
        artworkUri: mainArtwork,
        songArtworkUris: miniArtworks,
        onBack: () => Navigator.of(context).maybePop(),
        actions: Column(
          children: [
            TvDetailActionButton(
              icon: Icons.play_arrow,
              label: '播放全部',
              debugLabel: '$keyPrefix-play-all',
              autofocus: autofocusPlayAll,
              onSelect: onPlayAll,
            ),
            const SizedBox(height: 8),
            TvDetailActionButton(
              icon: Icons.shuffle,
              label: '随机播放',
              primary: false,
              debugLabel: '$keyPrefix-shuffle',
              onSelect: onShuffle,
            ),
          ],
        ),
      ),
      child: SizedBox.expand(child: child),
    );
  }
}