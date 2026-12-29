import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';

import '../../core/build_flags.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/layout/page_layout.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/remote/tv_sheet_focus.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_text_context_menu.dart';
import '../../core/utils/app_toast.dart';
import '../../core/utils/audio_scanner.dart';
import '../../core/utils/permissions.dart';
import '../../data/models/song.dart';
import '../../modules/library/song_match_sheet.dart';
import '../../providers/cloud_upload_provider.dart';
import '../../providers/library_provider.dart';
import '../../providers/player_provider.dart';
import '../../providers/song_match_provider.dart';
import '../../widgets/tv_folder_picker_sheet.dart';
import '../../services/kugou_api/cloud_song_mapper.dart';
import '../../services/kugou_api/kugou_api_client.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_dialog.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/md3_pull_to_refresh.dart';
import '../../widgets/m3e_floating_toolbar.dart';
import '../../widgets/glass_floating_header.dart';
import '../../widgets/song_list_item.dart';
import '../player/secondary_mini_player.dart';
import 'cloud_capacity_card.dart';
import 'cloud_upload_queue_sheet.dart';
import '../../widgets/scroll_aware_app_bar.dart';

class CloudMusicPage extends StatefulWidget {
  const CloudMusicPage({super.key});

  @override
  State<CloudMusicPage> createState() => _CloudMusicPageState();
}

class _CloudMusicPageState extends State<CloudMusicPage> {
  List<Song> _songs = [];
  bool _isLoading = true;
  String? _error;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  /// 批量删除多选模式：true 时列表进入勾选态（按当前过滤列表下标选中）。
  bool _isSelectMode = false;
  final Set<int> _selectedIndices = {};

  /// 是否由本页持有「底部 chrome 让位」开关（见 [kPrimaryChromeSuppressed]）。
  bool _holdsChromeSuppression = false;

  /// 多选态 ↔ 底部 chrome 让位：非 TV 多选时隐藏二级迷你播放器并释放底部
  /// 预留，把底部让给 Vibrant 悬浮工具栏。
  void _syncSelectChromeSuppressed() {
    final bool want = !kTvBuild && _isSelectMode;
    if (want == _holdsChromeSuppression) return;
    _holdsChromeSuppression = want;
    kPrimaryChromeSuppressed.value = want;
  }

  void _releaseChromeSuppression() {
    if (!_holdsChromeSuppression) return;
    _holdsChromeSuppression = false;
    kPrimaryChromeSuppressed.value = false;
  }

  /// 云盘已用容量（按列表条目 filesize 求和）与云端歌曲总数。
  int _usedBytes = 0;
  int _cloudTotal = 0;
  /// 云盘总配额（get_list 响应内嵌配额字段时才有值；未见字段则只显示已用）。
  int? _quotaBytes;

  /// 上传队列空闲且有新增成功 → 去抖刷新云盘列表。
  Timer? _refreshDebounce;
  int _lastUploadGeneration = -1;
  late final CloudUploadProvider _uploadProvider;

  /// tv: 上传菜单弹层首项（从音乐库选择）的焦点节点。弹层此前漏接首焦点，
  /// TV 上打开后遥控无任何落点。
  final FocusNode _tvUploadMenuFirstNode =
      FocusNode(debugLabel: 'upload_menu_pick_songs');

  @override
  void initState() {
    super.initState();
    _loadCloudSongs();
    _uploadProvider = context.read<CloudUploadProvider>();
    _lastUploadGeneration = _uploadProvider.completedGeneration;
    _uploadProvider.addListener(_onUploadQueueChanged);
  }

  @override
  void dispose() {
    _uploadProvider.removeListener(_onUploadQueueChanged);
    _refreshDebounce?.cancel();
    _searchController.dispose();
    _tvUploadMenuFirstNode.dispose();
    // 页面卸载必须放开底部 chrome 让位，避免后续页面的播放器被全局开关藏掉。
    _releaseChromeSuppression();
    super.dispose();
  }

  /// 上传队列代次变化：空闲且新增成功后 2s 去抖刷新列表（覆盖批量连传）。
  void _onUploadQueueChanged() {
    if (_uploadProvider.completedGeneration == _lastUploadGeneration) return;
    _lastUploadGeneration = _uploadProvider.completedGeneration;
    _refreshDebounce?.cancel();
    _refreshDebounce = Timer(const Duration(seconds: 2), () {
      if (mounted) _loadCloudSongs(showLoading: false);
    });
  }

  /// 内存过滤：根据当前搜索词匹配 title / artist（不区分大小写、子串）。
  List<Song> get _filteredSongs {
    final q = _searchQuery.trim().toLowerCase();
    if (q.isEmpty) return _songs;
    return _songs.where((s) {
      return s.title.toLowerCase().contains(q) ||
          s.artist.toLowerCase().contains(q);
    }).toList();
  }

  /// 云盘歌曲加载上限，与服务端实际限制对齐。
  static const int _maxCloudSongs = 6000;

  /// 加载云盘歌曲列表。
  ///
  /// [showLoading] 为 true 时（首次进入/重试/上传删除后）显示全屏 loading；
  /// 下拉刷新传 false，保持列表可见，避免松手瞬间闪现全屏 loading。
  Future<void> _loadCloudSongs({bool showLoading = true}) async {
    if (!mounted) return;
    setState(() {
      _error = null;
      if (showLoading) _isLoading = true;
    });

    try {
      final api = KugouApiClient();
      if (!api.isLoggedIn) {
        if (mounted) {
          setState(() {
            _isLoading = false;
            _error = '请先登录';
          });
        }
        return;
      }

      const int pageSize = 100;
      // 向上取整，保证能拉到 _maxCloudSongs 首（100*60=6000）
      const int maxPages = (_maxCloudSongs + pageSize - 1) ~/ pageSize;

      final songs = <Song>[];
      var summedBytes = 0;
      int? serverUsed;
      int? serverMax;
      int? serverCount;
      for (int page = 1; page <= maxPages; page++) {
        final result =
            await api.getUserCloud(page: page, pagesize: pageSize, noCache: true);
        if (!mounted) return;

        if (result == null) {
          // 第一页失败才报错，后续页失败静默停止
          if (page == 1) {
            setState(() {
              _isLoading = false;
              _error = '加载失败，请稍后重试';
            });
            return;
          }
          break;
        }

        final data = result['data'];
        final list = _safeExtractList(data);
        if (list == null || list.isEmpty) break;

        // 容量/总数取响应权威字段（2026-10-11 真机实证 data 内含
        // used_size / max_size / availble_size / list_count；缺字段时
        // 回退本地求和与列表长度）
        if (page == 1) {
          final dm = _asMap(data);
          serverUsed = _intOf(dm?['used_size']);
          serverMax = _intOf(dm?['max_size']);
          serverCount =
              _intOf(dm?['list_count']) ?? _intOf(dm?['total']);
        }

        for (final e in list) {
          if (e is Map<String, dynamic>) {
            final song = mapCloudApiItemToSong(e);
            if (song.id.isNotEmpty) songs.add(song);
            // 求和兜底：响应缺 used_size 时按条目文件大小相加
            summedBytes += _itemSizeBytes(e);
          }
        }

        if (songs.length >= _maxCloudSongs) {
          songs.removeRange(_maxCloudSongs, songs.length);
          break;
        }
        if (list.length < pageSize) break;
      }

      setState(() {
        _songs = songs;
        _usedBytes = serverUsed ?? summedBytes;
        _quotaBytes = serverMax;
        _cloudTotal = serverCount ?? _songs.length;
        _isLoading = false;
      });

      // 列表就绪后触发云盘歌曲自动匹配（引擎内部有设置开关/7天冷却/
      // 500ms 限速；unawaited 不阻塞列表展示）。
      unawaited(SongMatchProvider.instance?.onCloudListLoaded(songs));
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _error = '加载失败：$e';
        });
      }
    }
  }

  /// 从本地音乐库弹出选歌面板（复用 LibraryProvider，无文件选择器）。
  ///
  /// 单击歌曲 = 加入上传队列；长按 = 进入多选模式，可勾选多首批量入队。
  Future<void> _showLocalSongPicker() async {
    final library = context.read<LibraryProvider>();
    // 尚未加载过本地音乐时先恢复上次扫描的缓存歌曲：
    // 修复「必须先切换到本地音乐 tab 加载过一次才能上传」的问题。
    if (library.allSongs.isEmpty) {
      await library.loadSavedSongs();
      if (!mounted) return;
    }
    final localSongs = library.allSongs.where((s) => !s.isOnline).toList();

    showGlassModalSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.7,
          maxChildSize: 0.9,
          builder: (context, scrollController) {
            // 多选模式选中集合（按列表下标）；非空即处于多选模式
            final selected = <int>{};
            return StatefulBuilder(
              builder: (context, setSheetState) {
                final inSelectMode = selected.isNotEmpty;
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, AppSpacing.sm),
                      child: Row(
                        children: [
                          Text(
                            '选择本地歌曲上传',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          const Spacer(),
                          if (inSelectMode)
                            TextButton(
                              onPressed: () {
                                setSheetState(() {
                                  if (selected.length == localSongs.length) {
                                    selected.clear();
                                  } else {
                                    selected.addAll(
                                      List.generate(
                                          localSongs.length, (i) => i),
                                    );
                                  }
                                });
                              },
                              child: Text(
                                selected.length == localSongs.length
                                    ? '取消全选'
                                    : '全选',
                              ),
                            )
                          else
                            Text(
                              '长按可多选',
                              style: Theme.of(context)
                                  .textTheme
                                  .bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          const Gap(AppSpacing.sm),
                          Text(
                            inSelectMode
                                ? '已选 ${selected.length} 首'
                                : '${localSongs.length} 首',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: localSongs.isEmpty
                          ? Center(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    Icons.library_music_outlined,
                                    size: 48,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant
                                        .withValues(alpha: 0.5),
                                  ),
                                  const Gap(AppSpacing.md),
                                  Text(
                                    '本地音乐库暂无歌曲\n请先到「我的音乐」扫描本地歌曲',
                                    textAlign: TextAlign.center,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            )
                          : ListView.builder(
                              controller: scrollController,
                              itemCount: localSongs.length,
                              itemBuilder: (context, index) {
                                final song = localSongs[index];
                                return SongListItem(
                                  song: song,
                                  // 多选模式：点击切换选中；普通模式：点击直接上传
                                  onTap: inSelectMode
                                      ? () {
                                          setSheetState(() {
                                            if (!selected.remove(index)) {
                                              selected.add(index);
                                            }
                                          });
                                        }
                                      : () {
                                           Navigator.of(sheetContext).pop();
                                           _enqueueSongs([song]);
                                         },
                                  onLongPress: inSelectMode
                                      ? null
                                      : () {
                                          setSheetState(() {
                                            selected.add(index);
                                          });
                                        },
                                  // tv: 遥控 OK 长按 = 长按语义（选中该行进多选），
                                  // 与 onLongPress 同一动作；SongListItem 的整行
                                  // DpadFocusable 接线由 widgets/song_list_item.dart
                                  // 承担（仅 kTvBuild 编入）。
                                  onContextMenuOverride: kTvBuild
                                      ? (inSelectMode
                                            ? null
                                            : () {
                                                setSheetState(() {
                                                  selected.add(index);
                                                });
                                              })
                                      : null,
                                  isSelectMode: inSelectMode,
                                  isSelected: selected.contains(index),
                                  onSelectToggle: () {
                                    setSheetState(() {
                                      if (!selected.remove(index)) {
                                        selected.add(index);
                                      }
                                    });
                                  },
                                );
                              },
                            ),
                    ),
                    // 多选模式底部：批量上传按钮
                    if (inSelectMode)
                      SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.xs, AppSpacing.lg, AppSpacing.md),
                          child: SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: () {
                                final batch = selected.map(
                                  (i) => localSongs[i],
                                ).toList();
                                Navigator.of(sheetContext).pop();
                                _enqueueSongs(batch);
                              },
                              icon: const Icon(Icons.cloud_upload_outlined),
                              label: Text('上传已选 ${selected.length} 首'),
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  /// 上传入口菜单：从音乐库选择 / 上传文件夹，并内联「匹配官方曲库」开关
  /// （实时生效并持久化，对未开始的上传任务生效）。
  void _showUploadMenu() {
    _uploadProvider.ensureMatchLoaded();
    showGlassM3EModalSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        return SafeArea(
          child: TvSheetFocus(
          targetNode: _tvUploadMenuFirstNode,
          child: Consumer<CloudUploadProvider>(
            builder: (context, up, _) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ListTile(
                    focusNode: _tvUploadMenuFirstNode,
                    leading: const Icon(Icons.library_music_outlined),
                    title: const Text('从音乐库选择'),
                    subtitle: const Text('上传已扫描的本地歌曲，支持多选'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _showLocalSongPicker();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.folder_open),
                    title: const Text('上传文件夹'),
                    subtitle: const Text('选择文件夹，音频文件全部加入上传队列'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _uploadFromFolder();
                    },
                  ),
                  const Divider(height: 1),
                  AppSwitchTile(
                    value: up.matchEnabled,
                    onChanged: (v) => up.setMatchEnabled(v),
                    title: const Text('匹配官方曲库'),
                    subtitle: const Text(
                      '上传前按文件哈希匹配，命中后显示官方歌名、歌手与歌词',
                    ),
                  ),
                ],
              );
            },
          ),
          ),
        );
      },
    );
  }

  /// 把所选歌曲加入上传队列（队列由 CloudUploadProvider 常驻处理，
  /// 页面退出不中断），并打开队列面板展示进度。
  void _enqueueSongs(List<Song> batch) {
    if (batch.isEmpty) return;
    final added = _uploadProvider.enqueueSongs(batch);
    if (added > 0) {
      final skipped = batch.length - added;
      showToast(
        skipped > 0 ? '已加入 $added 首，$skipped 首已在队列中' : '已加入上传队列 $added 首',
      );
      showCloudUploadQueueSheet(context);
    } else {
      showToast('所选歌曲已在队列中');
    }
  }

  /// 文件夹上传：SAF 目录选择 → 递归扫描音频（扩展名白名单 +
  /// isolate 读取标签元数据）→ 确认对话框 → 加入上传队列。
  Future<void> _uploadFromFolder() async {
    final granted = await requestStoragePermission();
    if (!mounted) return;
    if (!granted) {
      showToast('需要存储权限才能读取本地文件', long: true);
      return;
    }
    // 先试系统 SAF 选择器，打不开（PICKER_UNAVAILABLE，TV 常见）才兜底内置
    // 目录选择弹层；内置返回的是真实文件系统路径。
    final dir = await pickFolderTv(context, title: '选择上传文件夹');
    if (!mounted) return;
    if (dir == null) return; // 用户取消
    // 目录选择服务只换算主存储（primary:）路径；SD 卡/OTG 等非主存储
    // 换算结果不会是真实存在的目录，在此拦截并说明。
    if (!Directory(dir).existsSync()) {
      showToast('该存储位置暂不支持，请选择内部存储中的文件夹', long: true);
      return;
    }
    showToast('正在扫描文件夹…');
    final files = collectAudioFiles([dir]);
    if (!mounted) return;
    if (files.isEmpty) {
      showToast('该文件夹内没有音频文件');
      return;
    }
    final metas = await compute(scanAudioFilesInIsolate, files);
    if (!mounted) return;
    if (metas.isEmpty) {
      showToast('没有可读取的音频文件');
      return;
    }
    var totalBytes = 0;
    for (final m in metas) {
      try {
        totalBytes += File((m['filePath'] as String?) ?? '').lengthSync();
      } catch (_) {}
    }
    final dirName = dir.split('/').where((s) => s.isNotEmpty).last;
    final ok = await showGlassConfirmDialog(
      context: context,
      title: '上传「$dirName」？',
      content:
          '共找到 ${metas.length} 个音频文件（约 ${_formatSize(totalBytes)}），'
          '将加入上传队列逐个上传。\n'
          '匹配官方曲库：${_uploadProvider.matchEnabled ? '开' : '关'}'
          '（可在上传菜单或队列面板中切换）。',
      confirmText: '加入队列',
    );
    if (ok != true || !mounted) return;
    final added = _uploadProvider.enqueueScannedFiles(metas);
    if (added > 0) {
      showToast('已加入上传队列 $added 首');
      showCloudUploadQueueSheet(context);
    } else {
      showToast('音频文件已在队列中');
    }
  }

  String _formatSize(int bytes) {
    if (bytes >= 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)}GB';
    }
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
    }
    return '${(bytes / 1024).toStringAsFixed(0)}KB';
  }

  /// 云盘列表条目的文件大小（filesize/fileSize/size 任一，缺失返回 0）。
  static int _itemSizeBytes(Map<String, dynamic> item) {
    for (final key in const ['filesize', 'fileSize', 'size']) {
      final v = item[key];
      if (v is num && v > 0) return v.toInt();
      if (v is String) {
        final n = int.tryParse(v);
        if (n != null && n > 0) return n;
      }
    }
    return 0;
  }

  /// 安全读取响应中的整数字段（num 或数字字符串；缺失/非法返回 null）。
  static int? _intOf(dynamic v) {
    if (v is num && v >= 0) return v.toInt();
    if (v is String) {
      final n = int.tryParse(v);
      if (n != null && n >= 0) return n;
    }
    return null;
  }

  static Map<String, dynamic>? _asMap(dynamic v) {
    if (v is Map<String, dynamic>) return v;
    if (v is String) {
      try {
        final decoded = jsonDecode(v);
        if (decoded is Map<String, dynamic>) return decoded;
      } catch (_) {}
    }
    return null;
  }

  /// 安全地从响应字段提取歌曲列表。
  /// 兼容以下情况：
  /// 1. 字段本身就是 List（直接返回）。
  /// 2. 字段是 Map 且 info/list 字段本身是 List。
  /// 3. 字段是 Map 且 info/list 字段是 JSON 编码的字符串（酷狗部分接口
  ///    偶发返回 `data = {"info": "[{...},...]"}` 这种格式，
  ///    直接 `as List<dynamic>?` 会抛类型转换异常）。
  /// 4. 字段是 JSON 编码的字符串本身。
  /// 解析失败返回 null（按空列表处理）。
  static List<dynamic>? _safeExtractList(dynamic data) {
    if (data is List) return data;
    if (data is String) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is List) return decoded;
        if (decoded is Map) {
          final inner = decoded['info'] ?? decoded['list'];
          if (inner is List) return inner;
          if (inner is String) {
            final innerDecoded = jsonDecode(inner);
            if (innerDecoded is List) return innerDecoded;
          }
        }
      } catch (_) {
        return null;
      }
      return null;
    }
    if (data is Map<String, dynamic>) {
      for (final key in const ['info', 'list']) {
        final inner = data[key];
        if (inner is List) return inner;
        if (inner is String) {
          try {
            final decoded = jsonDecode(inner);
            if (decoded is List) return decoded;
          } catch (_) {
            // 继续尝试下个字段
          }
        }
      }
    }
    return null;
  }


  @override
  Widget build(BuildContext context) {
    // 液态玻璃开关翻转（含冷启动从持久化载入）时本页必须自己重建：
    // GlassLayer 只换宿主 Scope，缓存的页面子树不会重跑 build，否则
    // extendBodyBehindAppBar / 栏体透明度 / 顶部内衬会一直停在旧值
    // （charts_page.dart 的同一条教训）。
    return ListenableBuilder(
      listenable: kLiquidGlassEnabled,
      builder: (context, _) => _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    final bool glass = glassAppBarFloats();
    // 毛玻璃顶栏（与液态玻璃互斥）：沿用同一套「浮顶栏 + 浮层头部」布局，
    // 只是栏体背景换成模糊。
    final bool floats = glass || frostAppBarFloats(context);
    return Scaffold(
      // 玻璃 / 毛玻璃态 body 延伸到顶栏之下：这是「顶栏背后有内容可被采样」的前提。
      extendBodyBehindAppBar: floats,
      // 五件套统一走 [glassAppBar]；本页顶栏没有 bottom，遮罩铺满整条栏。
      appBar: glassAppBar(
        context,
        // 多选态：返回键先退出多选（非 TV 顶栏不再挤动作按钮，计数与动作在
        // 底部 Vibrant 悬浮工具栏；TV 保留原顶栏路径）。
        leading: _isSelectMode
            ? AppBackButton(onPressed: _exitSelectMode)
            : glassBackLeading(context),
        title: Text(
          kTvBuild && _isSelectMode
              ? '已选 ${_selectedIndices.length} 首'
              : '云盘音乐',
        ),
        actions: _isSelectMode
            ? (kTvBuild
                  ? [
                      AppIconButton(
                        tooltip: '全选',
                        icon: const Icon(Icons.select_all),
                        onPressed: _toggleSelectAll,
                      ),
                      AppIconButton(
                        tooltip: '取消',
                        icon: const Icon(Icons.close),
                        onPressed: _exitSelectMode,
                      ),
                    ]
                  : const <Widget>[])
            : [
                AppIconButton(
                  tooltip: '多选删除',
                  icon: const Icon(Icons.checklist),
                  onPressed: _enterSelectMode,
                ),
                AppIconButton(
                  tooltip: '上传音乐',
                  icon: const Icon(Icons.cloud_upload_outlined),
                  onPressed: _showUploadMenu,
                ),
              ],
      ),
      body: Stack(
        children: [
          ContentWidth(
            child: SecondaryMiniPlayerHost(
              child: _isLoading
              ? const Center(child: M3ELoadingIndicator())
              : _error != null
              ? _buildError()
              : _songs.isEmpty
              ? Md3PullToRefresh(
                  onRefresh: () => _loadCloudSongs(showLoading: false),
                  child: ListView(
                    // 空态没有浮层头部，首屏内容必须自己避开浮顶栏（用完整
                    // 2× 内衬：空态图标与文案属"文字"，要离开渐隐区）。
                    // 显式 padding 关掉了自动补白，系统净空也要补回来。
                    padding: EdgeInsets.only(
                      top: floats ? _glassTopInset : 0,
                      bottom: floats
                          ? MediaQuery.paddingOf(context).bottom
                          : 0,
                    ),
                    children: [_buildEmpty()],
                  ),
                )
              : floats
              ? GlassFloatingHeader(
                  // 内衬在**页面 context** 算好传进去：组件在 body 内读
                  // `viewPadding.top` 会被 Scaffold 清成 0，少一整个
                  // 状态栏高度（实测 56 而非 80）。
                  topInset: glassTopContentInset(context),
                  // 头部（上传横幅 / 容量卡 / 计数行 / 搜索框）在玻璃态**浮**在
                  // 列表之上：占位时列表从头部下方才开始，玻璃背后永远是空白的
                  // 页面底，内容透不出来（真机反馈「底下无法透过内容」）。
                  // 浮层实现见 [GlassFloatingHeader]（全仓统一）。
                  header: _buildHeaderStack(glass),
                  // 下拉刷新必须放在 GlassFloatingHeader 子树内：让 ambient
                  // MediaQuery.padding.top 带上浮层头部实测高度，浮顶栏 / 毛玻璃
                  // 档下的刷新指示器才会避让到头部的下方（放在外面只读到顶栏高，
                  // 指示器会压在头部上）。
                  child: Md3PullToRefresh(
                    onRefresh: () => _loadCloudSongs(showLoading: false),
                    child: _buildSongList(glass),
                  ),
                )
              : Md3PullToRefresh(
                  onRefresh: () => _loadCloudSongs(showLoading: false),
                  child: Column(
                    children: [
                      _buildHeaderStack(glass),
                      Expanded(child: _buildSongList(glass)),
                    ],
                  ),
                ),
            ),
          ),
          if (!kTvBuild && _isSelectMode) _buildSelectToolbar(),
        ],
      ),
    );
  }

  /// 非玻璃态的头部 + 列表（原结构，逐像素不变）。
  Widget _buildHeaderStack(bool glass) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!_isSelectMode) const CloudUploadBanner(),
        if (!_isSelectMode)
          CloudCapacityCard(
            usedBytes: _usedBytes,
            quotaBytes: _quotaBytes,
            songCount: _cloudTotal > 0 ? _cloudTotal : _songs.length,
            onPlayAll: _songs.isEmpty
                ? null
                : () => context.read<PlayerProvider>().playCloudPlaylist(
                    _songs,
                    0,
                  ),
          ),
        if (!_isSelectMode) _buildHeader(),
        if (!_isSelectMode) _buildSearchBar(),
      ],
    );
  }

  /// 列表本体（玻璃态由 [GlassFloatingHeader] 盖在上方并让位）。
  ///
  /// 玻璃态**不写 padding**：让位由组件的 MediaQuery 注入，`ListView` 会自动
  /// 消费成 `padding.top`（视口仍从 y=0 铺满，内容才能滚到头部背后）。
  Widget _buildSongList(bool glass) {
    final Widget list = _filteredSongs.isEmpty
        ? _buildNoMatch()
        : ListView.builder(
            itemCount: _filteredSongs.length,
            itemBuilder: (context, index) {
              final song = _filteredSongs[index];
              return SongListItem(
                song: song,
                onTap: () {
                  context.read<PlayerProvider>().playCloudPlaylist(
                    _filteredSongs,
                    index,
                  );
                },
                onMoreTap: _isSelectMode ? null : () => _showSongMoreMenu(song),
                isSelectMode: _isSelectMode,
                isSelected: _selectedIndices.contains(index),
                onSelectToggle: () => _toggleSelect(index),
                onLongPress: _isSelectMode ? _toggleSelectAll : null,
              );
            },
          );
    return Column(
      children: [
        Expanded(child: list),
        // TV 保留旧底部按钮；非 TV 走页面底部的 Vibrant 悬浮工具栏。
        if (kTvBuild && _isSelectMode) _buildSelectActionBar(),
      ],
    );
  }

  /// 非浮层场景（空态 / 错误态）的顶部内衬：玻璃态要避开浮顶栏，否则首屏
  /// 内容躲在顶栏背后。这里用完整 2×（那是空态图标/文案，属"文字"）。
  double get _glassTopInset => glassTopContentInsetWithMask(context);

  /// 进入批量删除多选模式。
  void _enterSelectMode() {
    setState(() {
      _isSelectMode = true;
      _selectedIndices.clear();
    });
    _syncSelectChromeSuppressed();
  }

  /// 退出多选模式并清空选中。
  void _exitSelectMode() {
    setState(() {
      _isSelectMode = false;
      _selectedIndices.clear();
    });
    _syncSelectChromeSuppressed();
  }

  /// 切换某一下标的选中状态。
  void _toggleSelect(int index) {
    setState(() {
      if (!_selectedIndices.remove(index)) {
        _selectedIndices.add(index);
      }
    });
  }

  /// 全选 / 取消全选（作用于当前过滤后的可见列表）。
  void _toggleSelectAll() {
    setState(() {
      if (_selectedIndices.length == _filteredSongs.length) {
        _selectedIndices.clear();
      } else {
        _selectedIndices
            .addAll(List.generate(_filteredSongs.length, (i) => i));
      }
    });
  }

  /// 列表项三点菜单：单曲匹配在线 + 删除入口。
  void _showSongMoreMenu(Song song) {
    final colorScheme = Theme.of(context).colorScheme;
    showGlassM3EModalSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.music_note),
              title: Text(song.displayName),
              subtitle: Text(song.artist),
            ),
            const Divider(height: 1),
            // 云盘 hash 非官方曲库 hash：匹配在线歌曲后可用精确歌词/评论区
            ListTile(
              leading: const Icon(Icons.manage_search),
              title: const Text('匹配在线'),
              onTap: () {
                Navigator.of(sheetContext).pop();
                showSongMatchSheet(context, song);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline, color: colorScheme.error),
              title: Text(
                '删除',
                style: TextStyle(color: colorScheme.error),
              ),
              onTap: () {
                Navigator.of(sheetContext).pop();
                _confirmDelete([song]);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 多选态 Vibrant 悬浮工具栏（非 TV）：已选 N 首 + 全选 / 删除所选 + 主操作
  /// 「退出」；左右 16、底 = 手势条净空 + 12。玻璃开时由 [M3EFloatingToolbar]
  /// 内部换 prism 玻璃胶囊与玻璃圆钮。
  Widget _buildSelectToolbar() {
    final int total = _filteredSongs.length;
    final int selectedCount = _selectedIndices.length;
    final bool allSelected = total > 0 && selectedCount == total;
    return Positioned(
      left: AppSpacing.lg,
      right: AppSpacing.lg,
      bottom: MediaQuery.viewPaddingOf(context).bottom + AppSpacing.md,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: M3EFloatingToolbar(
            label: '已选 $selectedCount 首',
            primaryLabel: '退出',
            primaryIcon: Icons.close,
            primaryTooltip: '退出多选',
            primaryKey: const ValueKey('cloud-select-exit'),
            onPrimary: _exitSelectMode,
            actions: <M3EFloatingToolbarAction>[
              M3EFloatingToolbarAction(
                icon: allSelected ? Icons.deselect : Icons.select_all,
                tooltip: allSelected ? '取消全选' : '全选',
                widgetKey: const ValueKey('cloud-select-all'),
                onPressed: total == 0 ? null : _toggleSelectAll,
              ),
              M3EFloatingToolbarAction(
                icon: Icons.delete_outline,
                tooltip: '删除所选',
                destructive: true,
                widgetKey: const ValueKey('cloud-select-delete'),
                onPressed: selectedCount == 0
                    ? null
                    : () {
                        final songs = _selectedIndices
                            .map((i) => _filteredSongs[i])
                            .toList();
                        _confirmDelete(songs);
                      },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 多选模式底部操作栏（仅 TV 保留旧路径）：删除所选。
  Widget _buildSelectActionBar() {
    final colorScheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.xs, AppSpacing.lg, AppSpacing.sm),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: colorScheme.error,
              foregroundColor: colorScheme.onError,
            ),
            onPressed: _selectedIndices.isEmpty
                ? null
                : () {
                    final songs = _selectedIndices
                        .map((i) => _filteredSongs[i])
                        .toList();
                    _confirmDelete(songs);
                  },
            icon: const Icon(Icons.delete_outline),
            label: Text('删除所选 ${_selectedIndices.length} 首'),
          ),
        ),
      ),
    );
  }

  /// 删除确认对话框，确认后调用 [_deleteCloudSongs] 并刷新列表。
  Future<void> _confirmDelete(List<Song> songs) async {
    if (songs.isEmpty) return;
    final ok = await showGlassConfirmDialog(
      context: context,
      title: songs.length > 1 ? '删除所选 ${songs.length} 首歌曲？' : '删除这首歌曲？',
      content: '删除后云端文件不可恢复，请谨慎操作。',
      confirmText: '删除',
      destructive: true,
    );
    if (ok != true || !mounted) return;

    final r = await _deleteCloudSongs(songs);
    if (!mounted) return;
    if (r.ok) {
      if (_isSelectMode) _exitSelectMode();
      showToast('已删除 ${songs.length} 首', long: true);
      await _loadCloudSongs();
    } else {
      showToast('删除失败：${r.reason ?? '未知错误'}', long: true);
    }
  }

  /// 删除云盘歌曲（单首/批量共用）。
  ///
  /// 优先用 fileid(kv_id)+album_audio_id（服务端精确删除），
  /// fileId 缺失（旧数据）时回退 hash。返回 (ok, reason)。
  Future<({bool ok, String? reason})> _deleteCloudSongs(
    List<Song> songs,
  ) async {
    final api = KugouApiClient();
    if (!api.isLoggedIn) return (ok: false, reason: '未登录');
    final fileids = <String>[];
    final albumAudioIds = <String>[];
    final hashes = <String>[];
    for (final s in songs) {
      if (s.fileId != null) {
        fileids.add(s.fileId.toString());
        albumAudioIds.add(s.albumAudioId ?? '0');
      } else {
        hashes.add(s.id);
      }
    }
    final result = await api.deleteCloudSongs(
      fileids: fileids.isEmpty ? null : fileids,
      albumAudioIds: albumAudioIds.isEmpty ? null : albumAudioIds,
      hashes: hashes.isEmpty ? null : hashes,
    );
    if (result?['status'] == 1) return (ok: true, reason: null);
    return (ok: false, reason: (result?['msg'] ?? '未知错误').toString());
  }

  /// 计数行：只在「已加载数 < 云端总数」时渲染，说明还有多少没拉下来。
  ///
  /// 「播放全部」已上提到容量卡右侧的方形按钮，这行不再放任何操作。
  Widget _buildHeader() {
    if (_cloudTotal <= _songs.length) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.sm),
      child: Row(
        children: [
          Flexible(
            child: Text(
              '共 ${_songs.length} 首（云端共 $_cloudTotal 首）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    final colorScheme = Theme.of(context).colorScheme;
    final bool glass = kLiquidGlassSupported && kLiquidGlassEnabled.value;
    final Widget field = TextField(
      controller: _searchController,
      contextMenuBuilder: buildAppTextContextMenu,
      decoration: InputDecoration(
        hintText: '搜索云盘歌曲',
        hintStyle: Theme.of(context)
            .textTheme
            .bodyMedium
            ?.copyWith(color: colorScheme.onSurfaceVariant),
        prefixIcon: Icon(
          Icons.search,
          size: 20,
          color: colorScheme.onSurfaceVariant,
        ),
        suffixIcon: _searchQuery.isNotEmpty
            ? IconButton(
                icon: Icon(
                  Icons.clear,
                  size: 18,
                  color: colorScheme.onSurfaceVariant,
                ),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
              )
            : null,
        filled: true,
        // 玻璃模式填充改透明：外层 LiquidGlass 成为可视层
        // （与搜索页 / 本地音乐搜索框同口径）。
        fillColor: glass
            ? Colors.transparent
            : colorScheme.surfaceContainerHighest,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(20),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: AppSpacing.none),
        isDense: true,
      ),
      onChanged: (value) => setState(() => _searchQuery = value),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.sm,
      ),
      child: glass
          ? prismThemed(
              context,
              prism.LiquidGlass(
                style: glassPillStyleOf(context),
                child: Padding(
                  // 胶囊比输入框大一圈：给按压形变留空间（同搜索页）。
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: field,
                ),
              ),
            )
          : field,
    );
  }

  Widget _buildNoMatch() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.search_off,
            size: 48,
            color: cs.onSurfaceVariant.withValues(alpha: 0.5),
          ),
          const Gap(AppSpacing.md),
          Text(
            '没有匹配 "${_searchQuery.trim()}" 的歌曲',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.cloud_off,
            size: 64,
            color: cs.onSurfaceVariant.withValues(alpha: 0.4),
          ),
          const Gap(AppSpacing.md),
          Text(
            '云盘暂无音乐',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
          ),
          const Gap(AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxl),
            child: Text(
              '在酷狗音乐 App 中上传歌曲后即可在此查看',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
              textAlign: TextAlign.center,
            ),
          ),
          const Gap(AppSpacing.lg),
          FilledButton.tonalIcon(
            onPressed: _loadCloudSongs,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('刷新'),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.error_outline,
            size: 64,
            color: cs.error.withValues(alpha: 0.5),
          ),
          const Gap(AppSpacing.md),
          Text(
            _error!,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
            textAlign: TextAlign.center,
          ),
          const Gap(AppSpacing.lg),
          FilledButton.tonal(
            onPressed: _loadCloudSongs,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}
