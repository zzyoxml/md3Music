import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/favorite_list_paging.dart';
import 'package:md3music/widgets/add_to_playlist_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 用真实 `loadFavoritePages` 分页合并模拟 `getAllUserPlaylists`：既验证对话框改走
/// 全量接口（`getUserPlaylist` 若被调用会因 Fake 抛错而立即失败），又验证跨页合并后
/// 过滤自建歌单不再受第 1 页 50 条截断。
class _FakePlaylistApi extends Fake implements KugouApiClient {
  _FakePlaylistApi(this.pages);

  final Map<int, Map<String, dynamic>> pages;
  final List<bool> noCacheCalls = <bool>[];

  @override
  Future<Map<String, dynamic>?> getAllUserPlaylists({bool noCache = false}) {
    noCacheCalls.add(noCache);
    return loadFavoritePages(
      pageSize: 30,
      listKeys: const ['info', 'list'],
      fetch: (page) async => pages[page],
      identity: (row) => '${row['type']}:${row['source']}:'
          '${row['global_collection_id'] ?? row['listid'] ?? row['id']}',
    );
  }
}

Map<String, dynamic> _playlist({
  required int id,
  required String name,
  int type = 0,
  bool isDef = false,
}) {
  return <String, dynamic>{
    'id': '$id',
    'listid': '$id',
    'global_collection_id': 'gid-$id',
    'name': name,
    'type': type,
    if (isDef) 'is_def': 2,
    'songcount': 10,
    'source': 'kugou',
  };
}

Map<String, dynamic> _pageResponse(List<Map<String, dynamic>> items, int total) {
  return <String, dynamic>{
    'status': 1,
    'data': <String, dynamic>{'info': items, 'total': total},
  };
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('跨多页拉全后所有自建歌单都进列表，不受第 1 页 50 条截断', () async {
    // 共 3 页 80 条原始数据：其中含「我喜欢」1 个、收藏歌单（type=1）若干，
    // 第 1 页之外有 50 个自建歌单——旧逻辑只能拿到第 1 页少量自建歌单。
    final p1 = <Map<String, dynamic>>[
      _playlist(id: 1, name: '我喜欢', isDef: true),
      for (var i = 2; i <= 28; i++) _playlist(id: i, name: '自建$i'),
      _playlist(id: 29, name: '收藏A', type: 1),
      _playlist(id: 30, name: '收藏B', type: 1),
    ];
    final p2 = <Map<String, dynamic>>[
      for (var i = 31; i <= 60; i++) _playlist(id: i, name: '自建$i'),
    ];
    final p3 = <Map<String, dynamic>>[
      for (var i = 61; i <= 78; i++) _playlist(id: i, name: '自建$i'),
      _playlist(id: 79, name: '专辑', type: 1),
      _playlist(id: 80, name: '系统推荐', type: 2),
    ];
    final api = _FakePlaylistApi(<int, Map<String, dynamic>>{
      1: _pageResponse(p1, 80),
      2: _pageResponse(p2, 80),
      3: _pageResponse(p3, 80),
    });

    final result = await loadUserPlaylistsSorted(api);
    // 弹窗每次打开必须绕过约 2 分钟服务端 apicache，保证新建歌单立即可见
    expect(api.noCacheCalls, <bool>[true]);
    expect(result, isNotNull);
    // 自建 2..28（27 个）+ 31..60（30 个）+ 61..78（18 个）共 75 个，
    // 全部保留且不含「我喜欢」和 type!=0 项。
    expect(result!.length, 75);
    final names = result.map((m) => m['name']).toSet();
    expect(names.contains('我喜欢'), isFalse);
    expect(names.contains('收藏A'), isFalse);
    expect(names.contains('自建77'), isTrue);
    expect(names.contains('自建78'), isTrue);
    // 写接口依赖的字段齐全
    expect(result.last['listid'], '78');
    expect(result.last['global_collection_id'], 'gid-78');
  });

  test('全量接口拉取失败返回 null（弹窗走失败分支而非空列表）', () async {
    final api = _FakePlaylistApi(<int, Map<String, dynamic>>{});
    expect(await loadUserPlaylistsSorted(api), isNull);
  });

  test('data 为直接 List 的响应结构同样解析', () async {
    final api = _FakePlaylistApi(<int, Map<String, dynamic>>{
      1: <String, dynamic>{
        'status': 1,
        'data': <Map<String, dynamic>>[_playlist(id: 9, name: '短列表')],
      },
    });
    final result = await loadUserPlaylistsSorted(api);
    expect(result, hasLength(1));
    expect(result!.single['name'], '短列表');
  });
}
