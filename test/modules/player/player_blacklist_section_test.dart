import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/player_blacklist_section.dart';
import 'package:md3music/providers/blacklist_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';

import '../../test_helpers/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late _BlacklistApiAdapter adapter;
  late _FakeKugouProvider kugou;
  late BlacklistProvider blacklist;
  late List<String> toasts;
  late int closeCalls;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    client = KugouApiClient();
    adapter = _BlacklistApiAdapter();
    client.dio.httpClientAdapter = adapter;
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    await client.clearCookies();
    toasts = _installToastMock();
    kugou = _FakeKugouProvider(loggedIn: true);
    blacklist = BlacklistProvider();
    closeCalls = 0;
  });

  tearDown(() {
    kugou.dispose();
    blacklist.dispose();
    uninstallFakeSecureStorage();
  });

  Future<void> pumpSection(
    WidgetTester tester,
    Song song, {
    bool loggedIn = true,
  }) async {
    kugou.loggedIn = loggedIn;
    await tester.pumpWidget(
      ChangeNotifierProvider<KugouProvider>.value(
        value: kugou,
        child: ChangeNotifierProvider<BlacklistProvider>.value(
          value: blacklist,
          child: MaterialApp(
            home: Builder(
              builder: (hostContext) => Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 360,
                    child: Row(
                      children: [
                        PlayerBlacklistSection(
                          song: song,
                          hostContext: hostContext,
                          onCloseMenu: () => closeCalls++,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('在线歌曲只显示一个拉黑入口，本地和云盘歌曲隐藏', (tester) async {
    await pumpSection(tester, _onlineSong());
    expect(find.text('拉黑'), findsOneWidget);
    expect(find.text('拉黑歌曲'), findsNothing);
    expect(find.text('拉黑歌手'), findsNothing);

    await pumpSection(
      tester,
      _onlineSong(id: 'local-1', isOnline: false, title: '本地歌曲'),
    );
    expect(find.text('拉黑'), findsNothing);
    expect(find.text('拉黑歌曲'), findsNothing);

    await pumpSection(
      tester,
      _onlineSong(id: 'cloud-1', isCloud: true, title: '云盘歌曲'),
    );
    expect(find.text('拉黑'), findsNothing);
    expect(find.text('拉黑歌曲'), findsNothing);
  });

  testWidgets('拉黑歌曲：合并入口先展示选择，确认后按小写 hash 写入', (tester) async {
    await pumpSection(tester, _onlineSong(id: 'ABCDEF0123'));

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    expect(closeCalls, 1);
    expect(find.text('选择操作'), findsOneWidget);
    expect(find.text('拉黑歌曲'), findsOneWidget);
    expect(find.text('拉黑歌手'), findsOneWidget);

    await tester.tap(find.text('拉黑歌曲'));
    await tester.pumpAndSettle();
    expect(find.textContaining('黑名单管理中恢复'), findsOneWidget);

    await tester.tap(find.text('确认拉黑'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, hasLength(1));
    expect(adapter.editQueries.single['label'], 'song');
    expect(adapter.editQueries.single['hash'], 'abcdef0123');
    expect(adapter.editQueries.single['name'], '周杰伦 - 晴天');
    expect(adapter.editQueries.single['mixsongid'], '321');
    expect(toasts, contains('已拉黑歌曲'));
    expect(find.text('管理拉黑'), findsOneWidget);

    await tester.tap(find.text('管理拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('取消拉黑歌曲'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('拉黑歌曲二次确认取消时不发写请求', (tester) async {
    await pumpSection(tester, _onlineSong());

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉黑歌曲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, isEmpty);
    expect(toasts, isEmpty);
    expect(find.text('拉黑'), findsOneWidget);
    expect(find.text('管理拉黑'), findsNothing);
  });

  testWidgets('已拉黑歌曲：从合并入口选择取消拉黑，带 isDelete 移除并恢复文案', (
    tester,
  ) async {
    adapter.songKeys.add('hash-1');
    await pumpSection(tester, _onlineSong());
    expect(find.text('管理拉黑'), findsOneWidget);

    await tester.tap(find.text('管理拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('取消拉黑歌曲'), findsOneWidget);
    await tester.tap(find.text('取消拉黑歌曲'));
    await tester.pumpAndSettle();
    expect(find.textContaining('确定取消拉黑「晴天」'), findsOneWidget);

    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, hasLength(1));
    expect(adapter.editQueries.single['label'], 'song');
    expect(adapter.editQueries.single['hash'], 'hash-1');
    expect(adapter.editQueries.single['isDelete'], '1');
    expect(toasts, contains('已取消拉黑歌曲'));
    expect(find.text('拉黑'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('未登录点击：关闭菜单并提示，不弹出选择或黑名单请求', (tester) async {
    await pumpSection(tester, _onlineSong(), loggedIn: false);

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();

    expect(closeCalls, 1);
    expect(toasts, contains('请先登录后再拉黑'));
    expect(adapter.editQueries, isEmpty);
    expect(find.text('选择操作'), findsNothing);
    expect(find.text('确认拉黑'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('黑名单状态加载失败：选择歌曲后不弹确认、不写入', (tester) async {
    adapter.failList = true;
    await pumpSection(tester, _onlineSong());

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('选择操作'), findsOneWidget);
    await tester.tap(find.text('拉黑歌曲'));
    await tester.pumpAndSettle();

    expect(toasts, contains('获取黑名单状态失败，请稍后重试'));
    expect(adapter.editQueries, isEmpty);
    expect(find.text('确认拉黑'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('单歌手：选择歌手后直接用已署名 id 拉黑，入口转为管理拉黑', (tester) async {
    await pumpSection(tester, _onlineSong());

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉黑歌手'));
    await tester.pumpAndSettle();
    expect(find.textContaining('拉黑歌手「周杰伦」'), findsOneWidget);

    await tester.tap(find.text('确认拉黑'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, hasLength(1));
    expect(adapter.editQueries.single['label'], 'singer');
    expect(adapter.editQueries.single['singerid'], '3520');
    expect(adapter.editQueries.single['name'], '周杰伦');
    expect(adapter.otherPaths, isEmpty);
    expect(toasts, contains('已拉黑歌手「周杰伦」'));
    expect(find.text('管理拉黑'), findsOneWidget);

    await tester.tap(find.text('管理拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('取消拉黑歌手'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('已拉黑单歌手：从合并入口选择取消拉黑，移除后恢复文案', (tester) async {
    adapter.singerKeys.add('3520');
    await pumpSection(tester, _onlineSong());
    expect(find.text('管理拉黑'), findsOneWidget);

    await tester.tap(find.text('管理拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('取消拉黑歌手'), findsOneWidget);
    await tester.tap(find.text('取消拉黑歌手'));
    await tester.pumpAndSettle();
    expect(find.textContaining('确定取消拉黑歌手「周杰伦」'), findsOneWidget);

    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, hasLength(1));
    expect(adapter.editQueries.single['label'], 'singer');
    expect(adapter.editQueries.single['singerid'], '3520');
    expect(adapter.editQueries.single['isDelete'], '1');
    expect(toasts, contains('已取消拉黑歌手「周杰伦」'));
    expect(find.text('拉黑'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('多歌手：合并入口选择歌手后再逐人选择，只拉黑第二位', (tester) async {
    final song = _onlineSong(
      artist: '周杰伦、费玉清',
      artistCredits: const [
        SongArtistCredit(id: '3520', name: '周杰伦'),
        SongArtistCredit(id: '554', name: '费玉清'),
      ],
    );
    await pumpSection(tester, song);

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拉黑歌手'));
    await tester.pumpAndSettle();
    expect(find.text('选择歌手'), findsOneWidget);
    expect(find.text('周杰伦'), findsOneWidget);
    expect(find.text('费玉清'), findsOneWidget);

    await tester.tap(find.text('费玉清'));
    await tester.pumpAndSettle();
    expect(find.textContaining('拉黑歌手「费玉清」'), findsOneWidget);

    await tester.tap(find.text('确认拉黑'));
    await tester.pumpAndSettle();

    expect(adapter.editQueries, hasLength(1));
    expect(adapter.editQueries.single['label'], 'singer');
    expect(adapter.editQueries.single['singerid'], '554');
    expect(adapter.editQueries.single['name'], '费玉清');
    expect(toasts, contains('已拉黑歌手「费玉清」'));
    expect(find.text('管理拉黑'), findsOneWidget);

    await tester.tap(find.text('管理拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('管理拉黑歌手'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('无可用歌手名时选择层只保留拉黑歌曲', (tester) async {
    final song = _onlineSong(artist: '未知歌手');
    await pumpSection(tester, song);
    expect(find.text('拉黑'), findsOneWidget);

    await tester.tap(find.text('拉黑'));
    await tester.pumpAndSettle();
    expect(find.text('选择操作'), findsOneWidget);
    expect(find.text('拉黑歌曲'), findsOneWidget);
    expect(find.text('拉黑歌手'), findsNothing);
  });

  testWidgets('读屏语义包含合并入口与选择层状态文案', (tester) async {
    final semantics = tester.ensureSemantics();
    adapter.songKeys.add('hash-1');
    try {
      await pumpSection(tester, _onlineSong());
      expect(find.bySemanticsLabel(RegExp('管理拉黑')), findsOneWidget);

      await tester.tap(find.text('管理拉黑'));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('取消拉黑歌曲')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('拉黑歌手')), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });
}

Song _onlineSong({
  String id = 'hash-1',
  String title = '晴天.mp3',
  String artist = '周杰伦',
  bool isOnline = true,
  bool isCloud = false,
  List<SongArtistCredit> artistCredits = const [
    SongArtistCredit(id: '3520', name: '周杰伦'),
  ],
}) {
  return Song(
    id: id,
    title: title,
    artist: artist,
    album: '叶惠美',
    duration: const Duration(minutes: 4),
    isOnline: isOnline,
    isCloud: isCloud,
    albumAudioId: '321',
    artistId: '3520',
    artistCredits: artistCredits,
  );
}

class _FakeKugouProvider extends KugouProvider {
  _FakeKugouProvider({required this.loggedIn})
    : super(registerDeviceOnStart: false);

  bool loggedIn;

  @override
  bool get isLoggedIn => loggedIn;
}

List<String> _installToastMock() {
  final toasts = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('PonnamKarthik/fluttertoast'),
        (MethodCall call) async {
          if (call.method == 'showToast') {
            toasts.add(
              (call.arguments as Map<Object?, Object?>?)?['msg'] as String? ??
                  '',
            );
          }
          return null;
        },
      );
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('PonnamKarthik/fluttertoast'),
          null,
        );
  });
  return toasts;
}

class _BlacklistApiAdapter implements HttpClientAdapter {
  final Set<String> songKeys = <String>{};
  final Set<String> singerKeys = <String>{};
  bool failList = false;
  Map<String, dynamic>? editResponse;

  final List<Map<String, String>> editQueries = [];
  final List<String> otherPaths = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    if (path == '/blacklist/list') {
      final query = options.uri.queryParameters;
      if (failList) {
        return _json(const {
          'status': 0,
          'error_code': 20010,
          'msg': '请先登录',
        });
      }
      final label = query['label'] ?? 'song';
      final page = int.tryParse(query['page'] ?? '1') ?? 1;
      final pagesize = int.tryParse(query['pagesize'] ?? '30') ?? 30;
      final source = label == 'singer' ? singerKeys : songKeys;
      final all = source.toList();
      final start = (page - 1) * pagesize;
      final end = start + pagesize < all.length
          ? start + pagesize
          : all.length;
      final slice = start >= all.length ? const <String>[] : all.sublist(start, end);
      return _json({
        'status': 1,
        'error_code': 0,
        'data': {
          'label': label,
          'page': page,
          'pagesize': pagesize,
          'total': all.length,
          'items': [
            for (final key in slice)
              if (label == 'singer')
                {
                  'singer_k': key,
                  'singer_v': jsonEncode({
                    'n': '歌手-$key',
                    't': '1700000000',
                  }),
                  't': 1700000000,
                }
              else
                {
                  'song_k': key,
                  'song_v': jsonEncode({
                    'n': 'N - $key',
                    'm': 'mix-$key',
                    't': '1700000000',
                  }),
                  't': 1700000000,
                },
          ],
        },
      });
    }
    if (path == '/blacklist') {
      final query = options.uri.queryParameters;
      editQueries.add(Map<String, String>.from(query));
      final override = editResponse;
      if (override != null) return _json(override);
      final label = query['label'] ?? 'song';
      final isDelete = query['isDelete'] == '1';
      final target = label == 'singer' ? singerKeys : songKeys;
      final key = label == 'singer'
          ? (query['singerid'] ?? '')
          : (query['hash'] ?? '');
      if (isDelete) {
        target.remove(key);
      } else if (key.isNotEmpty) {
        target.add(key);
      }
      return _json(const {
        'status': 1,
        'error_code': 0,
        'data': '操作成功',
      });
    }
    otherPaths.add(path);
    return _json(const {});
  }

  ResponseBody _json(Map<String, dynamic> obj) => ResponseBody.fromString(
    jsonEncode(obj),
    200,
    headers: const {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );

  @override
  void close({bool force = false}) {}
}