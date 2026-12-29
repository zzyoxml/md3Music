import 'package:flutter/material.dart';import 'dart:async';

import 'package:m3e_core/m3e_core.dart';

import '../core/services/playlist_track_add_retry_service.dart';

import '../core/utils/app_toast.dart';
import '../data/models/song.dart';
import '../services/kugou_api/kugou_api_client.dart';
import '../services/kugou_api/kugou_models.dart';
import '../utils/playlist_order_utils.dart';
import '../utils/playlist_write_payload.dart';
import 'smart_artwork_image.dart';

/// 「添加到歌单」共享对话框：歌曲列表项菜单与播放页更多菜单共用。
///
/// 从 FullPlayer 的私有实现原样迁移（含去重检查、乐观更新与后台同步），
/// 供多处复用；行为与原实现保持一致。
///
/// 添加前先检查歌曲是否已在歌单中（用 global_collection_id 拉取歌单歌曲，
/// 按歌曲 hash 判断），存在则不执行——这是公开版偏好。

/// 弹出「添加到歌单」对话框。
Future<void> showAddToPlaylistDialog(
  BuildContext context,
  dynamic song,
) async {
  // 云盘歌曲是无效写入：id 为云盘文件 hash 而非官方曲库 hash，写进用户歌单
  // 后在歌单里刷不出这条记录（见 Song.supportsLibraryWrite）。UI 侧已不提供
  // 入口，这里再兜一层，防止将来新增调用点把云盘歌带进来。
  if (song is Song && !song.supportsLibraryWrite) {
    showToast('云盘歌曲不支持添加到歌单', long: true);
    return;
  }
  final api = KugouApiClient();
  if (!api.isLoggedIn) {
    showToast('请先登录', long: true);
    return;
  }

  showDialog(
    context: context,
    builder: (dialogContext) {
      return FutureBuilder<List<Map<String, dynamic>>?>(
        future: loadUserPlaylistsSorted(api),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const AlertDialog(
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  M3ELoadingIndicator(
                    constraints: BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                  ),
                  SizedBox(height: 16),
                  Text('加载歌单中...'),
                ],
              ),
            );
          }

          if (snapshot.hasError || snapshot.data == null) {
            return AlertDialog(
              title: const Text('错误'),
              content: const Text('获取歌单失败'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('关闭'),
                ),
              ],
            );
          }

          final playlists = snapshot.data!;

          if (playlists.isEmpty) {
            return AlertDialog(
              title: const Text('我的歌单'),
              content: const Text('暂无歌单，请先创建歌单'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('关闭'),
                ),
              ],
            );
          }

          return AlertDialog(
            title: const Text('添加到歌单'),
            content: SizedBox(
              width: 300,
              height: 400,
              child: ListView.builder(
                itemCount: playlists.length,
                itemBuilder: (context, index) {
                  final playlist = playlists[index];
                  final name =
                      (playlist['name'] ?? playlist['specialname'] ?? '未知歌单')
                          .toString();
                  // 优先使用模型解析后的 songCount，再尝试原始字段
                  final songCount =
                      playlist['songCount'] ??
                      playlist['songcount'] ??
                      playlist['song_count'] ??
                      playlist['count'] ??
                      0;
                  final coverUrl = playlist['coverUrl']?.toString();

                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                    ),
                    leading: SmartArtworkImage(
                      artworkUri: coverUrl,
                      size: 44,
                      borderRadius: 6,
                    ),
                    title: Text(name),
                    subtitle: Text('$songCount 首'),
                    onTap: () {
                      Navigator.pop(dialogContext);
                      addSongToPlaylist(song, playlist);
                    },
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('取消'),
              ),
            ],
          );
        },
      );
    },
  );
}

/// 拉取用户歌单并解析为「添加到歌单」对话框所需的 Map 列表，
/// 再按收藏页「创建的歌单」自定义顺序原地排序后返回。
///
/// 用 [KugouApiClient.getAllUserPlaylists] 按页拉全后再过滤自建歌单：原先只拉第 1 页
/// 50 条，再剔除「我喜欢」与收藏歌单后，排在 50 名之后的自建歌单永远进不了弹窗。
/// 同时 noCache: true 绕过服务端约 2 分钟的 apicache（与收藏页下拉刷新一致），
/// 避免收藏页刚建完歌单，重开此弹窗仍读到旧缓存列表。
/// 返回 null 表示请求失败（与旧逻辑中 snapshot.data == null 等价）。
Future<List<Map<String, dynamic>>?> loadUserPlaylistsSorted(
  KugouApiClient api,
) async {
  final resp = await api.getAllUserPlaylists(noCache: true);
  if (resp == null) return null;
  final data = resp['data'];
  List<dynamic> rawPlaylists = [];
  if (data is List) {
    rawPlaylists = data;
  } else if (data is Map) {
    rawPlaylists = data['info'] ?? data['list'] ?? data['special_list'] ?? [];
  }

  // 使用 KugouPlaylistBrief 模型解析，确保字段名映射正确
  // 只显示用户自己创建的歌单 (type=0)
  final playlists = <Map<String, dynamic>>[];
  for (final item in rawPlaylists) {
    final json = item as Map<String, dynamic>;
    final brief = KugouPlaylistBrief.fromJson(json);
    if (brief.type != 0) continue;
    // 排除「我喜欢」默认收藏歌单：收藏走红心机制，不走添加到歌单
    // （判定与 FavoritesProvider 一致：name == '我喜欢' || is_def == 2）
    if (brief.name == '我喜欢' || json['is_def'] == 2) continue;
    // 将模型数据转回 Map 以便 UI 使用（包含正确的字段值）
    playlists.add({
      'name': brief.name,
      'songCount': brief.songCount,
      'coverUrl': brief.coverUrl,
      'listid': brief.listId.isEmpty ? brief.id : brief.listId,
      'specialid': brief.id,
      'global_collection_id': brief.globalCollectionId,
      'type': brief.type,
      // 保留原始 JSON 用于 API 调用
      ...json,
    });
  }

  await PlaylistOrderUtils.sortCreatedPlaylistMaps(playlists);
  return playlists;
}

/// 将歌曲添加到指定歌单。
///
/// 不依赖对话框的 BuildContext：调用时对话框刚被 pop，其子树会在退出动画
/// 结束后卸载；若用该 context 做 mounted 检查，await 网络请求后必然
/// 提前 return，导致"第一次点击没反应"（issue #66）。
/// showToast 为全局 Fluttertoast，API 调用为后台异步，均无需挂载中的 context。
Future<void> addSongToPlaylist(
  dynamic song,
  Map<String, dynamic> playlist,
) async {
  final api = KugouApiClient();
  final listid =
      playlist['listid']?.toString() ?? playlist['list_id']?.toString() ?? '';
  final globalCollectionId =
      playlist['global_collection_id']?.toString() ??
      playlist['gid']?.toString() ??
      '';

  if (listid.isEmpty) {
    showToast('歌单ID无效', long: true);
    return;
  }

  final name = (playlist['name'] ?? playlist['specialname'] ?? '未知歌单')
      .toString();

  // 公开版偏好：添加前先检查歌曲是否已在歌单中，存在则不执行。
  // 用 global_collection_id 拉取歌单歌曲，按歌曲 hash（song.id）判断是否已存在。
  try {
    final gid = globalCollectionId.isNotEmpty ? globalCollectionId : listid;
    final existing = await api.getPlaylistTrackAll(
      id: gid,
      page: 1,
      pagesize: 100,
    );
    if (existing != null) {
      final songHash = song.id?.toString().toLowerCase() ?? '';
      final already = existing.any((s) => s.hash.toLowerCase() == songHash);
      if (already) {
        showToast('已在歌单「$name」中');
        return;
      }
    }
  } catch (_) {
    // 查询失败不阻断添加，继续走原逻辑
  }

  // 乐观更新：立即显示成功，后台同步到酷狗服务器
  showToast('已添加到「$name」');

  // 构造歌曲数据 — 酷狗API要求的格式：歌名|hash|albumId|albumAudioId
  final songData = buildTrackAddData(song);
  debugPrint(
    '[AddToPlaylist] listid=$listid name=${playlist['name']} songData=$songData',
  );

  // 后台同步，不阻塞 UI：返回 null 时本次每 2min 重试共 3 轮（第 2/4/6 分钟），
  // 任一次成功即停止后续重试并清出持久化队列；仍失败留给下次启动重试。
  unawaited(PlaylistTrackAddRetryService.instance.syncNewAdd(
    listid: listid,
    globalCollectionId: globalCollectionId,
    listName: name,
    songData: songData,
    songHash: song.id?.toString().toLowerCase() ?? '',
    onSyncFailed: () {
      showToast('同步到服务器失败，将在下次启动时重试', long: true);
    },
  ));
}
