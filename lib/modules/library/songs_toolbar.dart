import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/glass/glass_mode.dart';
import '../../core/utils/app_toast.dart';
import '../../data/models/song.dart';
import '../../providers/listen_together_provider.dart';
import '../../utils/playlist_song_sort.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/m3e_sort_sheet.dart';

enum SongSortBy { title, artist, dateAdded }

/// 本地音乐「曲目」页的工具条状态：排序项 / 方向 / 随机播放 / 定位当前播放。
///
/// 抽出来是因为这些按钮从「列表上方的独立一行」移到了**页面顶栏同一行**
/// （用户要求）。顶栏属于 [LibraryPage]，而排序与滚动定位的状态原本住在
/// [SongsPage] 里 —— 用一个共享的 [ChangeNotifier] 把状态上提，两边都能读，
/// 避免把整个列表逻辑搬进顶栏。
class SongsToolbarController extends ChangeNotifier {
  static const String _kSortByKey = 'local_songs_sort_by';
  static const String _kSortDescKey = 'local_songs_sort_desc';

  SongSortBy _sortBy = SongSortBy.title;
  bool _sortDescending = false;

  SongSortBy get sortBy => _sortBy;
  bool get sortDescending => _sortDescending;

  /// 由 [SongsPage] 注册：顶栏点「随机播放」时执行。
  VoidCallback? onShuffle;

  /// 由 [SongsPage] 注册：顶栏点「定位」时执行。
  VoidCallback? onLocate;

  /// 由 [SongsPage] 回填：当前是否有可定位的播放项。
  bool get canLocate => _canLocate;
  bool _canLocate = false;

  /// 由 [SongsPage] 回填：本页当前是否有可操作的歌曲。
  ///
  /// 收藏 tab 的顶栏按钮与列表分处两棵树，页面为空态（没有收藏 / 搜索无匹配）
  /// 时顶栏并不知道，会出现「有排序按钮但下面什么都没有」。跟 [canLocate]
  /// 同款由页面回填，顶栏据此决定挂不挂这组按钮。
  bool get hasSongs => _hasSongs;
  bool _hasSongs = false;

  void setCanLocate(bool value) {
    if (_canLocate == value) return;
    _canLocate = value;
    // build 期间由子页面回填时会触发「setState during build」，延后一帧。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      notifyListeners();
    });
  }

  void setHasSongs(bool value) {
    if (_hasSongs == value) return;
    _hasSongs = value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      notifyListeners();
    });
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// 从本地偏好恢复上次的排序选择。
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    _sortBy = SongSortBy.values.firstWhere(
      (e) => e.name == prefs.getString(_kSortByKey),
      orElse: () => SongSortBy.title,
    );
    _sortDescending = prefs.getBool(_kSortDescKey) ?? false;
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kSortByKey, _sortBy.name);
    await prefs.setBool(_kSortDescKey, _sortDescending);
  }

  void pickSort(SongSortBy value) {
    // 切到新的排序项 → 重置为正序（与改造前一致）。
    _sortBy = value;
    _sortDescending = false;
    notifyListeners();
    _save();
  }

  void setAscending(bool ascending) {
    _sortDescending = !ascending;
    notifyListeners();
    _save();
  }

  /// 按当前排序项与方向排好序的副本。
  List<Song> sort(List<Song> input) {
    final songs = List<Song>.from(input);
    int compare<T>(T a, T b, int Function(T, T) asc) {
      final result = asc(a, b);
      return _sortDescending ? -result : result;
    }

    switch (_sortBy) {
      case SongSortBy.title:
        songs.sort(
          (a, b) => compare(
            a.displayName,
            b.displayName,
            (x, y) => pinyinSortKey(x).compareTo(pinyinSortKey(y)),
          ),
        );
      case SongSortBy.artist:
        songs.sort(
          (a, b) => compare(
            a.artist,
            b.artist,
            (x, y) => pinyinSortKey(x).compareTo(pinyinSortKey(y)),
          ),
        );
      case SongSortBy.dateAdded:
        if (_sortDescending) return songs.reversed.toList();
    }
    return songs;
  }
}

/// 顶栏右侧的随机播放 / 定位 / 排序三枚按钮。
///
/// 玻璃开时走 [AppIconButton]（正圆玻璃），关闭时回落 Material `IconButton`。
class SongsToolbarActions extends StatelessWidget {
  const SongsToolbarActions({super.key, required this.controller});

  final SongsToolbarController controller;

  @override
  Widget build(BuildContext context) {
    // 订阅玻璃开关：本 Row 里的 AppIconButton 内部自己订阅、能即时换型，
    // 但 M3ESortButton.glass 是**构造参数**，开关翻转后必须让本 Row 重建
    // 才会换成分支，否则会停在旧的 glass 值上。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildActions(context),
    );
  }

  Widget _buildActions(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIconButton(
            icon: const Icon(Icons.shuffle),
            tooltip: '随机播放',
            onPressed: controller.onShuffle,
          ),
          AppIconButton(
            icon: const Icon(Icons.my_location),
            tooltip: '定位当前播放',
            onPressed: controller.canLocate ? controller.onLocate : null,
          ),
          M3ESortButton<SongSortBy>(
            tooltip: '排序',
            // 与相邻 AppIconButton 同一套正圆玻璃（触发器换玻璃钮）。
            //
            // **必须跟全局开关走，不能硬编码 true**：M3ESortButton.glass 只表示
            // 「玻璃模式下换成玻璃钮」，判定本身在调用方。写死 true 会让玻璃
            // 关掉后这里仍是玻璃触发器 + 玻璃菜单（图标钮内部的 AppIconButton
            // 自带开关判断，所以只有下拉面板会露馅）。
            glass: kLiquidGlassSupported && kLiquidGlassEnabled.value,
            icon: controller.sortDescending
                ? Icons.arrow_downward_rounded
                : Icons.arrow_upward_rounded,
            current: controller.sortBy,
            options: const [
              (value: SongSortBy.title, label: '按标题'),
              (value: SongSortBy.artist, label: '按歌手'),
              (value: SongSortBy.dateAdded, label: '按添加时间'),
            ],
            onPicked: controller.pickSort,
            ascending: !controller.sortDescending,
            onDirectionChanged: controller.setAscending,
          ),
        ],
      ),
    );
  }
}

/// 一起听房主在房间里：本地音乐不能本地起播。
///
/// 本地文件没有可上报上游的 hash，房主起播后成员跟着拿到无法解析的曲目。
bool blockedByRoomOwnership(BuildContext context) {
  final session = context.read<ListenTogetherProvider>().session;
  if (session == null || !session.isOwner) return false;
  showToast('当前是「一起听」房主，房间里只能播放房间歌单中的在线歌曲', long: true);
  return true;
}
