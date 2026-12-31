import '../../core/layout/page_layout.dart';
import '../../core/remote/tv_scroll_region.dart';
import '../../core/layout/adaptive_navigator.dart';
import '../../core/platform_capabilities.dart';
import '../../core/services/device_memory_info.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:m3e_core/m3e_core.dart';
import 'package:dpad/dpad.dart';
import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/layout/bottom_chrome_scope.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/utils/artwork_url.dart';
import '../../core/utils/reveal_label.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import '../../widgets/m3e_container_transform.dart';
import '../../widgets/m3e_floating_toolbar.dart';

import '../../providers/kugou_provider.dart';
import '../../providers/favorites_provider.dart';
import '../../data/models/album.dart';
import '../../data/models/discover_concept.dart';
import '../../data/models/song.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../providers/player_provider.dart';
import '../../services/kugou_api/kugou_models.dart';
import '../../widgets/scroll_aware_app_bar.dart';
import '../../widgets/glass/glass_top_mask.dart' show kGlassTopOverhang;
import '../../widgets/song_list_item.dart';
import '../../widgets/tv_discover_shelf.dart';
import 'tv_discover_detail_frame.dart';
import 'home_discover_refill.dart';
import 'discover_skeleton.dart';
import '../personal_fm/personal_fm_core.dart';
import '../personal_fm/personal_fm_section.dart';
import '../player/secondary_mini_player.dart';
import '../player/full_player_route.dart' show openFullPlayer;
import '../recognition/song_recognition_page.dart';
import '../search/search_page.dart';
import '../album/album_detail_page.dart';
import '../album/new_album_browse_page.dart';
import '../../widgets/album_favorite_button.dart';
import '../../widgets/compact_album_grid.dart';
import '../../widgets/discover_song_card.dart';
import '../../widgets/discover_carousel_autoplay.dart';
import '../../widgets/section_split_entry.dart';
import '../../widgets/playlist_cover_hero.dart';
import '../../core/utils/app_toast.dart';
import 'discover_sections.dart';
import 'discover_tile.dart';
import '../../widgets/m3e_undo_pill_host.dart';

/// 顶栏图标按钮（搜索 / 识曲）的尺寸：36 而不是 MD3 默认的 48，让两个图标之间
/// 由 24dp 收到 12dp；纵向仍保留 40dp 触达高度。
const double _kActionButtonWidth = 36.0;
const double _kActionButtonHeight = 40.0;

/// 补回按钮收窄的宽度，让最右那枚图标与屏幕边缘的距离保持不变。
///
/// **这个 6 是推导值，不是随手写的离格数**：按钮宽 36 比 MD3 默认 48 窄了 12，
/// 右半边因此内缩 6；补 6 才能让图标的热区外缘仍落在原来的位置。
/// 改成 AppSpacing.sm(8) 会让最右侧图标整体右移 2，与其它页面的顶栏右缘不齐。
const double _kActionTrailingGap = 6.0;

/// 问候胶囊上浮/下潜的位移幅度（与 AppSpacing.sm 同值，8）。
const double _kGreetingFloat = AppSpacing.sm;

/// 拖动期间关闭 Scrollable 自带的触摸拖拽（主指针不能带滚页面），
/// 但保留父级物理的边界与惯性模拟，供第二根手指的手动 ScrollPosition 拖拽使用。
class _EditDragScrollPhysics extends ScrollPhysics {
  const _EditDragScrollPhysics({super.parent});

  @override
  _EditDragScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _EditDragScrollPhysics(parent: buildParent(ancestor));

  @override
  bool get allowUserScrolling => false;
}

class DiscoverPage extends StatefulWidget {
  const DiscoverPage({super.key});

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage>
    with SingleTickerProviderStateMixin {
  static const String _kDiscoverLastDateKey = 'discover_last_date';

  // 首帧临时值：load() 会立刻覆写为持久化/平台默认；这里也走平台口径，
  // 避免首帧闪现「新碟上架」再隐藏的跳变。
  DiscoverSectionConfig _sectionConfig =
      DiscoverSectionConfig.platformDefaults();

  bool _isLoading = true;
  bool _windowsGlassContentReadyScheduled = false;
  final Set<DiscoverSection> _loadingSections = {
    DiscoverSection.personalFm,
    DiscoverSection.daily,
    DiscoverSection.newSongs,
    DiscoverSection.newAlbums,
    DiscoverSection.homeDiscover,
    // 概念卡片组默认开启，冷启动首帧就处于待加载态，才能渲染骨架占位；
    // 卡片组关闭时 visible 会过滤掉全部槽位，不会误显示骨架。
    DiscoverSection.discoveryCards,
  };
  String? _error;

  /// 专辑卡「播放」正在拉取曲目时置位，防止连点重复请求。
  bool _albumPlayPending = false;

  /// 四个区块「›」详情入口的 M3E 容器变换转场源。
  /// 区块的 State 字段持 key 保证跨重建稳定（build 里现场 new 的
  /// GlobalKey 会在重建后失效，morph 静默退化）。
  final GlobalKey _dailyMoreKey = GlobalKey();
  final GlobalKey _homeDiscoverMoreKey = GlobalKey();
  final GlobalKey _newSongMoreKey = GlobalKey();
  final GlobalKey _newAlbumMoreKey = GlobalKey();
  final GlobalKey _conceptNewSongMoreKey = GlobalKey();

  /// 每张概念卡片槽位的「查看全部」M3E 转场源（State 持 key，跨重建稳定）。
  final Map<DiscoverSection, GlobalKey> _conceptCardMoreKeys = {
    for (final s in kConceptCardSections) s: GlobalKey(),
  };

  /// appbar「听歌识曲」入口的 M3E 容器变换转场源（同上，State 持 key）。
  /// 搜索入口不接 morph（见 [_openSearch] 注释：会破坏 PlaylistCoverHero
  /// 封面连续过渡），故无对应 key。
  final GlobalKey _recognitionActionKey = GlobalKey();

  /// 「›」详情入口统一分派：双栏（横屏/平板 B 类页面）与 TV 构建走
  /// [AdaptiveNav.openDetail]：双栏留在详情面板，单栏进入内容栈。
  /// 统一使用固定布局的轻量位移，避免宽屏整页展开造成列表重排与串影。
  void _openSectionDetail(
    BuildContext context,
    GlobalKey sourceKey,
    WidgetBuilder builder,
  ) {
    AdaptiveNav.openDetail(context, builder, lightweightTransition: true);
  }

  /// 预取区块首屏封面的解码缓存（发现页 hero 卡片从屏幕外滚入时不再空等）。
  ///
  /// `CarouselView` 的懒布局只构建可见项，屏幕外的卡要滚进来才发请求；
  /// 加上 hero 卡是大图，滚动进场时会有可见的空白窗。这里在数据到达时就
  /// 按区块把前几张的封面预热进 `ImageCache`：进视野时直接命中缓存，
  /// 首帧即有图。
  ///
  /// 只预热**前 N 张**（首屏可见范围），避免一次性拉起几十张图抢占带宽。
  /// N = 轮播展示数（10）：滚动揭示的每张卡都命中缓存，主线程零现场解码。
  static const int _kPrefetchPerSection = 10;

  /// 已预热过的封面（`url@targetWidth`），避免区块重建时重复调用
  /// `precacheImage`。
  final Set<String> _prefetchedArtworkKeys = <String>{};

  void _prefetchSectionArtwork(Iterable<String?> urls) {
    if (!mounted) return;
    // 低内存设备（总 RAM < 2GB 档位）关闭离屏封面预取：启动时只让视口内卡片
    // 按需加载解码，避免各区块前 10 张（含屏外）一次性拉进解码缓存。
    if (isLowMemoryDevice) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final maxPrefetchWidth =
        useDirectHighResolutionArtwork ? kPlayerArtworkHighResolution : 400;
    final targetWidth = (MediaQuery.sizeOf(context).shortestSide * dpr)
        .round()
        .clamp(64, maxPrefetchWidth);
    var count = 0;
    for (final url in urls) {
      if (count >= _kPrefetchPerSection) break;
      if (url == null || url.isEmpty) continue;
      if (!url.startsWith('http://') && !url.startsWith('https://')) continue;
      count++;
      // Windows 缩略图直取 1440：预取 URL 与解码宽度都要和 SmartArtworkImage
      // 同口径，否则缓存键对不上等于白预热。
      final resolvedUrl = useDirectHighResolutionArtwork
          ? (playerArtworkDisplayUri(url) ?? url)
          : url;
      final key = '$resolvedUrl@$targetWidth';
      if (!_prefetchedArtworkKeys.add(key)) continue;
      // 解码宽度与 SmartArtworkImage 填充模式一致（clamp 上界同口径），
      // 保证命中同一个 ImageCache key（尺寸参与 key，不一致就白预热）。
      // **allowUpscaling 必须与 Image.network 内部一致（默认 true）**：
      // ResizeImageKey 相等性含 allowUpscaling，传 false 会让预取 key 恒与
      // 渲染 key 不同 —— 预取从来没命中过，揭示新卡全在主线程现场解码
      //（「发现页上下滑动卡」的真凶，左右滑不揭示新图故不卡）。
      unawaited(
        precacheImage(
          ResizeImage(
            NetworkImage(resolvedUrl),
            width: targetWidth,
          ),
          context,
        ).catchError((_) {
          // 预热失败不影响页面：真正显示时会再走一次正常加载/兜底
          _prefetchedArtworkKeys.remove(key);
        }),
      );
    }
  }

  /// appbar「搜索」入口：保持原 MaterialPageRoute。
  ///
  /// 为什么不用 M3E 容器变换转场：搜索页内含 [PlaylistCoverHero] 封面连贯
  /// 过渡体系（flight bus/探针/路由动画侦测，见 playlist_cover_hero.dart），
  /// 自定义 morph 路由会把目标页压进非全屏 rect 布局并干扰其路由动画侦测，
  /// 实测封面连续过渡直接失效——存量核心效果优先，此处不做 morph。
  void _openSearch(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const TwoPanePage(child: SearchPage()),
      ),
    );
  }

  /// appbar「听歌识曲」入口：morph **走内层 Navigator**（不用根 Navigator）。
  ///
  /// 为什么不能用 `useRootNavigator: true`：底栏收起 + 悬浮胶囊下移的联动由
  /// shell 的**内层路由侦测**驱动（ResponsiveShell.onSecondaryRouteChanged /
  /// onPageRouteEvent，见 responsive_shell.dart 顶部说明）——根 Navigator 的
  /// 路由事件 shell 看不见，底栏不收、胶囊原位不动；morph 渐显转场又把这套
  /// 「底栏 + 胶囊僵在原地」全程暴露在画面里（原 MaterialPageRoute 是整页
  /// 瞬时盖住，没这么显眼）。改走内层后与区块「›」详情同一联动链路，底栏
  /// 收起动画与胶囊下移照常触发。
  void _openRecognition(BuildContext context) {
    if (kTvBuild) {
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute(builder: (_) => const SongRecognitionPage()),
      );
      return;
    }
    m3eOpenContainerTransform(
      context: context,
      sourceKey: _recognitionActionKey,
      closedColor: wallpaperAwareTransitionColor(
        context,
        Theme.of(context).colorScheme.surfaceContainerLow,
      ),
      openColor: wallpaperAwareTransitionColor(
        context,
        Theme.of(context).colorScheme.surface,
      ),
      scrimColor: wallpaperAwareTransitionColor(context, Colors.black),
      closedRadius: BorderRadius.circular(20),
      pageBuilder: (_) => const SongRecognitionPage(),
    );
  }

  /// 拿到昵称且首屏内容就绪后，胶囊停留多久再收回。
  static const Duration _kGreetingDwell = Duration(seconds: 3);

  /// 弹出 / 收回总时长，两向同规格。时间轴：前 45% 圆底音符浮现，
  /// 35%~100% 文字自左向右延展（两段在 35%~45% 处重叠，音符未停稳文字已起步）。
  static const Duration _kGreetingMorph = Duration(milliseconds: 720);

  /// 胶囊直径：单音符态是一颗该直径的标准正圆，胶囊高度由它唯一决定。
  /// 取 AppCapsule 徽章档，与播放页的音质徽章、顶栏尾部胶囊同一套刻度。
  static const double _kGreetingPillSize = AppCapsule.badgeSize;

  /// 出现 / 消失时的纵向位移幅度：出现自下方该距离浮起到位，消失镜像下潜。


  /// 本次 App 运行内是否已弹出过。发现页会随 tab 切换反复重建，静态标记才能让
  /// 胶囊只在「打开 App 拿到昵称」那一刻弹一次。
  static bool _greetingShownThisLaunch = false;

  String _greetingNickname = '';
  Timer? _greetingTimer;
  KugouProvider? _greetingProvider;
  late final AnimationController _greetingController = AnimationController(
    vsync: this,
    duration: _kGreetingMorph,
    reverseDuration: _kGreetingMorph,
  );

  /// 圆底音符浮现：带回弹的 pop；收回走 easeInBack 吸入，与弹出互为镜像。
  late final CurvedAnimation _greetingNotePop = CurvedAnimation(
    parent: _greetingController,
    curve: const Interval(0.0, 0.45, curve: Curves.easeOutBack),
    reverseCurve: const Interval(0.0, 0.45, curve: Curves.easeInBack),
  );

  /// 文字延展：擦除宽度与逐字渐入共用这一个值，收回走镜像曲线，
  /// 于是收回 = 文字自右向左逐字渐隐 + 同步收窄，规格与弹出完全一致。
  late final CurvedAnimation _greetingTextReveal = CurvedAnimation(
    parent: _greetingController,
    curve: const Interval(0.35, 1.0, curve: Curves.easeOutCubic),
    reverseCurve: const Interval(0.35, 1.0, curve: Curves.easeInCubic),
  );

  /// 顶栏渐变 ScrollController：与 ScrollAwareAppBar 共享，监听滚动 offset
  final ScrollController _scrollController = ScrollController();

  /// Launcher 编辑态（长按模块或点页尾「编辑」进入）。
  bool _editing = false;

  /// 是否由本页持有「底部 chrome 让位」开关（见 [kPrimaryChromeSuppressed]）：
  /// 只复位自己置过的位，避免 dispose / 退出时误清别的页面持有者。
  bool _holdsChromeSuppression = false;

  /// 底部 Vibrant 悬浮工具栏「添加」按钮锚点：隐藏模块悬浮窗据此定位。
  final GlobalKey _addButtonKey = GlobalKey();

  /// 隐藏模块的撤销条。
  final ValueNotifier<M3EUndoRequest?> _undoRequest = ValueNotifier(null);

  /// Launcher 网格状态（拖拽会话），页面用 `Listener` 转发原始指针事件。
  final GlobalKey<DiscoverSectionsSliverState> _gridKey =
      GlobalKey<DiscoverSectionsSliverState>();

  /// 拖动/切形会话中锁住页面滚动：避免拖模块时页面跟着滚、目标槽位闪跳。
  ///
  /// 只靠 [NotificationListener] 拦截是没用的：滚动已经在指针移动时发生了，
  /// 通知只能阻止冒泡。这里把 true/false 交给 CustomScrollView 的 physics
  /// （[NeverScrollableScrollPhysics] ↔ null）：`Scrollable` 在布局阶段据此
  /// `setCanDrag(false)`，收起自己的拖拽识别器并取消进行中的 hold/drag
  /// （直接调 `setCanDrag` 会被框架断言拦下：只允许布局阶段）。
  /// 网格自己的边缘自动滚动走 `jumpTo`，不依赖用户拖拽，照常工作。
  final ValueNotifier<bool> _dragging = ValueNotifier(false);

  /// 轮播自动切换协调器：同一时刻只有当前视口内第一个可见轮播自动切卡。
  final DiscoverCarouselAutoPlayCoordinator _carouselAutoPlay =
      DiscoverCarouselAutoPlayCoordinator();

  /// 区块构建器提成稳定引用。
  ///
  /// 原先在 build 里写内联闭包 `sectionBuilder: (section) => switch ...`，
  /// 每次 `_DiscoverPageState.build` 都新建一份，导致 `DiscoverSectionsSliver`
  /// 的 `sectionBuilder` 参数每次都变。虽然子项有 KeyedSubtree key 能复用
  /// Element，但闭包本身的变化会让 SliverLayoutBuilder 的重建无法被
  /// 短路。提成字段后闭包只创建一次，减少滚动期间的无效重建。
  ///
  /// Launcher 化后网格仍按档位调用这个稳定闭包：整行档走完整内容，紧凑档
  /// （1×1 / 2×1 / 2×2）走轻量呈现，数据源相同、不新增请求。
  Widget _buildSection(DiscoverSection section) {
    // tv: 整行区块统一走「复用 AlbumCard 的 9 + 1 货架」（概念卡槽位同样处理）；
    // 5~8 等默认隐藏与排序仍由 sectionConfig 决定，只读顺序 / 显隐。
    if (kTvBuild) return _buildTvSection(section);
    // 概念卡片槽位：每张卡是一个独立可自定义的条目，按档位走整行/紧凑呈现。
    if (isConceptCardSection(section)) {
      final size = _sectionConfig.sizeOf(section);
      return _buildConceptCardSlot(section, size);
    }
    final size = _sectionConfig.sizeOf(section);
    if (size == DiscoverSectionSize.full) return _buildSectionFull(section);
    return _buildSectionMini(section, size);
  }

  Widget _buildTvSection(DiscoverSection section) {
    switch (section) {
      case DiscoverSection.personalFm:
        // 私人 FM 无对应二级页，保留现有独立卡片，不追加「查看全部」卡。
        return _buildPersonalFmSection();
      case DiscoverSection.daily:
        return _buildTvSongShelf(
          section: section,
          title: '每日推荐',
          selector: (_, kugou) => kugou.recommendSongs,
          detailKey: _dailyMoreKey,
          detailBuilder: (_) => const DailyRecommendDetailPage(),
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
        );
      case DiscoverSection.homeDiscover:
        return _buildTvSongShelf(
          section: section,
          title: '刷歌推荐',
          selector: (_, kugou) => kugou.homeDiscoverSongs,
          detailKey: _homeDiscoverMoreKey,
          detailBuilder: (_) => const HomeDiscoverDetailPage(),
          onPlay: (all, i) => _play(i),
        );
      case DiscoverSection.newSongs:
        return _buildTvSongShelf(
          section: section,
          title: '新歌速递',
          selector: (_, kugou) => kugou.newSongs,
          detailKey: _newSongMoreKey,
          detailBuilder: (_) => const NewSongDetailPage(),
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
        );
      case DiscoverSection.conceptNewSong:
        return _buildTvSongShelf(
          section: section,
          title: '概念新歌速递',
          leadingIcon: Icons.auto_awesome,
          selector: (_, kugou) => kugou.conceptNewSongs,
          detailKey: _conceptNewSongMoreKey,
          detailBuilder: (_) => const ConceptNewSongDetailPage(),
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
        );
      case DiscoverSection.newAlbums:
        return _buildTvAlbumShelf();
      case DiscoverSection.discoveryCards:
        return const SizedBox.shrink();
      case DiscoverSection.conceptCard1 ||
      DiscoverSection.conceptCard2 ||
      DiscoverSection.conceptCard3 ||
      DiscoverSection.conceptCard4 ||
      DiscoverSection.conceptCard5 ||
      DiscoverSection.conceptCard6 ||
      DiscoverSection.conceptCard7 ||
      DiscoverSection.conceptCard8 ||
      DiscoverSection.conceptCard9 ||
      DiscoverSection.conceptCard10:
        return _buildTvConceptCardShelf(section);
    }
  }

  /// TV 歌曲类区块货架：前 9 首映射为 [AlbumCard]，第 10 张为「查看全部」卡。
  Widget _buildTvSongShelf({
    required DiscoverSection section,
    required String title,
    required List<KugouSongDetail> Function(BuildContext, KugouProvider) selector,
    required GlobalKey detailKey,
    required WidgetBuilder detailBuilder,
    required void Function(List<Song> all, int index) onPlay,
    IconData? leadingIcon,
  }) {
    return Selector<KugouProvider, List<KugouSongDetail>>(
      selector: selector,
      builder: (context, details, _) {
        final loading = _loadingSections.contains(section) && details.isEmpty;
        if (loading) {
          return DiscoverSectionFadeSwap(
            title: title,
            loading: true,
            skeleton: const DiscoverSongCardsSkeleton(),
            content: const SizedBox.shrink(),
          );
        }
        final all = details.map((e) => e.toSong()).toList();
        if (all.isEmpty) return const SizedBox.shrink();
        final top = all.take(TvDiscoverShelf.maxContentCards).toList();
        _prefetchSectionArtwork([for (final s in top) s.artworkUri]);
        final items = <TvDiscoverShelfItem>[
          for (var i = 0; i < top.length; i++)
            TvDiscoverShelfItem(
              album: Album(
                id: 'tv-${section.name}-${top[i].id}-$i',
                name: top[i].displayName,
                artist: top[i].artist,
                artworkUri: top[i].artworkUri,
                songCount: 0,
              ),
              onTap: () => onPlay(all, i),
              onDoubleSelect: () => openFullPlayer(context),
              // tv: 卡片长按 / 菜单键提供显式收藏动作（不依赖触屏手势）。
              onLongSelect: () => _toggleOnlineFavorite(top[i]),
              onMenu: () => _toggleOnlineFavorite(top[i]),
            ),
        ];
        return _SectionBlock(
          title: title,
          leadingIcon: leadingIcon,
          child: TvDiscoverShelf(
            regionKey: 'tv/discover-${section.name}',
            items: items,
            onViewAll: () => _openSectionDetail(
              context,
              detailKey,
              detailBuilder,
            ),
          ),
        );
      },
    );
  }

  /// TV 新碟上架：专辑直接映射 [AlbumCard]；查看全部进入 [NewAlbumBrowsePage]。
  Widget _buildTvAlbumShelf() {
    return Selector<KugouProvider, List<KugouAlbumBrief>>(
      selector: (_, provider) => provider.topAlbums,
      builder: (context, briefs, _) {
        final loading =
            _loadingSections.contains(DiscoverSection.newAlbums) &&
            briefs.isEmpty;
        if (loading) {
          return const DiscoverSectionFadeSwap(
            title: '新碟上架',
            loading: true,
            skeleton: DiscoverSongCardsSkeleton(),
            content: SizedBox.shrink(),
          );
        }
        final albums = briefs.map((brief) => brief.toAlbum()).toList();
        final top = albums.take(TvDiscoverShelf.maxContentCards).toList();
        _prefetchSectionArtwork([for (final a in top) a.artworkUri]);
        return _SectionBlock(
          title: '新碟上架',
          child: top.isEmpty
              ? _buildInlineEmpty(context, '暂无新碟')
              : TvDiscoverShelf(
                  regionKey: 'tv/discover-newAlbums',
                  items: [
                    for (final album in top)
                      TvDiscoverShelfItem(
                        album: album,
                        onTap: () => AdaptiveNav.openDetail(
                          context,
                          (_) => AlbumDetailPage(album: album),
                        ),
                      ),
                  ],
                  onViewAll: () => _openSectionDetail(
                    context,
                    _newAlbumMoreKey,
                    (_) => const NewAlbumBrowsePage(),
                  ),
                ),
        );
      },
    );
  }

  /// TV 概念卡片槽位：同样走 9 + 1 货架，查看全部进入该卡详情页。
  Widget _buildTvConceptCardShelf(DiscoverSection slot) {
    final index = conceptCardIndex(slot);
    return Selector<KugouProvider, List<DiscoverCard>>(
      selector: (_, kugou) => kugou.discoverCards,
      builder: (context, cards, _) {
        final loading =
            _loadingSections.contains(DiscoverSection.discoveryCards) &&
            cards.isEmpty;
        if (loading) {
          return const DiscoverSectionFadeSwap(
            title: '概念卡片',
            loading: true,
            skeleton: DiscoverSongCardsSkeleton(),
            content: SizedBox.shrink(),
          );
        }
        if (index < 0 || index >= cards.length) return const SizedBox.shrink();
        final card = cards[index];
        final songs = card.songs.map((e) => e.toSong()).toList();
        final top = songs.take(TvDiscoverShelf.maxContentCards).toList();
        if (top.isEmpty) return const SizedBox.shrink();
        return _SectionBlock(
          title: card.title,
          child: TvDiscoverShelf(
            regionKey: 'tv/discover-${slot.name}',
            items: [
              for (var i = 0; i < top.length; i++)
                TvDiscoverShelfItem(
                  album: Album(
                    id: 'tv-${slot.name}-${top[i].id}-$i',
                    name: top[i].displayName,
                    artist: top[i].artist,
                    artworkUri: top[i].artworkUri,
                    songCount: 0,
                  ),
                  onTap: () => context
                      .read<PlayerProvider>()
                      .playOnlinePlaylist(songs, i),
                  onDoubleSelect: () => openFullPlayer(context),
                  onLongSelect: () => _toggleOnlineFavorite(top[i]),
                  onMenu: () => _toggleOnlineFavorite(top[i]),
                ),
            ],
            onViewAll: () => _openSectionDetail(
              context,
              _conceptCardMoreKeys[slot]!,
              (_) => DiscoverCardDetailPage(cardIndex: index),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSectionFull(DiscoverSection section) => switch (section) {
        DiscoverSection.personalFm => _buildPersonalFmSection(),
        DiscoverSection.daily => _buildDailySectionWidget(Theme.of(context).colorScheme),
        DiscoverSection.homeDiscover =>
          _buildHomeDiscoverSectionWidget(Theme.of(context).colorScheme),
        DiscoverSection.newSongs =>
          _buildNewSongSectionWidget(Theme.of(context).colorScheme),
        DiscoverSection.newAlbums => _buildNewAlbumSectionWidget(),
        DiscoverSection.conceptNewSong =>
          _buildConceptNewSongSectionWidget(Theme.of(context).colorScheme),
        // 组本身不再渲染内容；每张卡是独立槽位，见 _buildConceptCardSlot。
        DiscoverSection.discoveryCards => const SizedBox.shrink(),
        _ => const SizedBox.shrink(),
      };

  @override
  void dispose() {
    _releaseChromeSuppression();
    _greetingTimer?.cancel();
    _greetingProvider?.removeListener(_onGreetingNicknameChanged);
    _greetingNotePop.dispose();
    _greetingTextReveal.dispose();
    _greetingController.dispose();
    _scrollController.dispose();
    _carouselAutoPlay.dispose();
    _undoRequest.dispose();
    _dragging.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 配置必须先于数据加载完成：_loadAllData 依据 conceptCardsGroupVisible
      // 决定是否请求概念卡片，并发执行时配置还没读回（默认组隐藏），
      // 冷启动会静默漏掉概念卡片的请求，必须点一次编辑退出才补上。
      await _loadSectionConfig();
      if (!mounted) return;
      _initIfNeeded();
      _watchGreetingNickname();
    });
  }

  /// 昵称由 [KugouProvider] 在启动时异步拉取，在此之前胶囊不占位。
  void _watchGreetingNickname() {
    if (!mounted || _greetingShownThisLaunch) return;
    final provider = context.read<KugouProvider>();
    _greetingProvider = provider..addListener(_onGreetingNicknameChanged);
    _onGreetingNicknameChanged();
  }

  void _onGreetingNicknameChanged() {
    if (_greetingShownThisLaunch || !mounted) return;
    final provider = _greetingProvider;
    if (provider == null) return;
    final nickname = provider.isLoggedIn ? provider.userInfo?.nickname : null;
    if (nickname == null || nickname.isEmpty) return;
    if (_greetingNickname != nickname) {
      setState(() => _greetingNickname = nickname);
    }
    _maybeShowGreeting();
  }

  /// 弹出条件：昵称已拿到，且首屏内容已就绪（与 body 退出整页转圈同一判定）。
  /// 触发点有两个：昵称到达（[_onGreetingNicknameChanged]）与首屏加载收尾
  /// （[_initIfNeeded]/[_loadAllData]），谁后到谁点燃。
  void _maybeShowGreeting() {
    if (_greetingShownThisLaunch || !mounted) return;
    if (_greetingNickname.isEmpty) return;
    if (_isLoading && !_hasAnySectionData) return;
    _greetingShownThisLaunch = true;
    _greetingProvider?.removeListener(_onGreetingNicknameChanged);
    _greetingProvider = null;
    _greetingController.forward();
    _greetingTimer = Timer(_kGreetingDwell, _collapseGreeting);
  }

  void _collapseGreeting() {
    _greetingTimer = null;
    if (!mounted) return;
    _greetingController.reverse();
  }

  /// 恢复发现页区块的布局配置（顺序 / 显隐）
  Future<void> _loadSectionConfig() async {
    final config = await DiscoverSectionConfig.load();
    if (!mounted) return;
    setState(() => _sectionConfig = config);
  }

  /// 每天只自动加载一次：内存有数据且是同一天则跳过，否则拉取
  Future<void> _initIfNeeded() async {
    if (!mounted) return;
    final kugou = context.read<KugouProvider>();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    final lastDate = prefs.getString(_kDiscoverLastDateKey);
    final today = _todayString();
    if (kugou.hasLoadedDiscoverData && lastDate == today) {
      if (kugou.topAlbums.isEmpty) unawaited(kugou.getTopAlbum());
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _loadingSections.clear();
      });
      _markWindowsGlassContentReadyAfterPaint();
      _maybeShowGreeting();
      return;
    }
    if (lastDate != null && lastDate != today) {
      // 跨天：重置标志，让 _loadAllData 重新拉
      kugou.resetDiscoverLoadedFlag();
    }

    // KugouApiClient 的请求拦截器会等待当前 Rust 本地服务 ready（最多 8 秒），
    // 再对整页所有区块盲目重拉三轮只会重复请求，并额外把空骨架撑满 4 秒。
    // 首轮完成后交给区块展示结果，失败时由用户下拉刷新，不在页面层加固定重试等待。
    await _loadAllData();
  }

  String _todayString() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// 是否有任一主要发现分区数据就绪：用于首屏问候与整页错误兜底。
  /// 刷歌推荐（首页 /home/discover）也算一块：它进页面就能拿到首屏 4 首，
  /// 没有它的话只有每日推荐慢半拍时整个刷歌区会先空着。
  bool get _hasAnySectionData {
    final kugou = context.read<KugouProvider>();
    return kugou.recommendSongs.isNotEmpty ||
        kugou.personalFmSongs.isNotEmpty ||
        kugou.homeDiscoverSongs.isNotEmpty ||
        kugou.topAlbums.isNotEmpty;
  }

  Future<void> _trackSectionLoad(
    DiscoverSection section,
    Future<void> request,
  ) {
    return request.whenComplete(() {
      if (!mounted || !_loadingSections.contains(section)) return;
      setState(() => _loadingSections.remove(section));
      // 首个区块到达即可在帧末发出首屏信号，不必等全部慢请求结束。
      _markWindowsGlassContentReadyAfterPaint();
    });
  }

  void _markWindowsGlassContentReadyAfterPaint() {
    if (_windowsGlassContentReadyScheduled) return;
    _windowsGlassContentReadyScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final settled = !_isLoading && _loadingSections.isEmpty;
      if (_hasAnySectionData || settled) {
        markWindowsGlassFirstScreenReady();
      }
      _windowsGlassContentReadyScheduled = false;
    });
  }

  Future<void> _loadAllData() async {
    if (!mounted) return; // 页面已销毁则放弃，避免访问 context 触发 null check 崩溃
    final kugou = context.read<KugouProvider>();
    final hasExistingData = kugou.hasLoadedDiscoverData;
    // 私人 FM 不跟着刷新走。它背后是流式接口（`action=play`，「给我下一批」），
    // 每次请求返回的都是不同的一批歌，而发现页的 FM 卡片直接渲染列表第一首。
    // 跟着下拉刷新就会静默换掉卡上显示的、甚至正在播的那首歌：卡片与播放器
    // 脱钩（按钮翻回 ▶、收藏指向别的歌），而且刷新不传档位参数，服务端回落到
    // normal/0，用户停在「探索」「小众」时内容还会被换成「红心」档的。
    // 所以只在手上一首都没有时补一次，之后换歌只由用户自己触发
    // （切档位 / 完整 FM 页）。
    final needsPersonalFm = kugou.personalFmSongs.isEmpty;
    // 已有数据时直接展示，后台静默刷新
    if (!hasExistingData) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      // 首屏 FM 必须按用户保存的档位拉（默认档=红心，下标 0）：用无参首刷会走上游
      // 默认档，而 [PersonalFmSection] 挂载后还会按保存档位再拉一次（见其
      // _restoreStation），两次结果都写 _personalFmSongs，卡片内容当场翻一次。
      // 区块那边见列表非空即不再重拉。
      final savedFmStation = needsPersonalFm
          ? await PersonalFmWidgetActions.restoreStationIndex()
          : 0;
      // 概念版两个可选区块只有在被用户打开时才发请求：默认隐藏的情况下不产生
      // 任何额外网络请求（与「可选」语义一致）。
      final visibleSections = _sectionConfig.visible;
      final loading = <DiscoverSection>{
        DiscoverSection.daily,
        DiscoverSection.homeDiscover,
        DiscoverSection.newSongs,
        DiscoverSection.newAlbums,
        if (needsPersonalFm) DiscoverSection.personalFm,
        if (visibleSections.contains(DiscoverSection.conceptNewSong))
          DiscoverSection.conceptNewSong,
        if (_sectionConfig.conceptCardsGroupVisible)
          DiscoverSection.discoveryCards,
      };
      if (mounted) {
        setState(() {
          _loadingSections
            ..clear()
            ..addAll(loading);
        });
      }

      // 请求并行发起，各区块分别收起骨架，不让慢区块拖住已完成的区块。
      final reqs = <Future<void>>[
        _trackSectionLoad(
          DiscoverSection.daily,
          kugou.getRecommendDaily(forceRefresh: hasExistingData),
        ),
        // 默认档仍走无参首刷（action=login，按登录态出个性化批次）；非默认档按
        // 保存档位拉，与区块共用同一份 loadFm。列表空时才会走到这里。
        if (needsPersonalFm && savedFmStation == 0)
          _trackSectionLoad(
            DiscoverSection.personalFm,
            kugou.getPersonalFm(forceRefresh: true),
          ),
        if (needsPersonalFm && savedFmStation != 0)
          _trackSectionLoad(
            DiscoverSection.personalFm,
            PersonalFmWidgetActions.loadFm(kugou, kFmStations[savedFmStation]),
          ),
        // 刷歌推荐下拉只 forceRefresh、**不重置游标**：forceRefresh 在
        // getHomeDiscover 里的含义仅仅是绕过 5 分钟 TTL，游标（已消费条数）和
        // seen（已消费 hash，持久化在 HomeDiscoverProgressStore）都原样保留。
        // 刷歌的意义就是"每次点开/下拉都是没听过的"，重置游标等于把刚刷过的那
        // 几首原样端回来，用户会反复看见同一批歌，那还不如不放这个入口。
        _trackSectionLoad(
          DiscoverSection.homeDiscover,
          kugou.getHomeDiscover(forceRefresh: hasExistingData),
        ),
        // 新歌速递不参与「主要推荐数据是否可用」的判定。榜单为空时只收起本区块
        // 骨架并隐身，不阻止其它区块展示，也不把它记作发现页主要数据已加载。
        _trackSectionLoad(
          DiscoverSection.newSongs,
          kugou.getNewSongs(forceRefresh: hasExistingData),
        ),
        _trackSectionLoad(
          DiscoverSection.newAlbums,
          kugou.getTopAlbum(forceRefresh: hasExistingData),
        ),
        // 概念新歌速递：批次流，续拉在详情页触底完成。
        if (visibleSections.contains(DiscoverSection.conceptNewSong))
          _trackSectionLoad(
            DiscoverSection.conceptNewSong,
            kugou.getConceptNewSongs(forceRefresh: hasExistingData),
          ),
        // 概念发现卡片：歌曲类卡片聚合，下拉刷新整页触发重新请求。
        if (_sectionConfig.conceptCardsGroupVisible)
          _trackSectionLoad(
            DiscoverSection.discoveryCards,
            kugou.getDiscoverCards(forceRefresh: hasExistingData),
          ),
      ];
      await Future.wait(reqs);

      // 只有确实加载到数据时才标记为已加载
      final hasAnyData =
          kugou.recommendSongs.isNotEmpty || kugou.personalFmSongs.isNotEmpty;
      if (!mounted) return;
      if (hasAnyData) {
        kugou.markDiscoverLoaded();
        // 任何一次加载成功都把日期标记为今天
        final prefs = await SharedPreferences.getInstance();
        if (!mounted) return;
        await prefs.setString(_kDiscoverLastDateKey, _todayString());
      }
    } catch (e) {
      if (!mounted) return;
      _error = e.toString();
    }
    if (mounted) {
      setState(() {
        _isLoading = false;
        _loadingSections.clear();
      });
      _markWindowsGlassContentReadyAfterPaint();
      _maybeShowGreeting();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    // 卡片槽位数量跟随上游数据：没有对应卡片的槽位不进入网格，避免渲染空白整行
    // （测试里的 FakeKugou 无卡片数据，网格高度因此与改造前一致）。
    final cardCount = context.select<KugouProvider, int>((k) => k.discoverCards.length);
    final baseScrollPhysics =
        ScrollConfiguration.of(context).getScrollPhysics(context);
    // 加载中保留全部槽位（-1=不裁剪），让首帧能渲染骨架占位；数据到达后
    // loading 收起，再按实际卡片数裁剪掉没有数据的槽位。
    final cardsLoading =
        _loadingSections.contains(DiscoverSection.discoveryCards) && cardCount == 0;
    final sectionConfig = _sectionConfig.withAvailableCardCount(
      cardsLoading ? -1 : cardCount,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        // 大屏自适应内容列居中后左右留白（手机/窄面板为 0）：顶栏标题跟随
        // 同一内容列 + 区块视觉内边距，与内容左缘对齐。
        final sideGutter = constraints.maxWidth.isFinite
            ? (constraints.maxWidth -
                    ContentWidth.resolveWidth(context, constraints.maxWidth)) /
                2
            : 0.0;
        return PopScope(
      // Launcher 编辑态：返回键先退出编辑态，不离开页面。
      canPop: !_editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _editing) _exitEditing();
      },
      child: Scaffold(
      // 液态玻璃：内容滚到顶栏下，顶栏渐变遮罩才有内容可透出。
      // TV 主壳已有两层顶栏，不再重复挂页面标题行（去大字与多余顶部留白）。
      extendBodyBehindAppBar: !kTvBuild && appBarFloats(context),
      appBar: kTvBuild ? null : ScrollAwareAppBar(
        title: '发现',
        tabId: 'discover',
        scrollController: _scrollController,
        // 顶栏标题视觉左缘对齐内容首列：区块自带内边距 16。
        titleSpacing: sideGutter + AppSpacing.lg,
        // 公开版偏好：无壁纸时顶部恒为不透明 surface（文字区稳定）；
        // 有壁纸时顶栏完全透明，壁纸透出与页面主体透明度上下一致
        opaque: true,
        titleTrailing: _buildGreetingPill(colorScheme),
        // tv: 顶栏已有全局搜索入口，听歌识曲移到 TV 顶栏最右上角；发现页
        // 不再保留自己的一排搜索 / 识曲按钮，避免重复入口。
        actions: kTvBuild ? const <Widget>[] : [
          _buildActionIcon(
            icon: Icons.search,
            tooltip: '搜索',
            // 页面形态（非搜索 tab）也要能出双栏：包 TwoPanePage 让详情入口有
            // 面板作用域可分派；窄屏由 TwoPanePage 内部退化成单栏整屏，手机不变。
            onPressed: () => _openSearch(context),
          ),
          // 听歌识曲：依赖 Android 端麦克风采集 + RMS 分析链路，
          // 桌面端点了只会进到一个不工作的页面，故整块隐藏。
          if (supportsSongRecognition)
            Padding(
              padding: const EdgeInsets.only(right: _kActionTrailingGap),
              child: KeyedSubtree(
                key: _recognitionActionKey,
                child: _buildActionIcon(
                  icon: Icons.mic_outlined,
                  tooltip: '听歌识曲',
                  onPressed: () => _openRecognition(context),
                ),
              ),
            ),
        ],
      ),
      body: Stack(
        children: [
          ContentWidth(
        child: Md3PullToRefresh(
        // 编辑态禁用下拉刷新：普通下拉仍是滚动，不触发整页刷新。
        enabled: !_editing,
        onRefresh: _loadAllData,
        // 冷启动骨架：加载期不再用整页转圈顶替区块，而是每个区块各自渲染
        // 同构骨架（带倾斜扫光）；请求完成时各自收起骨架，数据到达后淡入替换。
        // Future.wait 仍用于整页加载标记，但不再让慢区块拖住已完成区块的骨架。
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            _carouselAutoPlay.handleScroll(notification);
            return false;
          },
          child: Listener(
            // 拖动是原始指针会话：模块换位/占位替换时手势不中断。
            behavior: HitTestBehavior.translucent,
            onPointerDown: _editing
                ? (e) => _gridKey.currentState?.handlePointerDown(e)
                : null,
            onPointerMove: _editing
                ? (e) => _gridKey.currentState?.handlePointerMove(e)
                : null,
            onPointerHover: _editing
                ? (e) => _gridKey.currentState?.handlePointerHover(e)
                : null,
            onPointerUp: _editing
                ? (e) => _gridKey.currentState?.handlePointerUp(e)
                : null,
            onPointerCancel: _editing
                ? (e) => _gridKey.currentState?.handlePointerCancel(e)
                : null,
            child: ValueListenableBuilder<bool>(
              valueListenable: _dragging,
              builder: (context, dragging, _) => CustomScrollView(
              key: _carouselAutoPlay.viewportKey,
              controller: _scrollController,
              // TV：货架按整行懒加载，Dpad 触底找下一行时会连续滚动几步；
              // 放大缓存窗口，避免当前焦点所在货架在滚动过程中被回收导致失焦。
              // 低内存设备（RAM < 2GB 档位）：非 TV 不留缓存窗口，只挂载视口内卡片；
              // TV 保留约一个货架高度（400px）预挂载下一货架，保证遥控下键仍有焦点目标。
              scrollCacheExtent: isLowMemoryDevice
                  ? (kTvBuild
                      ? const ScrollCacheExtent.pixels(400)
                      : const ScrollCacheExtent.pixels(0))
                  : (kTvBuild
                      ? const ScrollCacheExtent.pixels(1600)
                      : null),
              // 排序拖动/外形把手会话中禁掉 Scrollable 自带拖拽，避免主指针带滚页面；
              // 第二根手指由网格转成独立 ScrollPosition 拖拽，仍能正常滚动。
              physics: dragging
                  ? _EditDragScrollPhysics(parent: baseScrollPhysics)
                  : baseScrollPhysics,
          slivers: [
            // 液态玻璃：顶栏浮在内容上（extendBodyBehindAppBar），
            // CustomScrollView 不会自动消费 padding，这里显式补顶栏高度，
            // 首屏内容才不会钻到状态栏 / 标题下面。内衬在 State 级取
            // （页面 context，Scaffold 之上），与 charts 页同口径含 2×遮罩
            // overhang：首屏从遮罩完全透明处开始，不被栏底渐隐区压暗。
            SliverToBoxAdapter(
              child: SizedBox(height: _glassTopInset),
            ),
            DiscoverSectionsSliver(
              key: _gridKey,
              config: sectionConfig,
              onEdit: _enterEditing,
              editing: _editing,
              onEditingDone: _exitEditing,
              onManage: _showSectionEditor,
              onConfigChanged: _updateSectionConfig,
              onHide: _hideSectionWithUndo,
              onDragActiveChanged: (active) => _dragging.value = active,
              scrollController: _scrollController,
              // 编辑态「添加」按钮已迁到页面底部 Vibrant 悬浮工具栏：锚点 key
              // 由本页持有并传入，隐藏模块悬浮窗据此定位。
              addButtonKey: _addButtonKey,
              // 只在「全部拉完仍一首都没有」时整页兜底；加载中（含三轮重试
              // 间隙）由骨架占位，不让错误态在重试间隙抢显示。
              status: _error != null && !_isLoading && !_hasAnySectionData
                  ? _buildError(colorScheme)
                  : null,
              sectionBuilder: _buildSection,
            ),
            // 液态玻璃：底部让出悬浮 Dock 与悬浮播放器的高度，
            // 末项滚到底时不会被它们压住。
            SliverToBoxAdapter(
              child: SizedBox(height: glassBottomContentInset(context)),
            ),
          ],
        ),
              ),
            ),
          ),
        ),
        ),
          // 编辑态底部 Vibrant 悬浮工具栏（非 TV）：主操作「完成」+ 添加 /
          // 恢复默认 / 模块设置；期间底栏与播放条经 [kPrimaryChromeSuppressed]
          // 让位。宽屏按 480 居中，与网页样机 / 其它浮层同宽。
          if (!kTvBuild && _editing)
            Positioned(
              left: AppSpacing.lg,
              right: AppSpacing.lg,
              bottom: MediaQuery.viewPaddingOf(context).bottom + AppSpacing.md,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: M3EFloatingToolbar(
                    semanticLabel: '编辑模式',
                    label: '编辑模式',
                    primaryLabel: '完成',
                    primaryIcon: Icons.check,
                    primaryKey: const ValueKey('discover-edit'),
                    onPrimary: _exitEditing,
                    actions: <M3EFloatingToolbarAction>[
                      M3EFloatingToolbarAction(
                        icon: Icons.add_circle_outline,
                        tooltip: '添加',
                        anchorKey: _addButtonKey,
                        widgetKey: const ValueKey('discover-add-module'),
                        onPressed: () =>
                            _gridKey.currentState?.showAddModulePopover(),
                      ),
                      M3EFloatingToolbarAction(
                        icon: Icons.restore,
                        tooltip: '恢复默认',
                        widgetKey: const ValueKey('discover-reset-default'),
                        onPressed: () {
                          _confirmResetToDefaults();
                        },
                      ),
                      M3EFloatingToolbarAction(
                        icon: Icons.tune,
                        tooltip: '模块设置',
                        widgetKey: const ValueKey('discover-manage'),
                        onPressed: _showSectionEditor,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          M3EUndoPillHost(request: _undoRequest),
        ],
      ),
      ),
    );
      },
    );
  }

  /// 编辑态「恢复默认」二次确认：重置会覆盖排序 / 显隐 / 尺寸档位 / 卡片形态，
/// 不能一键误触；确认后才交给网格 State 落盘。
  ///
  /// 弹窗统一走 [showGlassConfirmDialog]：液态玻璃开启时自动换成 prism
  /// 玻璃对话框（折射面板 + iOS 弹性入场 + 当前主题遮罩），关闭时保持
  /// Material `AlertDialog`，与全站确认弹窗同一适配口径。
  Future<void> _confirmResetToDefaults() async {
    final confirmed = await showGlassConfirmDialog(
      context: context,
      title: '恢复默认布局？',
      content:
          '将把发现页的模块排序、显隐状态、尺寸档位和卡片样式全部恢复为默认设置，当前自定义布局会被覆盖。',
      confirmText: '恢复默认',
      filled: false,
    );
    if (confirmed != true || !mounted) return;
    _gridKey.currentState?.resetToDefaults();
  }

  /// 进入 Launcher 编辑态：暂停轮播自动切换，屏蔽模块内交互。
  ///
  /// 手机端排序/显隐/档位/外形全部由编辑态承担（长按拖拽 + ⋯ 菜单），
  /// 旧底部管理弹层已移除。TV 端遥控器不适合页面拖拽：仍打开 TV 专用
  /// 管理弹层（见 [_showSectionEditor]）。
  void _enterEditing() {
    if (kTvBuild) {
      _showSectionEditor();
      return;
    }
    if (_editing) return;
    setState(() => _editing = true);
    _carouselAutoPlay.setPaused(true);
    // 底部 chrome（底栏 + 播放条）让位给 Vibrant 悬浮工具栏：走既有 500ms 收起通道。
    _holdChromeSuppression();
  }

  /// 退出编辑态。
  void _exitEditing() {
    if (!_editing) return;
    setState(() => _editing = false);
    _carouselAutoPlay.setPaused(false);
    _releaseChromeSuppression();
  }

  void _holdChromeSuppression() {
    if (_holdsChromeSuppression) return;
    _holdsChromeSuppression = true;
    kPrimaryChromeSuppressed.value = true;
  }

  void _releaseChromeSuppression() {
    if (!_holdsChromeSuppression) return;
    _holdsChromeSuppression = false;
    kPrimaryChromeSuppressed.value = false;
  }

  /// 隐藏模块并弹出撤销条；撤销恢复原配置。
  void _hideSectionWithUndo(
    DiscoverSection section,
    DiscoverSectionConfig previous,
  ) {
    final next = previous.toggle(section);
    _updateSectionConfig(next);
    _undoRequest.value = M3EUndoRequest(
      label: '已隐藏${section.label}',
      onUndo: () {
        if (!mounted) return;
        _updateSectionConfig(previous);
      },
      onConfirm: () {},
    );
  }

  Future<void> _updateSectionConfig(DiscoverSectionConfig config) async {
    if (!mounted) return;
    setState(() => _sectionConfig = config);
    try {
      await config.save();
    } catch (_) {
      showToast('保存发现页布局失败');
    }
  }

  /// TV 端专用管理弹层（M3E 线性排序 + 开关）：遥控器不适合页面拖拽，
  /// TV 仍走旧弹层；手机端该入口已移除（编辑态 ⋯ 菜单承担全部自定义）。
  void _showSectionEditor() {
    showGlassM3EModalSheet(
      context: context, isScrollControlled: true, showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: discoverSectionManagerSheetHeight(MediaQuery.sizeOf(ctx).height),
          child: DiscoverSectionManager(config: _sectionConfig, onChanged: _updateSectionConfig),
        ),
      ),
    );
  }

  /// 区块「骨架 → 真实内容」的淡入替换见 [DiscoverSectionFadeSwap]
  /// （discover_skeleton.dart）：冷启动首刷期间空数据区块渲染同构骨架
  /// （带倾斜扫光），数据到达后整块淡入换成真实内容。

  /// 新碟与新歌速递默认并排；「卡片发现UI」开启时改为大卡片轮播，
  /// 关闭时保持原来的小封面列表，复用浏览页和 Hero ID。
  Widget _buildNewAlbumSectionWidget() => Selector<KugouProvider, List<KugouAlbumBrief>>(
        selector: (_, provider) => provider.topAlbums,
        builder: (context, briefs, _) {
          final albums = briefs.map((brief) => brief.toAlbum()).toList();
          final firstId = firstIndexById([for (final album in albums) album.id]);
          final cardUi = _sectionConfig.cardUiFor(DiscoverSection.newAlbums);
          return DiscoverSectionFadeSwap(
              title: '新碟上架',
              loading: _loadingSections.contains(DiscoverSection.newAlbums) &&
                  albums.isEmpty,
              skeleton: cardUi
                  ? const DiscoverSongCardsSkeleton()
                  : const DiscoverAlbumGridSkeleton(),
              content: _SectionBlock(
                title: '新碟上架',
                trailing: KeyedSubtree(
                  key: _newAlbumMoreKey,
                  child: AppIconButton(
                    // a11y: 区块「查看更多」入口缺名字。
                    tooltip: '查看全部新碟上架',
                    onPressed: () => _openSectionDetail(
                      context,
                      _newAlbumMoreKey,
                      (_) => const NewAlbumBrowsePage(),
                    ),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ),
                child: albums.isEmpty
                    ? _buildInlineEmpty(context, '暂无新碟')
                    : cardUi
                        ? _buildNewAlbumCards(albums)
                        : CompactAlbumGrid(
                            albums: albums,
                            // 4 个（原 8）且强制单列 = 4 行。
                            // 宽屏这一块与「新歌速递」（4 行单列）并排；若按宽度
                            // 自适应成 2 列，4 个只排 2 行，右半边空一大块、与邻居
                            // 参差不齐（用户指出过）。完整列表在标题右侧「›」里。
                            maxItems: 4,
                            columns: 1,
                            // 行尾收藏按钮：与歌曲行的红心同规格（44 触控盒、18 图标、
                            // 已收藏用 error 色实心）。状态走本地缓存，列表不为画一颗心
                            // 去请求服务端。
                            favoriteBuilder: (ctx, album) =>
                                AlbumFavoriteButton(album: album),
                            heroTags: [for (var i = 0; i < albums.length; i++)
                              firstId[albums[i].id] == i ? albumCoverHeroTag(albums[i].id) : null],
                            regionKey: 'tv/discover-new-albums',
                            onTap: (index) => AdaptiveNav.openDetail(context,
                                (_) => AlbumDetailPage(album: albums[index])),
                          ),
              ),
            );
        },
      );

  /// 「卡片发现UI」下的新碟上架：复用发现页的大卡片轮播。
  ///
  /// 专辑本身不可直接播放，卡片上的「播放」按该专辑拉取曲目并从第一首起播；
  /// 右侧红心走 [AlbumFavoriteButton]，与列表形态的收藏口径一致。
  /// 与其它区块一致只渲染前 10 张，全量在标题右侧「›」的浏览页里。
  Widget _buildNewAlbumCards(List<Album> albums) {
    final top = albums.take(10).toList();
    // 数据到达即预热首屏封面，滚入视野时命中缓存
    _prefetchSectionArtwork([for (final album in top) album.artworkUri]);
    final displaySongs = [
      for (final album in top)
        Song(
          id: 'album-${album.id}',
          title: album.name,
          artist: album.artist,
          album: album.name,
          duration: Duration.zero,
          artworkUri: album.artworkUri,
          isOnline: true,
        ),
    ];
    return DiscoverSongCarousel(
      songs: displaySongs,
      regionKey: 'discover-newalbum-carousel',
      autoPlayCoordinator: _carouselAutoPlay,
      onPlay: (index) => _playAlbumFirstSong(top[index]),
      favoriteActionBuilder: (context, index, onToggle) {
        final cs = Theme.of(context).colorScheme;
        return AlbumFavoriteButton(
          album: top[index],
          builder: (context, collected, toggle) => DiscoverPressableSegment(
            background: collected
                ? cs.primary
                : cs.primary.withValues(alpha: 0.85),
            onPressed: toggle,
            child: Icon(
              collected ? Icons.favorite : Icons.favorite_border,
              size: 22,
            ),
          ),
        );
      },
      onSeeMore: () => _openSectionDetail(
        context,
        _newAlbumMoreKey,
        (_) => const NewAlbumBrowsePage(),
      ),
    );
  }

  /// 播放专辑第一首：先拉完整曲目，再从 0 起播。
  Future<void> _playAlbumFirstSong(Album album) async {
    if (_albumPlayPending) return;
    _albumPlayPending = true;
    try {
      final result = await KugouApiClient().getAlbumSongsAll(album.id);
      final songs = result?.songs.map((e) => e.toSong()).toList() ?? <Song>[];
      if (!mounted) return;
      if (songs.isEmpty) {
        showToast('专辑暂无歌曲');
        return;
      }
      await context.read<PlayerProvider>().playOnlinePlaylist(songs, 0);
    } catch (_) {
      if (mounted) showToast('播放失败，请重试');
    } finally {
      _albumPlayPending = false;
    }
  }

  String _getGreeting() {
    final h = DateTime.now().hour;
    if (h < 6) return '夜深了';
    if (h < 12) return '早上好';
    if (h < 14) return '中午好';
    if (h < 18) return '下午好';
    return '晚上好';
  }

  Widget _buildError(ColorScheme cs) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.cloud_off,
              size: 48,
              color: cs.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const Gap(AppSpacing.md),
            Text(
              '加载失败',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            const Gap(AppSpacing.sm),
            Text(
              _error!,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const Gap(AppSpacing.lg),
            FilledButton.tonal(
              onPressed: _loadAllData,
              child: const Text('重试'),
            ),
          ],
        ),
      ),
    );
  }

  /// 三个参数缺一不可：`constraints` 定按钮尺寸，`padding` 让 24dp 的图标塞得进
  /// 36dp 的框，`visualDensity` 改的是 MD3 垫在外面那层 48dp 的布局尺寸——不动它
  /// 按钮画小了、占位照旧。
  Widget _buildActionIcon({
    required IconData icon,
    required VoidCallback onPressed,
    required String tooltip,
  }) {
    return AppIconButton(
      visualDensity: const VisualDensity(horizontal: -3, vertical: -2),
      constraints: const BoxConstraints.tightFor(
        width: _kActionButtonWidth,
        height: _kActionButtonHeight,
      ),
      // horizontal 只能是 6，**不能换成 AppSpacing.sm(8)**：
      // 按钮外框被 constraints 钉死 36 宽，padding 16 时留给 24dp 图标的
      // 布局宽只剩 20（原先 12 → 正好 24）。换成 8 会把图标挤变形。
      // vertical 8 会被 visualDensity 的 dy 抵消，渲染上等于 0。
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      icon: Icon(icon),
      // a11y: 顶栏图标没有 tooltip 时读屏只念「按钮」，盲人分不清搜索与识曲。
      tooltip: tooltip,
      onPressed: onPressed,
    );
  }

  /// 问候胶囊，紧跟在顶栏标题右边。弹出分两拍：先浮现圆底音符（此时胶囊
  /// 宽 = 高 = [_kGreetingPillSize]，是一颗标准正圆），再自左向右延展出文字；
  /// 收回按同一规格镜像（文字自右向左逐字渐隐收窄，最后音符吸入）。
  /// 出现 / 消失整体带「上浮 / 下潜」位移 + 渐变的组合（见 Transform.translate）。
  /// 速度曲线见 [_greetingNotePop] / [_greetingTextReveal]。
  ///
  /// 两端始终保持半圆的关键：收窄作用在胶囊**内部**的文字段
  /// （ClipRect + Align.widthFactor），胶囊本体（StadiumBorder）随内容自然
  /// 变宽；若从外面对整颗胶囊平裁，会把右端切成一条平边。
  ///
  /// 宽度上限由标题区剩下的宽度决定（见 [ScrollAwareAppBar.titleTrailing]），
  /// 顶格时由 ellipsis 收尾。
  Widget _buildGreetingPill(ColorScheme cs) {
    final tt = Theme.of(context).textTheme;
    final textStyle = tt.labelLarge?.copyWith(fontWeight: FontWeight.w600);
    final contentColor = cs.onPrimaryContainer;
    return AnimatedBuilder(
      animation: _greetingController,
      builder: (context, _) {
        // easeOutBack 的回冲段会越过 1，透明度必须收在 [0,1]；
        // 缩放保留回冲（>1 的 pop），只挡住 easeInBack 收回时的负值段。
        final noteRaw = _greetingNotePop.value;
        final note = noteRaw.clamp(0.0, 1.0);
        final noteScale = 0.4 + 0.6 * noteRaw.clamp(0.0, 1.2);
        final reveal = _greetingTextReveal.value;
        final chars = '${_getGreeting()}，$_greetingNickname'.characters.toList();
        // 音符浮现前整颗胶囊不可见，但仍占位一颗正圆的宽度，
        // 避免弹出瞬间标题向右跳。
        return Opacity(
          opacity: note,
          // 上浮出现 / 下潜消失：随音符浮现从下方浮起到位，收回时镜像下沉。
          child: Transform.translate(
            offset: Offset(0, (1 - note) * _kGreetingFloat),
            child: Container(
              decoration: ShapeDecoration(
                color: cs.primaryContainer,
                shape: const StadiumBorder(),
              ),
              // 胶囊高度由音符正方块唯一决定：文字宽为 0 时是一颗标准正圆，
              // 与文字字号/行高解耦；文字变宽后左右两端仍是半圆。
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: _kGreetingPillSize,
                    height: _kGreetingPillSize,
                    child: Center(
                      child: Transform.scale(
                        scale: noteScale,
                        child: Icon(
                          Icons.music_note,
                          size: AppCapsule.badgeIcon,
                          color: contentColor,
                        ),
                      ),
                    ),
                  ),
                  Flexible(
                    child: ClipRect(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: reveal,
                        child: Padding(
                          // 左 2：音符方块本身已带 (32-16)/2 = 8 的内边距，
                          // 补 2 让音符与文字的视觉间距与右侧 12 内边距均衡。
                          // 两个值都取 AppCapsule，与顶栏尾部胶囊、音质徽章同一套。
                          padding: const EdgeInsets.only(
                            left: AppCapsule.labelLeftPad,
                            right: AppCapsule.labelRightPad,
                          ),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                for (var i = 0; i < chars.length; i++)
                                  TextSpan(
                                    text: chars[i],
                                    style: TextStyle(
                                      color: contentColor.withValues(
                                        alpha: labelCharAlpha(
                                          reveal,
                                          i,
                                          chars.length,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textStyle,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPersonalFmSection() {
    final section = PersonalFmSection(
      coverShape: _sectionConfig.shapeOf(DiscoverSection.personalFm),
      coverRotation: _sectionConfig.rotationOf(DiscoverSection.personalFm),
      // FM 自带 16dp 内边距（槽位不再叠加）：矩形网格按同一 16dp 页边距收进，
      // 网格总宽度与 FM 卡片视觉对齐。
      horizontalInset: 16,
    );
    if (!kTvBuild) return section;
    // tv: FM 卡片内含多个可聚焦控件（收藏/播放/档位/歌曲封面），必须作为
    // 独立 DpadRegion，否则它们直接挂在发现页外层 tab 区域里：dpad 的
    // 「同区域优先」会一直在 FM 控件与页尾「编辑」之间切换，永远不把焦点
    // 交给下面嵌套的货架区域。独立成区后从 FM ↓ 出区即可进入货架。
    return DpadRegion(
      memoryKey: 'tv/discover-fm-card',
      verticalEdge: DpadEdgeBehavior.leave,
      horizontalEdge: DpadEdgeBehavior.leave,
      child: section,
    );
  }

  /// 紧凑档（1×1 / 2×1 / 2×2）的轻量呈现。
  ///
  /// 数据源与整行档完全相同（同一 Provider 字段），不新增任何网络请求；
  /// 点击行为走与整行档一致的入口（起播 / 打开详情）。
  Widget _buildSectionMini(DiscoverSection section, DiscoverSectionSize size) {
    switch (section) {
      case DiscoverSection.personalFm:
        // 私人 FM 只允许整行档（allowedSizes 已约束），不会走到紧凑呈现。
        return const SizedBox.shrink();
      case DiscoverSection.daily:
        return _buildSongListMini(
          section: section,
          size: size,
          selector: (_, kugou) => kugou.recommendSongs,
          title: '每日推荐',
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
          onOpenAll: () => _openSectionDetail(
            context,
            _dailyMoreKey,
            (_) => const DailyRecommendDetailPage(),
          ),
        );
      case DiscoverSection.homeDiscover:
        return _buildSongListMini(
          section: section,
          size: size,
          selector: (_, kugou) => kugou.homeDiscoverSongs,
          title: '刷歌推荐',
          onPlay: (all, i) => _play(i),
          onOpenAll: () => _openSectionDetail(
            context,
            _homeDiscoverMoreKey,
            (_) => const HomeDiscoverDetailPage(),
          ),
        );
      case DiscoverSection.newSongs:
        return _buildSongListMini(
          section: section,
          size: size,
          selector: (_, kugou) => kugou.newSongs,
          title: '新歌速递',
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
          onOpenAll: () => _openSectionDetail(
            context,
            _newSongMoreKey,
            (_) => const NewSongDetailPage(),
          ),
        );
      case DiscoverSection.conceptNewSong:
        return _buildSongListMini(
          section: section,
          size: size,
          selector: (_, kugou) => kugou.conceptNewSongs,
          title: '概念新歌速递',
          onPlay: (all, i) => context
              .read<PlayerProvider>()
              .playOnlinePlaylist(all, i),
          onOpenAll: () => _openSectionDetail(
            context,
            _conceptNewSongMoreKey,
            (_) => const ConceptNewSongDetailPage(),
          ),
        );
      case DiscoverSection.newAlbums:
        return _buildNewAlbumsMini(size);
      case DiscoverSection.discoveryCards:
        // 组本身不再渲染内容；每张卡是独立槽位，已在 _buildSection 提前分发。
        return const SizedBox.shrink();
      case DiscoverSection.conceptCard1 || DiscoverSection.conceptCard2 ||
      DiscoverSection.conceptCard3 || DiscoverSection.conceptCard4 ||
      DiscoverSection.conceptCard5 || DiscoverSection.conceptCard6 ||
      DiscoverSection.conceptCard7 || DiscoverSection.conceptCard8 ||
      DiscoverSection.conceptCard9 || DiscoverSection.conceptCard10:
        // 槽位在 _buildSection 已提前分发；这里仅为 switch 穷尽。
        return const SizedBox.shrink();
    }
  }

  /// 玻璃态顶部内衬（页面 context，Scaffold 之上取）：顶栏总高 + 1×遮罩
  /// overhang。State 级取值避免 body 子树 MediaQuery 遮蔽（Scaffold 给
  /// body 注入的 padding 改写会让 viewPadding.top 读空）。overhang 取单倍
  /// 而非 WithMask 的双倍：首行直接从遮罩渐隐区边缘开始，留白感减半，
  /// 仍不被顶栏压住。
  double get _glassTopInset =>
      kTvBuild
          ? 0.0
          : glassTopContentInset(context) +
              (glassAppBarFloats() ? kGlassTopOverhang : 0);

  bool _sectionLoading(DiscoverSection section) =>
      _loadingSections.contains(section);

  Widget _buildSongListMini({
    required DiscoverSection section,
    required DiscoverSectionSize size,
    required List<KugouSongDetail> Function(BuildContext, KugouProvider) selector,
    required String title,
    required void Function(List<Song> all, int index) onPlay,
    required VoidCallback onOpenAll,
  }) {
    return Selector<KugouProvider, ({List<Song> songs, String? cover, String? songId, bool playing})>(
      selector: (_, kugou) {
        final details = selector(context, kugou);
        final all = details.map((e) => e.toSong()).toList();
        final first = all.isEmpty ? null : all.first;
        final player = context.read<PlayerProvider>();
        return (
          songs: all,
          cover: first?.artworkUri,
          songId: first?.id,
          playing: first != null && player.currentSong?.id == first.id && player.isPlaying,
        );
      },
      builder: (context, data, _) {
        final songs = data.songs;
        final first = songs.isEmpty ? null : songs.first;
        return DiscoverMiniCard(
          title: title,
          subtitle: first?.title,
          artworkUri: data.cover,
          songId: data.songId,
          size: size,
          playing: data.playing,
          loading: _sectionLoading(section) && songs.isEmpty,
          emptyText: songs.isEmpty ? '暂无内容' : null,
          onTap: onOpenAll,
          onPlay: first == null ? null : () => onPlay(songs, 0),
        );
      },
    );
  }

  Widget _buildNewAlbumsMini(DiscoverSectionSize size) {
    return Selector<KugouProvider, List<KugouAlbumBrief>>(
      selector: (_, provider) => provider.topAlbums,
      builder: (context, briefs, _) {
        final albums = briefs.map((brief) => brief.toAlbum()).toList();
        final first = albums.isEmpty ? null : albums.first;
        return DiscoverMiniCard(
          title: '新碟上架',
          subtitle: first?.name,
          artworkUri: first?.artworkUri,
          size: size,
          icon: Icons.album_outlined,
          loading: _sectionLoading(DiscoverSection.newAlbums) && albums.isEmpty,
          emptyText: albums.isEmpty ? '暂无新碟' : null,
          onTap: () => AdaptiveNav.openDetail(
            context,
            (_) => const NewAlbumBrowsePage(),
          ),
        );
      },
    );
  }

  /// 列表形态的歌曲行（「卡片发现UI」关闭时使用）。
  ///
  /// 与卡片化之前的形态一致：[SongListItem] 自带正在播高亮、收藏与更多菜单；
  /// 右侧只留收藏，时长对「挑几首听」没有参考价值。
  Widget _buildSongRows(List<Song> songs, {required ValueChanged<int> onTap}) {
    return Padding(
      // SongListItem 自带 horizontal 10 的内边距，补 6 凑成与其他区块一致的 16dp 页边距。
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        children: [
          for (var i = 0; i < songs.length; i++)
            SongListItem(
              song: songs[i],
              showDuration: false,
              trailingActions: SongTrailingActions.favoriteOnly,
              onTap: () => onTap(i),
            ),
        ],
      ),
    );
  }

  /// 每日推荐：「卡片发现UI」开启时横滑轮播（前 10 首），关闭时为原来的
  /// 竖排前四首列表（[SongListItem]，带正在播高亮与收藏）。
  ///
  /// 全部仍在标题右侧的 `›` 里。
  Widget _buildDailySectionWidget(ColorScheme cs) {
    return Selector<KugouProvider, List<KugouSongDetail>>(
      selector: (_, kugou) => kugou.recommendSongs,
      builder: (context, songs, _) {
        final all = songs.map((e) => e.toSong()).toList();
        final top = all.take(10).toList();
        final cardUi = _sectionConfig.cardUiFor(DiscoverSection.daily);
        // 打开详情页的闭包：标题右侧 › 与末页左拉「松手查看更多」共用同一入口
        void openDetail() => _openSectionDetail(
              context,
              _dailyMoreKey,
              (_) => const DailyRecommendDetailPage(),
            );
        // 数据到达即预热首屏封面：滚入视野时命中缓存、首帧有图
        if (cardUi) _prefetchSectionArtwork([for (final s in top) s.artworkUri]);
        return DiscoverSectionFadeSwap(
            title: '每日推荐',
            loading: _loadingSections.contains(DiscoverSection.daily) &&
                songs.isEmpty,
            skeleton: cardUi
                ? const DiscoverSongCardsSkeleton()
                : const DiscoverSongRowsSkeleton(),
            content: songs.isEmpty
                // 加载结束仍一首都没有：保持原隐身行为（淡出后塌成 0 高）。
                ? const SizedBox.shrink()
                : _SectionBlock(
                    title: '每日推荐',
                    trailing: KeyedSubtree(
                      key: _dailyMoreKey,
                      child: cardUi
                          ? SectionSplitEntry(
                              // 播放全部：从第一首起播整个每日推荐列表
                              onPlayAll: () => context
                                  .read<PlayerProvider>()
                                  .playOnlinePlaylist(all, 0),
                              // 进入全部：原 `›` 的详情页入口
                              onOpenAll: openDetail,
                            )
                          : AppIconButton(
                              tooltip: '查看全部每日推荐',
                              onPressed: openDetail,
                              icon: const Icon(Icons.chevron_right),
                            ),
                    ),
                    child: cardUi
                        ? DiscoverSongCarousel(
                            songs: top,
                            regionKey: 'discover-daily-carousel',
                            autoPlayCoordinator: _carouselAutoPlay,
                            // 起播只由卡片内「播放」按钮触发
                            onPlay: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                            onFavoriteToggle: (i) =>
                                _toggleOnlineFavorite(top[i]),
                            // 末页左拉达到阈值松手：进同一详情页
                            onSeeMore: openDetail,
                          )
                        : _buildSongRows(
                            all.take(4).toList(),
                            onTap: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                          ),
                  ),
          );
      },
    );
  }

  /// 刷歌推荐：「卡片发现UI」开启时横滑轮播（前 10 首），关闭时为原来的
  /// 竖排前四首列表；形态与 [_buildDailySection] 一致，只是起播走 [_play]。
  ///
  /// 渲染前 10 首：第一屏多给一些挑选余地；更多的一批在右侧 `›` 的
  /// 详情页里靠上滑继续（[KugouProvider.fetchMoreHomeDiscover]）。
  Widget _buildHomeDiscoverSectionWidget(ColorScheme cs) {
    return Selector<KugouProvider, List<KugouSongDetail>>(
      selector: (_, kugou) => kugou.homeDiscoverSongs,
      builder: (context, details, _) {
        final all = details.map((e) => e.toSong()).toList();
        final top = all.take(10).toList();
        final cardUi = _sectionConfig.cardUiFor(DiscoverSection.homeDiscover);
        // 打开详情页的闭包：标题右侧 › 与末页左拉「松手查看更多」共用同一入口
        void openDetail() => _openSectionDetail(
              context,
              _homeDiscoverMoreKey,
              (_) => const HomeDiscoverDetailPage(),
            );
        return DiscoverSectionFadeSwap(
            title: '刷歌推荐',
            loading: _loadingSections.contains(DiscoverSection.homeDiscover) &&
                details.isEmpty,
            skeleton: cardUi
                ? const DiscoverSongCardsSkeleton()
                : const DiscoverSongRowsSkeleton(),
            content: details.isEmpty
                // 加载结束仍一首都没有：保持原隐身行为（淡出后塌成 0 高）。
                ? const SizedBox.shrink()
                : _SectionBlock(
                    title: '刷歌推荐',
                    trailing: KeyedSubtree(
                      key: _homeDiscoverMoreKey,
                      child: cardUi
                          ? SectionSplitEntry(
                              // 播放全部：从第一首起播，并走 _play 装填补货器
                              onPlayAll: () => _play(0),
                              onOpenAll: openDetail,
                            )
                          : AppIconButton(
                              tooltip: '查看全部刷歌推荐',
                              onPressed: openDetail,
                              icon: const Icon(Icons.chevron_right),
                            ),
                    ),
                    child: cardUi
                        ? DiscoverSongCarousel(
                            songs: top,
                            regionKey: 'discover-home-carousel',
                            autoPlayCoordinator: _carouselAutoPlay,
                            // 走统一的 _play，起播同样要装填补货器
                            onPlay: _play,
                            onFavoriteToggle: (i) =>
                                _toggleOnlineFavorite(top[i]),
                            // 末页左拉达到阈值松手：进同一详情页
                            onSeeMore: openDetail,
                          )
                        : _buildSongRows(all.take(4).toList(), onTap: _play),
                  ),
          );
      },
    );
  }

  /// 新歌速递：「卡片发现UI」开启时横滑轮播（前 10 首），关闭时为原来的
  /// 竖排前四首列表。榜单的全量在右侧 `›` 的详情页里靠触底翻页继续取
  /// （[KugouProvider.fetchMoreNewSongs]）。
  Widget _buildNewSongSectionWidget(ColorScheme cs) {
    return Selector<KugouProvider, List<KugouSongDetail>>(
      selector: (_, kugou) => kugou.newSongs,
      builder: (context, details, _) {
        final all = details.map((e) => e.toSong()).toList();
        final top = all.take(10).toList();
        final cardUi = _sectionConfig.cardUiFor(DiscoverSection.newSongs);
        // 打开详情页的闭包：标题右侧 › 与末页左拉「松手查看更多」共用同一入口
        void openDetail() => _openSectionDetail(
              context,
              _newSongMoreKey,
              (_) => const NewSongDetailPage(),
            );
        return DiscoverSectionFadeSwap(
            title: '新歌速递',
            loading: _loadingSections.contains(DiscoverSection.newSongs) &&
                details.isEmpty,
            skeleton: cardUi
                ? const DiscoverSongCardsSkeleton()
                : const DiscoverSongRowsSkeleton(),
            content: details.isEmpty
                // 榜单挂了：保持原隐身行为（淡出后塌成 0 高）。
                ? const SizedBox.shrink()
                : _SectionBlock(
                    title: '新歌速递',
                    trailing: KeyedSubtree(
                      key: _newSongMoreKey,
                      child: cardUi
                          ? SectionSplitEntry(
                              // 播放全部：从第一首起播整份新歌榜
                              onPlayAll: () => context
                                  .read<PlayerProvider>()
                                  .playOnlinePlaylist(all, 0),
                              onOpenAll: openDetail,
                            )
                          : AppIconButton(
                              tooltip: '查看全部新歌速递',
                              onPressed: openDetail,
                              icon: const Icon(Icons.chevron_right),
                            ),
                    ),
                    child: cardUi
                        ? DiscoverSongCarousel(
                            songs: top,
                            regionKey: 'discover-newcarousel',
                            autoPlayCoordinator: _carouselAutoPlay,
                            // 不接 HomeDiscoverRefill / _play：这是固定榜单，点第 10 首
                            // 之后接的是榜单第 11 首，不是「再刷一批」，续播器对它没有意义。
                            onPlay: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                            onFavoriteToggle: (i) =>
                                _toggleOnlineFavorite(top[i]),
                            // 末页左拉达到阈值松手：进同一详情页
                            onSeeMore: openDetail,
                          )
                        : _buildSongRows(
                            all.take(4).toList(),
                            onTap: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                          ),
                  ),
          );
      },
    );
  }

  /// 概念新歌速递：与标准版「新歌速递」同构（卡片 UI 横滑 / 列表竖排前四），
  /// 数据来自概念版批次流 `/newsong/recommend`，全量在详情页触底续拉。
  Widget _buildConceptNewSongSectionWidget(ColorScheme cs) {
    return Selector<KugouProvider, List<KugouSongDetail>>(
      selector: (_, kugou) => kugou.conceptNewSongs,
      builder: (context, details, _) {
        final all = details.map((e) => e.toSong()).toList();
        final top = all.take(10).toList();
        final cardUi = _sectionConfig.cardUiFor(DiscoverSection.conceptNewSong);
        void openDetail() => _openSectionDetail(
              context,
              _conceptNewSongMoreKey,
              (_) => const ConceptNewSongDetailPage(),
            );
        return DiscoverSectionFadeSwap(
            title: '概念新歌速递',
            loading: _loadingSections.contains(DiscoverSection.conceptNewSong) &&
                details.isEmpty,
            skeleton: cardUi
                ? const DiscoverSongCardsSkeleton()
                : const DiscoverSongRowsSkeleton(),
            content: details.isEmpty
                ? const SizedBox.shrink()
                : _SectionBlock(
                    title: '概念新歌速递',
                    // P2-1：概念新歌模块是发现页的「特别推荐」，标题前加一枚
                    // tertiary 小图标作模块级强调（小元素用 tertiary，卡片壳
                    // 仍沿用 P1-2 的 tertiaryContainer 配色）。
                    leadingIcon: Icons.auto_awesome,
                    trailing: KeyedSubtree(
                      key: _conceptNewSongMoreKey,
                      child: cardUi
                          ? SectionSplitEntry(
                              onPlayAll: () => context
                                  .read<PlayerProvider>()
                                  .playOnlinePlaylist(all, 0),
                              onOpenAll: openDetail,
                            )
                          : AppIconButton(
                              tooltip: '查看全部概念新歌速递',
                              onPressed: openDetail,
                              icon: const Icon(Icons.chevron_right),
                            ),
                    ),
                    child: cardUi
                        ? DiscoverSongCarousel(
                            songs: top,
                            regionKey: 'discover-concept-newcarousel',
                            autoPlayCoordinator: _carouselAutoPlay,
                            onPlay: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                            onFavoriteToggle: (i) =>
                                _toggleOnlineFavorite(top[i]),
                            onSeeMore: openDetail,
                          )
                        : _buildSongRows(
                            all.take(4).toList(),
                            onTap: (i) => context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(all, i),
                          ),
                  ),
          );
      },
    );
  }

  /// 概念发现卡片：聚合概念版发现页的歌曲类卡片（单曲类模块 + AI 免费听）。
  /// 频道 / 长音频 / 实验室 / 曲风盲盒在模型层已过滤。
  ///
  /// **一张卡 = 一个独立区块**：每张卡用 [_SectionBlock] 渲染，标题取
  /// `card_info.card_title`，与「每日推荐 / 新歌速递」同级，不再套在一个父标题里
  /// 当子块。上游几张就渲染几块（最多约 10 张），不做「只露 3 张 + 查看剩余」的
  /// 折叠——那样每张卡只剩一行小标题，卡片自己的标题几乎看不见。
  ///
  /// 卡片流是整批替换：不再提供单卡刷新入口，卡片换批由下拉刷新整页触发。
  /// 一张概念卡片槽位：按 index 从 kugou.discoverCards 取对应卡片渲染。
  ///
  /// 每个槽位现在是可独立排序/显隐/调档位/外形/旋转的网格条目；整行档沿用
  /// 原来的「区块级标题 + 轮播/列表」，紧凑档走 [_buildConceptCardSlotMini]。
  Widget _buildConceptCardSlot(DiscoverSection slot, DiscoverSectionSize size) {
    final index = conceptCardIndex(slot);
    return Selector<KugouProvider, List<DiscoverCard>>(
      selector: (_, kugou) => kugou.discoverCards,
      builder: (context, cards, _) {
        final loading = _loadingSections.contains(DiscoverSection.discoveryCards) &&
            cards.isEmpty;
        final hasCard = index >= 0 && index < cards.length;
        final cardUi = _sectionConfig.cardUiForSlot(slot);
        if (loading) {
          // 每张可见槽位都渲染自己的骨架（与数据到达后的槽位数同构），否则
          // 只有第一张有扫光、其余只剩外层格子轮廓（概念卡片 2…N 全灰）。
          // 紧凑档：复用 DiscoverMiniCard 的 loading 骨架——它按当前外形的安全区
          // 内缩并铺满扫光块（异形如 gem/arch 也能看到高光掠过）；外层不套带
          // 标题的 FadeSwap，与紧凑档真实内容排版一致。
          if (size != DiscoverSectionSize.full) {
            return DiscoverMiniCard(title: slot.label, size: size, loading: true);
          }
          return DiscoverSectionFadeSwap(
            title: slot.label,
            loading: true,
            skeleton: cardUi
                ? const DiscoverSongCardsSkeleton()
                : const DiscoverSongRowsSkeleton(),
            content: const SizedBox.shrink(),
          );
        }
        if (!hasCard) return const SizedBox.shrink();
        if (size == DiscoverSectionSize.full) {
          return _buildConceptCardBlock(slot, cards[index], cardUi);
        }
        return _buildConceptCardSlotMini(slot, cards[index], size);
      },
    );
  }

  /// 紧凑档的概念卡片：复用 DiscoverMiniCard 的安全区排版与播放入口。
  ///
  /// 点击行为与其他区块紧凑卡一致：点卡片本体进入歌曲列表详情页，
  /// 起播只走卡片内播放钮（与 [_buildSongListMini] 同口径）。
  Widget _buildConceptCardSlotMini(
    DiscoverSection slot,
    DiscoverCard card,
    DiscoverSectionSize size,
  ) {
    final songs = card.songs.map((e) => e.toSong()).toList();
    final first = songs.isEmpty ? null : songs.first;
    return DiscoverMiniCard(
      title: card.title,
      subtitle: first?.title,
      artworkUri: first?.artworkUri,
      songId: first?.id,
      size: size,
      playing: first != null &&
          context.read<PlayerProvider>().currentSong?.id == first.id &&
          context.read<PlayerProvider>().isPlaying,
      emptyText: songs.isEmpty ? '暂无内容' : null,
      semanticLabel: card.title,
      onTap: () => _openSectionDetail(
        context,
        _conceptCardMoreKeys[slot]!,
        (_) => DiscoverCardDetailPage(cardIndex: conceptCardIndex(slot)),
      ),
      onPlay: first == null
          ? null
          : () => context.read<PlayerProvider>().playOnlinePlaylist(songs, 0),
    );
  }

  /// 单张概念卡片（整行）：区块级标题（卡片自带 title）+ 前 4 首（列表形态）；
  /// 卡片 UI 形态下用前 10 首轮播。
  Widget _buildConceptCardBlock(
    DiscoverSection slot,
    DiscoverCard card,
    bool cardUi,
  ) {
    final songs = card.songs.map((e) => e.toSong()).toList();
    if (songs.isEmpty) return const SizedBox.shrink();
    final top = songs.take(cardUi ? 10 : 4).toList();
    // 「查看全部」与整行档其他区块一致：进入该卡的歌曲列表详情页。
    void openDetail() => _openSectionDetail(
          context,
          _conceptCardMoreKeys[slot]!,
          (_) => DiscoverCardDetailPage(cardIndex: conceptCardIndex(slot)),
        );
    return _SectionBlock(
      title: card.title,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIconButton(
            key: const ValueKey('discover-cards-open-all'),
            tooltip: '查看全部${card.title}',
            onPressed: openDetail,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
      child: cardUi
          ? DiscoverSongCarousel(
              songs: top,
              regionKey: 'discover-concept-card-${card.cardId}',
              autoPlayCoordinator: _carouselAutoPlay,
              onPlay: (i) => context
                  .read<PlayerProvider>()
                  .playOnlinePlaylist(songs, i),
              onFavoriteToggle: (i) => _toggleOnlineFavorite(top[i]),
            )
          : _buildSongRows(
              top,
              onTap: (i) => context
                  .read<PlayerProvider>()
                  .playOnlinePlaylist(songs, i),
            ),
    );
  }

  /// 点一首歌就起播，并把 [HomeDiscoverRefill] 装上，让这条队列在播完之后还能接着刷。
  ///
  /// 顺序和"必须补一批"都是踩出来的：
  /// 1. **先起播再 arm**。补货器是靠识别"当前播放队列是不是刷歌来的"来决定
  ///    留不留场的，而队列是在 [PlayerProvider.playOnlinePlaylist] 里落地的。
  ///    顺序反了的话 arm 那一刻 currentSong 还是上一首，它会把这当成别人的队列
  ///    直接退场，之后这条队列永远不会被补货。
  /// 2. **必须立刻 append 一批**。PlayerProvider 一次只把当前这一首灌进
  ///    audio_service，队列末尾没有任何预加载；不补的话播到队尾就停，"刷歌"
  ///    退化成"听四首就完事"。
  /// 3. **播放源取 provider 的权威列表快照**（homeDiscoverSongsAsSongs），不在本地
  ///    存副本：副本会和补货器追加进 provider 的新歌脱节，队列里就没有后来的歌。
  Future<void> _play(int index) async {
    final kugou = context.read<KugouProvider>();
    final player = context.read<PlayerProvider>();
    final songs = kugou.homeDiscoverSongsAsSongs;
    if (index < 0 || index >= songs.length) return;
    await player.playOnlinePlaylist(songs, index);
    // 装填补货器：同一条队列已在补货会复用现有实例
    final refill = HomeDiscoverRefill.arm(kugou, player);
    if (refill == null) return;
    // 立即补一批
    await refill.append();
  }

  /// 轮播卡右下角收藏钮：切在线曲目的「我喜欢」。
  ///
  /// 收藏态由 FavoritesProvider 持有并广播，卡片自己 select 该曲的收藏态，
  /// 这里只负责发起切换（不维护本地副本）。
  void _toggleOnlineFavorite(Song song) {
    if (!mounted) return;
    context.read<FavoritesProvider>().toggleFavorite(song);
  }
}

class DailyRecommendDetailPage extends StatefulWidget {
  const DailyRecommendDetailPage({super.key});

  @override
  State<DailyRecommendDetailPage> createState() =>
      _DailyRecommendDetailPageState();
}

class _DailyRecommendDetailPageState extends State<DailyRecommendDetailPage> {
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await context.read<KugouProvider>().getRecommendDaily();
      if (mounted) setState(() => _isLoading = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃：顶栏浮在内容之上 + alpha 渐变遮罩，返回键与「播放全部」走
    // 正圆玻璃钮；开关翻转时本 builder 重建，形态同帧切换。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        final tv = kTvBuild;
        final Widget body = _isLoading
            ? _maybeTvDiscoverDetailFrame(
                tv: tv,
                title: '每日推荐',
                kicker: '发现 · 每日推荐',
                metadata: '加载中…',
                songs: const [],
                onPlayAll: null,
                onShuffle: null,
                child: const Center(child: M3ELoadingIndicator()),
              )
            : Selector<KugouProvider, List<KugouSongDetail>>(
                selector: (_, kugou) => kugou.recommendSongs,
                builder: (context, recommendSongs, _) {
                  final songs =
                      recommendSongs.map((e) => e.toSong()).toList();
                  Widget wrapTv(Widget child, {bool empty = false}) {
                    if (!tv) return child;
                    final canPlay = !empty && songs.isNotEmpty;
                    return TvDiscoverDetailFrame(
                      title: '每日推荐',
                      kicker: '发现 · 每日推荐',
                      metadata: canPlay
                          ? '每日更新 · ${songs.length} 首'
                          : '每日推荐',
                      songs: songs,
                      onPlayAll: canPlay
                          ? () => context
                              .read<PlayerProvider>()
                              .playOnlinePlaylist(songs, 0)
                          : null,
                      onShuffle: canPlay
                          ? () {
                              final shuffled = List<Song>.from(songs)
                                ..shuffle();
                              context
                                  .read<PlayerProvider>()
                                  .playOnlinePlaylist(shuffled, 0);
                            }
                          : null,
                      child: child,
                    );
                  }
                  if (songs.isEmpty) {
                    return wrapTv(
                      _buildInlineEmpty(context, '暂无数据'),
                      empty: true,
                    );
                  }
                  final hasCurrentSong =
                      context.select<PlayerProvider, bool>(
                    (player) => player.currentSong != null,
                  );
                  final miniPlayerInset =
                      BottomChromeScope.playerContentBottomInsetOf(
                    context,
                    hasPlayer: hasCurrentSong &&
                        !kTvBuild &&
                        !isDesktopLayout(context),
                  );
                  final list = TvScrollRegion(
                    memoryKey: 'tv/discover-daily-detail',
                    horizontalEdge: DpadEdgeBehavior.leave,
                    child: ListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        // 留白 = 顶栏总高 + 遮罩 overhang，首行从
                        // 遮罩完全透明处开始，不被半透明渐隐区压暗。
                        tv
                            ? AppSpacing.lg
                            : glassTopContentInsetWithMask(context),
                        AppSpacing.lg,
                        AppSpacing.lg +
                            math.max(
                              MediaQuery.paddingOf(context).bottom,
                              miniPlayerInset,
                            ),
                      ),
                      itemCount: songs.length,
                      itemBuilder: (context, index) {
                        final song = songs[index];
                        return SongListItem(
                          song: song,
                          // 详情页与歌单页一致：右侧给三点菜单；时长对
                          // 「挑几首听」没有参考价值，故用 favoriteAndMore。
                          trailingActions:
                              SongTrailingActions.favoriteAndMore,
                          onTap: () {
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(songs, index);
                          },
                        );
                      },
                    ),
                  );
                  return wrapTv(list);
                },
              );
        final Widget content = tv
            ? body
            : ContentWidth(
                child: SecondaryMiniPlayerHost(
                  // 与本页 AppBar 的 tabId 同源：宿主据此判断"标题左对齐 = 一级页面"，
                  // 一级页面既不随滚动收缩，也可按设置退回底部常驻条。
                  tabId: 'discover',
                  child: body,
                ),
              );
        return Scaffold(
          extendBodyBehindAppBar:
              !tv && (glass || frostAppBarFloats(context)),
          // 与听书页同款 ScrollAwareAppBar：玻璃态透明栏体 + alpha 渐变遮罩
          // （关掉 elevation 边界，遮罩无断层），返回键自动走玻璃圆钮；
          // 非玻璃态恒不透明 surface。TV 下整页改用左侧详情栏，不再保留右栏 AppBar。
          appBar: tv
              ? null
              : ScrollAwareAppBar(
                  title: '每日推荐',
                  opaque: true,
                  // 播放全部提到右上角：glass 开走 AppIconButton（正圆玻璃），
                  // 关掉回落 Material IconButton；数据为空时不渲染。
                  actions: [
                    Selector<KugouProvider, int>(
                      selector: (_, kugou) => kugou.recommendSongs.length,
                      builder: (context, count, _) {
                        if (count == 0) return const SizedBox.shrink();
                        return AppIconButton(
                          icon: const Icon(Icons.play_arrow),
                          tooltip: '播放全部',
                          onPressed: () {
                            final songs = context
                                .read<KugouProvider>()
                                .recommendSongs
                                .map((e) => e.toSong())
                                .toList();
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(songs, 0);
                          },
                        );
                      },
                    ),
                  ],
                ),
          body: content,
        );
      },
    );
  }
}

/// 刷歌推荐详情页：完整的一批 + 上滑增量 + 起播补货。
///
/// 骨架照 [_DailyRecommendDetailPage]（Scaffold + AppBar + SecondaryMiniPlayerHost
/// + 「播放全部」+ ListView.builder），差别只有两处：
/// - 列表会随滚动变长：底部哨兵行到距底 200px 就翻一批
///   （[KugouProvider.fetchMoreHomeDiscover]），翻到取不动为止；
/// - 点任意一首都会把 [HomeDiscoverRefill] 装上，播完自动接下一批。
class HomeDiscoverDetailPage extends StatefulWidget {
  const HomeDiscoverDetailPage({super.key});

  @override
  State<HomeDiscoverDetailPage> createState() =>
      _HomeDiscoverDetailPageState();
}

class _HomeDiscoverDetailPageState extends State<HomeDiscoverDetailPage> {
  /// 一批的条数，对齐 [KugouProvider.homeDiscoverBatchSize]。
  /// 传小了的代价是 provider 判定"这一趟没凑够 minCount"就再多试几轮请求，
  /// 白白多发几次网络。
  static const int _pageSize = 30;

  bool _isLoading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  bool _loadMoreFailed = false;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 与 provider 里的 5 分钟 TTL 对齐：冷启动时首页可能刚取过首屏 4 首，
      // 这里不该再要一次。
      await context.read<KugouProvider>().getHomeDiscover();
      if (!mounted) return;
      setState(() => _isLoading = false);
      await _fillUntilScrollable();
    });
  }

  @override
  void dispose() {
    // 先摘监听再 dispose：controller 在 dispose 之后任何一次 scroll 通知都会
    // 反过来摸已销毁的 controller（scene_audio_list_page 就漏了这一步）。
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// 距底 200px 触发翻页：等真正到底再翻会先看到一屏空白（footer 才刚出现）。
  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  bool _onListScroll(ScrollNotification notification) {
    if (notification.depth != 0 || !_hasMore || _loadingMore) return false;
    final towardEnd =
        (notification is ScrollUpdateNotification &&
            (notification.scrollDelta ?? 0) > 0) ||
        (notification is OverscrollNotification && notification.overscroll > 0);
    if (towardEnd && notification.metrics.extentAfter <= 200) {
      _loadMore();
    }
    return false;
  }

  /// 列表装不满一屏时主动补批，直到它真的能滚。
  ///
  /// 这是"只有 4 首时怎么上拉都没反应"的根因：[_onScroll] 挂在 ScrollController
  /// 上，只有**真的发生滚动**才会回调。首屏只有 4 首（`pagesize` 的文档默认值），
  /// 远矮于一屏，`maxScrollExtent` 为 0 —— 根本滚不动，于是回调不触发，
  /// [_loadMore] 永远不被调用。条件本身（`0 >= 0 - 200`）是成立的，只是没人
  /// 去算它。这也是"播放补货正常、滑动失灵"的原因：补货由
  /// [HomeDiscoverRefill] 监听 PlayerProvider 驱动，与滚动毫无关系。
  ///
  /// 所以不能把"取下一批"只挂在滚动上——首屏那一段没有任何滚动事件可听。
  static const int _maxAutoFillRounds = 4;

  /// 防止 [_loadMoreBatch] 末尾再调本方法时递归：[_fillUntilScrollable] 内部
  /// 会调 [_loadMore]，后者又回调进来，没有这道闸就会变成无限自我调用。
  bool _autoFilling = false;

  Future<void> _fillUntilScrollable() async {
    if (_autoFilling) return;
    _autoFilling = true;
    try {
      for (var round = 0; round < _maxAutoFillRounds; round++) {
        if (!mounted || !_hasMore || _loadMoreFailed) return;
        // 等新条目布局完再量，否则量到的还是补货前的 maxScrollExtent。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        // maxScrollExtent > 0 表示已经能滚了，交给用户上拉即可。
        if (_scrollController.hasClients &&
            _scrollController.position.maxScrollExtent > 0) {
          return;
        }
        await _loadMore();
      }
    } finally {
      _autoFilling = false;
    }
  }

  /// 上拉翻一批。复位放在 finally：翻页失败（网络/上游返回 null）时若不复位，
  /// 指示器会一直转、之后再怎么滚都不会加载，等于把整页的增量永久卡死。
  /// 翻转 [_loadingMore] 必须走 setState：footer 的转圈分支渲染依赖列表重建，
  /// 只改字段不重建的话指示器从出现到消失都不会画出来。
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      await _loadMoreBatch();
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadMoreBatch() async {
    final kugou = context.read<KugouProvider>();
    final fresh = await kugou.fetchMoreHomeDiscover(minCount: _pageSize);
    if (!mounted) return;
    // 列表本身由 provider 追加（fetchMoreHomeDiscover 内部已经并进
    // homeDiscoverSongs 并 notifyListeners），这里只判"还有没有"。
    setState(() {
      _loadMoreFailed = fresh.isEmpty && kugou.homeDiscoverLastLoadFailed;
      _hasMore = fresh.isNotEmpty || _loadMoreFailed;
    });
    if (_loadMoreFailed) return;
    // 补完一批后再确认一次能否滚动：大屏/折叠屏展开态下，一屏装得下 30 首，
    // 光靠首屏那次自动补货还是滚不动。
    await _fillUntilScrollable();
  }

  /// 点歌起播 + 装填补货器。
  ///
  /// 三点顺序的原因与 [_DiscoverPageState._play] 完全一致（那是同一套起播逻辑的
  /// 卡片版本，这里只重复结论）：
  /// 1. **先 [PlayerProvider.playOnlinePlaylist] 再 arm**：队列要先落地，补货器才
  ///    认得出这条队列是刷歌来的；反了的话 arm 那一刻 currentSong 还是上一首，会被
  ///    当成「别人的队列」直接退场。
  /// 2. **必须立即 append 一批**：PlayerProvider 一次只把一首歌灌进 audio_service，
  ///    队尾没有预加载；不补就是播到头就停。
  /// 3. **不在本 State 存 List&lt;Song&gt; 副本**：本页展示的是
  ///    [KugouProvider.homeDiscoverSongs]（Selector 监听），补货器往里追加后本页
  ///    会自然变长。存一份副本的话，副本既不会变长，也会和补货器判断队列归属时
  ///    依据的 provider 列表对不上。
  Future<void> _play(int index) async {
    final kugou = context.read<KugouProvider>();
    final player = context.read<PlayerProvider>();
    final songs = kugou.homeDiscoverSongsAsSongs;
    if (index < 0 || index >= songs.length) return;
    await player.playOnlinePlaylist(songs, index);
    // 装填补货器：同一条队列已在补货会复用现有实例
    final refill = HomeDiscoverRefill.arm(kugou, player);
    if (refill == null) return;
    // 立即补一批
    await refill.append();
  }

  Future<void> _playShuffled() async {
    final kugou = context.read<KugouProvider>();
    final player = context.read<PlayerProvider>();
    final songs = List<Song>.from(kugou.homeDiscoverSongsAsSongs)..shuffle();
    if (songs.isEmpty) return;
    await player.playOnlinePlaylist(songs, 0);
    final refill = HomeDiscoverRefill.arm(kugou, player);
    if (refill == null) return;
    await refill.append();
  }

  /// 列表尾部哨兵行：加载中转圈 / 还有更多时提示上滑 / 取完了说一声。
  /// 三态都留着是因为"还在转"和"到底了"不写清楚的话，用户会以为页面卡住。
  Widget _buildListFooter(BuildContext context) {
    if (_loadingMore) {
      // 与下拉刷新同款：M3EPullToRefreshIndicator 默认用的 M3EContainedLoadingIndicator，
      // 48×48 药丸容器 + shapes 动画，视觉与发现页/刷刷页的下拉刷新一致。
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: M3EContainedLoadingIndicator(
            width: 48,
            height: 48,
          ),
        ),
      );
    }
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (_loadMoreFailed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: AppTextButton(
          onPressed: _loadingMore ? null : _loadMore,
          child: Text('加载失败，点击重试', style: tt.bodySmall),
        ),
      );
    }
    if (_hasMore) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: AppTextButton(
            key: const ValueKey('home-discover-load-more'),
            onPressed: _loadingMore ? null : _loadMore,
            child: Text('继续上滑加载更多', style: tt.bodySmall),
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          '没有更多了',
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 液态玻璃：顶栏浮在内容之上 + alpha 渐变遮罩，返回键与「播放全部」走
    // 正圆玻璃钮；开关翻转时本 builder 重建，形态同帧切换。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        final tv = kTvBuild;
        return Scaffold(
          extendBodyBehindAppBar:
              !tv && (glass || frostAppBarFloats(context)),
          // 与听书页同款 ScrollAwareAppBar（遮罩无断层，返回键自动玻璃化）。
          appBar: tv
              ? null
              : ScrollAwareAppBar(
                  title: '刷歌推荐',
                  opaque: true,
                  // 播放全部提到右上角；点它仍走 _play(0)（装填补货器）。
                  actions: [
                    Selector<KugouProvider, int>(
                      selector: (_, kugou) => kugou.homeDiscoverSongs.length,
                      builder: (context, count, _) {
                        if (count == 0) return const SizedBox.shrink();
                        return AppIconButton(
                          icon: const Icon(Icons.play_arrow),
                          tooltip: '播放全部',
                          onPressed: () => _play(0),
                        );
                      },
                    ),
                  ],
                ),
          body: ContentWidth(
            maxWidth: tv ? double.infinity : AppLayout.maxContentWidth,
            child: SecondaryMiniPlayerHost(
              // 与本页 AppBar 的 tabId 同源：宿主据此判断"标题左对齐 = 一级页面"，
              // 一级页面既不随滚动收缩，也可按设置退回底部常驻条。
              tabId: 'discover',
              child: _isLoading
                  ? _maybeTvDiscoverDetailFrame(
                      tv: tv,
                      title: '刷歌推荐',
                      kicker: '发现 · 刷歌推荐',
                      metadata: '加载中…',
                      songs: const [],
                      onPlayAll: null,
                      onShuffle: null,
                      child: const Center(child: M3ELoadingIndicator()),
                    )
                  : Selector<KugouProvider, List<KugouSongDetail>>(
                      selector: (_, kugou) => kugou.homeDiscoverSongs,
                      builder: (context, details, _) {
                        final songs = details.map((e) => e.toSong()).toList();
                        if (songs.isEmpty) {
                          return _maybeTvDiscoverDetailFrame(
                            tv: tv,
                            title: '刷歌推荐',
                            kicker: '发现 · 刷歌推荐',
                            metadata: '刷歌推荐',
                            songs: const [],
                            onPlayAll: null,
                            onShuffle: null,
                            child: _buildInlineEmpty(context, '暂无数据'),
                          );
                        }
                        final hasCurrentSong =
                            context.select<PlayerProvider, bool>(
                          (player) => player.currentSong != null,
                        );
                        final miniPlayerInset =
                            BottomChromeScope.playerContentBottomInsetOf(
                          context,
                          hasPlayer: hasCurrentSong &&
                              !kTvBuild &&
                              !isDesktopLayout(context),
                        );
                        final listBottomPadding =
                            AppSpacing.lg +
                            math.max(
                              MediaQuery.paddingOf(context).bottom,
                              miniPlayerInset,
                            ).toDouble() +
                            AppSpacing.sm;
                        final content = NotificationListener<ScrollNotification>(
                          onNotification: _onListScroll,
                          child: TvScrollRegion(
                              memoryKey: 'tv/discover-home-detail',
                              horizontalEdge: DpadEdgeBehavior.leave,
                              child: ListView.builder(
                                controller: _scrollController,
                                physics:
                                    const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.fromLTRB(
                                  AppSpacing.lg,
                                  // 留白 = 顶栏总高 + 遮罩 overhang，首行不被
                                  // 半透明渐隐区压暗。
                                  tv
                                      ? AppSpacing.lg
                                      : glassTopContentInsetWithMask(context),
                                  AppSpacing.lg,
                                  listBottomPadding,
                                ),
                                // +1 是底部哨兵行，兼作翻页指示与"没有更多"的落点。
                                itemCount: songs.length + 1,
                                itemBuilder: (context, index) {
                                  if (index == songs.length) {
                                    return _buildListFooter(context);
                                  }
                                  final song = songs[index];
                                  return SongListItem(
                                    song: song,
                                    // 与每日推荐详情页一致：收藏 + 三点，无时长。
                                    trailingActions:
                                        SongTrailingActions.favoriteAndMore,
                                    onTap: () => _play(index),
                                    // 与发现页卡片一致：刷歌区块不接歌手/专辑跳转，
                                    // 副标题保持纯文本，避免点击跳出刷歌流程。
                                  );
                                },
                              ),
                            ),
                          );
                        return _maybeTvDiscoverDetailFrame(
                          tv: tv,
                          title: '刷歌推荐',
                          kicker: '发现 · 刷歌推荐',
                          metadata: '连续推荐 · ${songs.length} 首',
                          songs: songs,
                          onPlayAll: () => _play(0),
                          onShuffle: _playShuffled,
                          child: content,
                        );
                      },
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// 新歌速递详情页：整个榜单 + 触底翻页。
///
/// 骨架照 [_HomeDiscoverDetailPage]（滚动哨兵 + [_fillUntilScrollable] 主动补货
/// + 尾部三态 footer），差别两处：
/// - 不装 [HomeDiscoverRefill]，起播就是普通的「从这首连播到榜尾」；
/// - 翻页由 [KugouProvider.fetchMoreNewSongs] 取，返回实际追加进来的条目，
///   空列表即榜单取尽。
class NewSongDetailPage extends StatefulWidget {
  const NewSongDetailPage({super.key});

  @override
  State<NewSongDetailPage> createState() => _NewSongDetailPageState();
}

class _NewSongDetailPageState extends State<NewSongDetailPage> {
  bool _isLoading = true;
  bool _loadingMore = false;
  bool _hasMore = true;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 不传 forceRefresh：发现页区块刚消费过 provider 的 5 分钟 TTL，
      // 详情页再绕一次只是把同一个榜单重复请求两遍。
      await context.read<KugouProvider>().getNewSongs();
      if (!mounted) return;
      setState(() => _isLoading = false);
      await _fillUntilScrollable();
    });
  }

  @override
  void dispose() {
    // 先摘监听再 dispose：controller 在 dispose 之后任何一次 scroll 通知都会
    // 反过来摸已销毁的 controller（scene_audio_list_page 就漏了这一步）。
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// 距底 200px 触发翻页：等真正到底再翻会先看到一屏空白（footer 才刚出现）。
  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  /// 列表装不满一屏时主动补批，直到它真的能滚。
  ///
  /// 原因与 [_HomeDiscoverDetailPageState._fillUntilScrollable] 同源：[_onScroll]
  /// 挂在 ScrollController 上，只有**真的发生滚动**才会回调。首页区块只取前 4 首，
  /// 进详情页时 provider 手里很可能就 4 首，远矮于一屏，`maxScrollExtent` 为 0
  /// ——根本滚不动，回调不触发，翻页永远不被调用。
  static const int _maxAutoFillRounds = 4;

  /// 防止 [_loadMoreBatch] 末尾再调本方法时递归：[_fillUntilScrollable] 内部
  /// 会调 [_loadMore]，后者又回调进来，没有这道闸就会变成无限自我调用。
  bool _autoFilling = false;

  Future<void> _fillUntilScrollable() async {
    if (_autoFilling) return;
    _autoFilling = true;
    try {
      for (var round = 0; round < _maxAutoFillRounds; round++) {
        if (!mounted || !_hasMore) return;
        // 等新条目布局完再量，否则量到的还是补货前的 maxScrollExtent。
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        // maxScrollExtent > 0 表示已经能滚了，交给用户上拉即可。
        if (_scrollController.hasClients &&
            _scrollController.position.maxScrollExtent > 0) {
          return;
        }
        await _loadMore();
      }
    } finally {
      _autoFilling = false;
    }
  }

  /// 上拉翻一批。复位放在 finally：翻页失败（网络/上游返回 null）时若不复位，
  /// 指示器会一直转、之后再怎么滚都不会加载，等于把整页的增量永久卡死。
  /// 翻转 [_loadingMore] 必须走 setState：footer 的转圈分支渲染依赖列表重建，
  /// 只改字段不重建的话指示器从出现到消失都不会画出来。
  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      await _loadMoreBatch();
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadMoreBatch() async {
    final kugou = context.read<KugouProvider>();
    final fresh = await kugou.fetchMoreNewSongs();
    if (!mounted) return;
    // 列表本身由 provider 追加（fetchMoreNewSongs 内部已经并进 newSongs 并
    // notifyListeners），这里只判「还有没有」。
    setState(() {
      _hasMore = fresh.isNotEmpty;
    });
    // 补完一批后再确认一次能否滚动：大屏/折叠屏展开态下，一屏装得下一整批，
    // 光靠首屏那次自动补货还是滚不动。
    await _fillUntilScrollable();
  }

  /// 列表尾部哨兵行：加载中转圈 / 还有更多时提示上滑 / 取完了说一声。
  /// 三态都留着是因为「还在转」和「到底了」不写清楚的话，用户会以为页面卡住。
  Widget _buildListFooter(BuildContext context) {
    if (_loadingMore) {
      // 与下拉刷新同款：M3EPullToRefreshIndicator 默认用的 M3EContainedLoadingIndicator，
      // 48×48 药丸容器 + shapes 动画，视觉与发现页/刷刷页的下拉刷新一致。
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: M3EContainedLoadingIndicator(
            width: 48,
            height: 48,
          ),
        ),
      );
    }
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          _hasMore ? '继续上滑加载更多' : '没有更多了',
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final tv = kTvBuild;
    // 液态玻璃：顶栏浮在内容之上 + alpha 渐变遮罩，返回键与「播放全部」走
    // 正圆玻璃钮；开关翻转时本 builder 重建，形态同帧切换。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        return Scaffold(
          extendBodyBehindAppBar:
              !tv && (glass || frostAppBarFloats(context)),
          // 与听书页同款 ScrollAwareAppBar（遮罩无断层，返回键自动玻璃化）。
          appBar: tv
              ? null
              : ScrollAwareAppBar(
                  title: '新歌速递',
                  opaque: true,
                  // 播放全部提到右上角，数据为空时不渲染。
                  actions: [
                    Selector<KugouProvider, int>(
                      selector: (_, kugou) => kugou.newSongs.length,
                      builder: (context, count, _) {
                        if (count == 0) return const SizedBox.shrink();
                        return AppIconButton(
                          icon: const Icon(Icons.play_arrow),
                          tooltip: '播放全部',
                          onPressed: () {
                            final songs = context
                                .read<KugouProvider>()
                                .newSongs
                                .map((e) => e.toSong())
                                .toList();
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(songs, 0);
                          },
                        );
                      },
                    ),
                  ],
                ),
          body: ContentWidth(
            maxWidth: tv ? double.infinity : AppLayout.maxContentWidth,
            child: SecondaryMiniPlayerHost(
          // 与本页 AppBar 的 tabId 同源：宿主据此判断「标题左对齐 = 一级页面」，
          // 一级页面既不随滚动收缩，也可按设置退回底部常驻条。
          tabId: 'discover',
          child: _isLoading
              ? _maybeTvDiscoverDetailFrame(
                  tv: tv,
                  title: '新歌速递',
                  kicker: '发现 · 新歌速递',
                  metadata: '加载中…',
                  songs: const [],
                  onPlayAll: null,
                  onShuffle: null,
                  child: const Center(child: M3ELoadingIndicator()),
                )
              : Selector<KugouProvider, List<KugouSongDetail>>(
                  selector: (_, kugou) => kugou.newSongs,
                  builder: (context, details, _) {
                    final songs = details.map((e) => e.toSong()).toList();
                    if (songs.isEmpty) {
                      // 空态照排行榜详情页 [_RankSongPage]：图标 + 文案 + 重试，
                      // 重试必须 forceRefresh——空列表也可能是上一次请求成功但
                      // 真的返回了空，那时时间戳已被刷新，不绕 TTL 会原样再空一次。
                      final empty = Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.music_off,
                              size: 48,
                              color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                            ),
                            const Gap(AppSpacing.md),
                            Text(
                              '暂无数据',
                              style: tt.titleMedium?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                            const Gap(AppSpacing.lg),
                            FilledButton.tonal(
                              onPressed: () async {
                                setState(() => _isLoading = true);
                                await context
                                    .read<KugouProvider>()
                                    .getNewSongs(forceRefresh: true);
                                if (mounted) setState(() => _isLoading = false);
                              },
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      );
                      return _maybeTvDiscoverDetailFrame(
                        tv: tv,
                        title: '新歌速递',
                        kicker: '发现 · 新歌速递',
                        metadata: '新歌速递',
                        songs: const [],
                        onPlayAll: null,
                        onShuffle: null,
                        child: empty,
                      );
                    }
                    final hasCurrentSong = context.select<PlayerProvider, bool>(
                      (player) => player.currentSong != null,
                    );
                    final miniPlayerInset =
                        BottomChromeScope.playerContentBottomInsetOf(
                          context,
                          hasPlayer: hasCurrentSong &&
                              !kTvBuild &&
                              !isDesktopLayout(context),
                        );
                    final list = Column(
                      children: [
                        Expanded(
                          child: TvScrollRegion(
                            memoryKey: 'tv/discover-newsong-detail',
                            horizontalEdge: DpadEdgeBehavior.leave,
                            child: ListView.builder(
                              controller: _scrollController,
                              padding: EdgeInsets.fromLTRB(
                                AppSpacing.lg,
                                // 顶部留白 = 顶栏总高 + 遮罩 overhang。
                                tv
                                    ? AppSpacing.lg
                                    : glassTopContentInsetWithMask(context),
                                AppSpacing.lg,
                                AppSpacing.lg +
                                    math.max(
                                      MediaQuery.paddingOf(context).bottom,
                                      miniPlayerInset,
                                    ),
                              ),
                              // +1 是底部哨兵行，兼作翻页指示与「没有更多」的落点。
                              itemCount: songs.length + 1,
                              itemBuilder: (context, index) {
                                if (index == songs.length) {
                                  return _buildListFooter(context);
                                }
                                return SongListItem(
                                  song: songs[index],
                                  // 与另两个详情页一致：收藏 + 三点，无时长。
                                  trailingActions:
                                      SongTrailingActions.favoriteAndMore,
                                  onTap: () {
                                    context
                                        .read<PlayerProvider>()
                                        .playOnlinePlaylist(songs, index);
                                  },
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    );
                    return _maybeTvDiscoverDetailFrame(
                      tv: tv,
                      title: '新歌速递',
                      kicker: '发现 · 新歌速递',
                      metadata: '${songs.length} 首新歌',
                      songs: songs,
                      onPlayAll: () => context
                          .read<PlayerProvider>()
                          .playOnlinePlaylist(songs, 0),
                      onShuffle: () {
                        final shuffled = List<Song>.from(songs)..shuffle();
                        context
                            .read<PlayerProvider>()
                            .playOnlinePlaylist(shuffled, 0);
                      },
                      child: list,
                    );
                  },
                ),
            ),
          ),
        );
      },
    );
  }
}

/// 概念新歌速递详情页：批次流续拉（`/newsong/recommend`）。
///
/// 与 [NewSongDetailPage] 同构，但没有页码：触底调 provider 的
/// [KugouProvider.fetchMoreConceptNewSongs]，锚点（`session`）与去重历史都在
/// provider 里维护；短批 / 空批即到底。
class ConceptNewSongDetailPage extends StatefulWidget {
  const ConceptNewSongDetailPage({super.key});

  @override
  State<ConceptNewSongDetailPage> createState() =>
      _ConceptNewSongDetailPageState();
}

class _ConceptNewSongDetailPageState extends State<ConceptNewSongDetailPage> {
  bool _isLoading = true;
  bool _loadingMore = false;
  bool _hasMore = true;

  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // 不传 forceRefresh：发现页区块刚消费过 5 分钟 TTL，这里重复请求只是浪费。
      await context.read<KugouProvider>().getConceptNewSongs();
      if (!mounted) return;
      setState(() => _isLoading = false);
      await _fillUntilScrollable();
    });
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMore();
    }
  }

  static const int _maxAutoFillRounds = 4;
  bool _autoFilling = false;

  Future<void> _fillUntilScrollable() async {
    if (_autoFilling) return;
    _autoFilling = true;
    try {
      for (var round = 0; round < _maxAutoFillRounds; round++) {
        if (!mounted || !_hasMore) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        if (_scrollController.hasClients &&
            _scrollController.position.maxScrollExtent > 0) {
          return;
        }
        await _loadMore();
      }
    } finally {
      _autoFilling = false;
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      await _loadMoreBatch();
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadMoreBatch() async {
    final kugou = context.read<KugouProvider>();
    final fresh = await kugou.fetchMoreConceptNewSongs();
    if (!mounted) return;
    setState(() => _hasMore = fresh.isNotEmpty);
    await _fillUntilScrollable();
  }

  Widget _buildListFooter(BuildContext context) {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: M3EContainedLoadingIndicator(width: 48, height: 48)),
      );
    }
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: Text(
          _hasMore ? '继续上滑加载更多' : '没有更多了',
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final tv = kTvBuild;
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        return Scaffold(
          extendBodyBehindAppBar:
              !tv && (glass || frostAppBarFloats(context)),
          appBar: tv
              ? null
              : ScrollAwareAppBar(
                  title: '概念新歌速递',
                  opaque: true,
                  actions: [
                    Selector<KugouProvider, int>(
                      selector: (_, kugou) => kugou.conceptNewSongs.length,
                      builder: (context, count, _) {
                        if (count == 0) return const SizedBox.shrink();
                        return AppIconButton(
                          icon: const Icon(Icons.play_arrow),
                          tooltip: '播放全部',
                          onPressed: () {
                            final songs = context
                                .read<KugouProvider>()
                                .conceptNewSongs
                                .map((e) => e.toSong())
                                .toList();
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(songs, 0);
                          },
                        );
                      },
                    ),
                  ],
                ),
          body: ContentWidth(
            maxWidth: tv ? double.infinity : AppLayout.maxContentWidth,
            child: SecondaryMiniPlayerHost(
              tabId: 'discover',
              child: _isLoading
                  ? _maybeTvDiscoverDetailFrame(
                      tv: tv,
                      title: '概念新歌速递',
                      kicker: '发现 · 概念新歌速递',
                      metadata: '加载中…',
                      songs: const [],
                      onPlayAll: null,
                      onShuffle: null,
                      child: const Center(child: M3ELoadingIndicator()),
                    )
                  : Selector<KugouProvider, List<KugouSongDetail>>(
                      selector: (_, kugou) => kugou.conceptNewSongs,
                      builder: (context, details, _) {
                        final songs = details.map((e) => e.toSong()).toList();
                        if (songs.isEmpty) {
                          return Center(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  Icons.music_off,
                                  size: 48,
                                  color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                                ),
                                const Gap(AppSpacing.md),
                                Text(
                                  '暂无数据',
                                  style: tt.titleMedium?.copyWith(
                                      color: cs.onSurfaceVariant),
                                ),
                                const Gap(AppSpacing.lg),
                                FilledButton.tonal(
                                  onPressed: () async {
                                    setState(() => _isLoading = true);
                                    await context
                                        .read<KugouProvider>()
                                        .getConceptNewSongs(forceRefresh: true);
                                    if (mounted) {
                                      setState(() => _isLoading = false);
                                    }
                                  },
                                  child: const Text('重试'),
                                ),
                              ],
                            ),
                          );
                        }
                        final hasCurrentSong = context.select<PlayerProvider, bool>(
                          (player) => player.currentSong != null,
                        );
                        final miniPlayerInset =
                            BottomChromeScope.playerContentBottomInsetOf(
                          context,
                          hasPlayer: hasCurrentSong &&
                              !kTvBuild &&
                              !isDesktopLayout(context),
                        );
                        final list = Column(
                          children: [
                            Expanded(
                              child: TvScrollRegion(
                                memoryKey: 'tv/discover-concept-newsong-detail',
                                horizontalEdge: DpadEdgeBehavior.leave,
                                child: ListView.builder(
                                  controller: _scrollController,
                                  padding: EdgeInsets.fromLTRB(
                                    AppSpacing.lg,
                                    tv
                                        ? AppSpacing.lg
                                        : glassTopContentInsetWithMask(context),
                                    AppSpacing.lg,
                                    AppSpacing.lg +
                                        math.max(
                                          MediaQuery.paddingOf(context).bottom,
                                          miniPlayerInset,
                                        ),
                                  ),
                                  itemCount: songs.length + 1,
                                  itemBuilder: (context, index) {
                                    if (index == songs.length) {
                                      return _buildListFooter(context);
                                    }
                                    return SongListItem(
                                      song: songs[index],
                                      trailingActions:
                                          SongTrailingActions.favoriteAndMore,
                                      onTap: () => context
                                          .read<PlayerProvider>()
                                          .playOnlinePlaylist(songs, index),
                                    );
                                  },
                                ),
                              ),
                            ),
                          ],
                        );
                        return _maybeTvDiscoverDetailFrame(
                          tv: tv,
                          title: '概念新歌速递',
                          kicker: '发现 · 概念新歌速递',
                          metadata: '概念新歌 · ${songs.length} 首',
                          songs: songs,
                          onPlayAll: () => context
                              .read<PlayerProvider>()
                              .playOnlinePlaylist(songs, 0),
                          onShuffle: () {
                            final shuffled = List<Song>.from(songs)..shuffle();
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(shuffled, 0);
                          },
                          child: list,
                        );
                      },
                    ),
            ),
          ),
        );
      },
    );
  }
}

/// 概念发现卡片的歌曲列表详情页。
///
/// 与发现页其他区块的「查看全部」一致：紧凑档点卡片本体、整行档点区块
/// 标题右侧 `›` 进入；点列表行起播，顶栏「播放全部」从第一首起播整卡。
///
/// 数据直接取 [KugouProvider.discoverCards] 的对应槽位（发现页已加载过，
/// 不重复请求）；「换一批」后卡片内容整体替换，本页随 Selector 重建。
class DiscoverCardDetailPage extends StatefulWidget {
  const DiscoverCardDetailPage({super.key, required this.cardIndex});

  /// 卡片在 [KugouProvider.discoverCards] 中的槽位序号（0 基）。
  final int cardIndex;

  @override
  State<DiscoverCardDetailPage> createState() =>
      _DiscoverCardDetailPageState();
}

class _DiscoverCardDetailPageState extends State<DiscoverCardDetailPage> {
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    // 顶部标题跟随当前卡片的真实标题；数据未到 / 索引越界 / 标题为空时回退。
    final cards = context.select<KugouProvider, List<DiscoverCard>>(
      (k) => k.discoverCards,
    );
    final detailCard = widget.cardIndex >= 0 && widget.cardIndex < cards.length
        ? cards[widget.cardIndex]
        : null;
    final detailTitle = (detailCard?.title ?? '').trim().isEmpty
        ? '概念卡片'
        : detailCard!.title;
    final tv = kTvBuild;
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) {
        final glass = glassAppBarFloats();
        return Scaffold(
          extendBodyBehindAppBar:
              !tv && (glass || frostAppBarFloats(context)),
          appBar: tv
              ? null
              : ScrollAwareAppBar(
                  title: detailTitle,
                  opaque: true,
                  actions: [
                    Selector<KugouProvider, List<DiscoverCard>>(
                      selector: (_, kugou) => kugou.discoverCards,
                      builder: (context, cards, _) {
                        final card = widget.cardIndex >= 0 &&
                                widget.cardIndex < cards.length
                            ? cards[widget.cardIndex]
                            : null;
                        if (card == null) return const SizedBox.shrink();
                        return AppIconButton(
                          icon: const Icon(Icons.play_arrow),
                          tooltip: '播放全部',
                          onPressed: () {
                            final songs =
                                card.songs.map((e) => e.toSong()).toList();
                            if (songs.isEmpty) return;
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(songs, 0);
                          },
                        );
                      },
                    ),
                  ],
                ),
          body: ContentWidth(
            maxWidth: tv ? double.infinity : AppLayout.maxContentWidth,
            child: SecondaryMiniPlayerHost(
              tabId: 'discover',
              child: Selector<KugouProvider, List<DiscoverCard>>(
                selector: (_, kugou) => kugou.discoverCards,
                builder: (context, cards, _) {
                  final card = widget.cardIndex >= 0 &&
                          widget.cardIndex < cards.length
                      ? cards[widget.cardIndex]
                      : null;
                  if (card == null) {
                    final empty = Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.music_off,
                            size: 48,
                            color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                          ),
                          const Gap(AppSpacing.md),
                          Text(
                            '暂无内容',
                            style: tt.titleMedium?.copyWith(
                                color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                    );
                    return _maybeTvDiscoverDetailFrame(
                      tv: tv,
                      title: detailTitle,
                      kicker: '发现 · 概念卡片',
                      metadata: '概念卡片',
                      songs: const [],
                      onPlayAll: null,
                      onShuffle: null,
                      child: empty,
                    );
                  }
                  final songs = card.songs.map((e) => e.toSong()).toList();
                  final hasCurrentSong = context.select<PlayerProvider, bool>(
                    (player) => player.currentSong != null,
                  );
                  final miniPlayerInset =
                      BottomChromeScope.playerContentBottomInsetOf(
                    context,
                    hasPlayer: hasCurrentSong &&
                        !kTvBuild &&
                        !isDesktopLayout(context),
                  );
                  final list = Column(
                    children: [
                      Expanded(
                        child: TvScrollRegion(
                          memoryKey: 'tv/discover-concept-card-detail',
                          horizontalEdge: DpadEdgeBehavior.leave,
                          child: ListView.builder(
                            padding: EdgeInsets.fromLTRB(
                              AppSpacing.lg,
                              tv
                                  ? AppSpacing.lg
                                  : glassTopContentInsetWithMask(context),
                              AppSpacing.lg,
                              AppSpacing.lg +
                                  math.max(
                                    MediaQuery.paddingOf(context).bottom,
                                    miniPlayerInset,
                                  ),
                            ),
                            itemCount: songs.length,
                            itemBuilder: (context, index) {
                              return SongListItem(
                                song: songs[index],
                                trailingActions:
                                    SongTrailingActions.favoriteAndMore,
                                onTap: () => context
                                    .read<PlayerProvider>()
                                    .playOnlinePlaylist(songs, index),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  );
                  return _maybeTvDiscoverDetailFrame(
                    tv: tv,
                    title: detailTitle,
                    kicker: '发现 · 概念卡片',
                    metadata: '概念推荐 · ${songs.length} 首',
                    songs: songs,
                    onPlayAll: songs.isEmpty
                        ? null
                        : () => context
                            .read<PlayerProvider>()
                            .playOnlinePlaylist(songs, 0),
                    onShuffle: songs.isEmpty
                        ? null
                        : () {
                            final shuffled = List<Song>.from(songs)..shuffle();
                            context
                                .read<PlayerProvider>()
                                .playOnlinePlaylist(shuffled, 0);
                          },
                    child: list,
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

/// TV 发现页详情的左栏外框包装；非 TV 构建原样返回 child。
Widget _maybeTvDiscoverDetailFrame({
  required bool tv,
  required String title,
  required String kicker,
  required String metadata,
  required List<Song> songs,
  required VoidCallback? onPlayAll,
  required VoidCallback? onShuffle,
  required Widget child,
}) {
  if (!tv) return child;
  return TvDiscoverDetailFrame(
    title: title,
    kicker: kicker,
    metadata: metadata,
    songs: songs,
    onPlayAll: onPlayAll,
    onShuffle: onShuffle,
    child: child,
  );
}

/// 发现页内的行内空态（区块级 / 详情页级共用一套规格）。
///
/// **为什么抽出来**：这个文件里原本有四套互不相同的空态——
/// 裸 `Center(Text('暂无数据'))`（946 / 1256）、裸 `Padding(all:16) + Text`（511）、
/// 图标+标题+重试（1504 附近）、图标+标题+异常原文+重试（536 附近）。
/// 同一个页面上「没有内容」有四种长相，是「不够高级」最直接的来源之一。
///
/// 这里只统一**行内**那三处（轻量、不占满屏）；整页级的错误态保持原样不动，
/// 因为它的重试回调与骨架屏时序是耦合的。
Widget _buildInlineEmpty(BuildContext context, String text) {
  final cs = Theme.of(context).colorScheme;
  return Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.xl,
    ),
    child: Center(
      child: Text(
        text,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              // 空态是「没有内容」的说明，压到 onSurfaceVariant 一档，
              // 不要用默认正文色抢过真实内容。
              color: cs.onSurfaceVariant,
            ),
      ),
    ),
  );
}

/// 发现页区块容器：标题行 + 内容。
/// 标题行右侧可放额外 widget（如"查看更多"按钮）。
class _SectionBlock extends StatelessWidget {
  const _SectionBlock({
    required this.title,
    required this.child,
    this.trailing,
    this.leadingIcon,
  });

  final String title;
  final Widget child;
  final Widget? trailing;

  /// 标题前的小强调图标（P2-1：目前仅「概念新歌速递」用 tertiary 的
  /// auto_awesome；其余模块不传，保持标题行原样）。
  final IconData? leadingIcon;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final icon = leadingIcon;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          // 区块之间用 xl(24) 拉开、标题到内容用 sm(8) 收紧：
          // 原来上下都是 md(12)/sm(8)，五个区块彼此等距 = 没有分组，
          // 整页读起来是一条不间断的流。收紧标题与内容的关系、放大区块之间的关系，
          // 分组才立得住。
          //
          // **不能在宽屏改成「首块小、其余大」**：DiscoverSectionsSliver 在宽屏
          // 用 SliverCrossAxisGroup 把相邻两块并排，两块的顶部必须同高，否则并排会错位。
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.xl,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 20,
                  color: Theme.of(context).colorScheme.tertiary,
                ),
                const Gap(AppSpacing.xs),
              ],
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                  child: Text(
                    title,
                    // 编辑式落点（P2-2）：模块大标题取 baseline headlineSmall
                    // （24 / w600）；强调排版开启时主题已把 headlineSmall 切到
                    // emphasized 档（wght 轴 500），这里只锁定 baseline 字重，
                    // 不再额外叠 wght。
                    style: tt.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
        child,
      ],
    );
  }
}
