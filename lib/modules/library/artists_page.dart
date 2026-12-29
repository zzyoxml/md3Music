import 'package:material_ui/material_ui.dart';
import '../../widgets/app_empty_state.dart';
import 'package:provider/provider.dart';

import '../../core/layout/adaptive_navigator.dart';
import '../../core/layout/adaptive_content_grid.dart';
import '../../core/layout/glass_dock_raise.dart';
import '../../data/models/artist.dart';
import '../../data/models/song.dart';
import '../../providers/library_provider.dart';
import '../../providers/player_provider.dart';
import '../../widgets/artist_tile.dart';
import '../../widgets/app_animation.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';
import '../../widgets/scroll_aware_app_bar.dart';

class ArtistsPage extends StatelessWidget {
  final List<Artist> artists;

  /// 网格顶部内衬：玻璃态传入顶栏总高，内容滚到栏下时可被页签玻璃采样。
  final double topInset;

  const ArtistsPage({super.key, required this.artists, this.topInset = 0});

  @override
  Widget build(BuildContext context) {
    if (artists.isEmpty) {
      return const AppEmptyState.text(title: '暂无歌手');
    }

    return ContentEntrance(
      child: AdaptiveContentGrid(
      targetExtent: 300,
        childAspectRatio: 4,
        padding: EdgeInsets.fromLTRB(
          16,
          topInset + 16,
          16,
          16 +
              MediaQuery.paddingOf(context).bottom +
              floatingPlayerBottomAvoidance(context),
        ),
        itemCount: artists.length,
      itemBuilder: (context, index) {
        return ArtistTile(
          artist: artists[index],
          onTap: () {
            final library = context.read<LibraryProvider>();
            final songs = library.getSongsByArtist(artists[index].name);
            // 清除搜索框焦点历史，避免从详情返回时自动弹出输入法。
            FocusManager.instance.primaryFocus?.unfocus();
            FocusManager.instance.applyFocusChangesIfNeeded();
            AdaptiveNav.openDetail(
              context,
              (_) => ArtistSongsPage(
                artist: artists[index],
                songs: songs),
            );
          },
        );
      },
    ),
    );
  }
}

class ArtistSongsPage extends StatelessWidget {
  final Artist artist;
  final List<Song> songs;

  const ArtistSongsPage({
    super.key,
    required this.artist,
    required this.songs});

  @override
  Widget build(BuildContext context) {
    // 毛玻璃顶栏（与液态玻璃互斥，共用底栏的毛玻璃开关）：透明栏体 + 模糊
    // 背景层；歌曲列表顶部让出顶栏高度，滚动内容从模糊栏下穿过。
    final bool frost = !glassAppBarFloats() && frostAppBarFloats(context);
    final double topInset = frost ? glassTopContentInset(context) : 0;
    final Widget title = Text(
      artist.name,
      style: Theme.of(context).textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
          ),
    );
    final Widget header = Padding(
      padding: EdgeInsets.fromLTRB(16, 8 + topInset, 16, 8),
      child: Row(
        children: [
          Text(
            '${songs.length} 首歌曲 · ${artist.albumCount} 张专辑',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.shuffle),
            tooltip: '随机播放',
            onPressed: () {
              final shuffled = List<Song>.from(songs)..shuffle();
              context.read<PlayerProvider>().playPlaylist(shuffled, 0);
            },
          ),
        ],
      ),
    );
    Widget songAt(int index) {
      return SongListItem(
        song: songs[index],
        onTap: () {
          context.read<PlayerProvider>().playPlaylist(songs, index);
        },
      );
    }

    return Scaffold(
      extendBodyBehindAppBar: frost,
      appBar: frost
          ? glassAppBar(
              context,
              leading: glassBackLeading(context),
              title: title,
            )
          : AppBar(leading: glassBackLeading(context), title: title),
      body: SecondaryMiniPlayerHost(
        child: songs.isEmpty
          ? Center(
              child: Text(
                '此歌手暂无歌曲',
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            )
          : frost
              ? CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(child: header),
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => songAt(index),
                        childCount: songs.length,
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    header,
                    Expanded(
                      child: ListView.builder(
                        itemCount: songs.length,
                        itemBuilder: (context, index) => songAt(index),
                      ),
                    ),
                  ],
                ),
      ),
    );
  }
}
