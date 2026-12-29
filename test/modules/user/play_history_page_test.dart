import 'dart:convert';

// 页面用 material_ui 的 Scaffold/AppBar（其本地化检查认自家类型），测试宿主
// 必须同样用 material_ui 的 MaterialApp（不 import flutter/material）。
import 'package:material_ui/material_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/layout/responsive_layout.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/data/repositories/history_repository.dart';
import 'package:md3music/modules/user/play_history_page.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/listen_stats_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/favorites_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/widgets/m3e_floating_toolbar.dart';

import '../../test_helpers/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late _HistoryApiAdapter adapter;
  late KugouProvider kugou;
  late ListenStatsProvider stats;
  late PlayerProvider player;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'settings_play_history_read_source': 'standard',
    });
    installFakeSecureStorage();
    client = KugouApiClient();
    adapter = _HistoryApiAdapter();
    client.dio.httpClientAdapter = adapter;
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    await client.clearCookies();
    kugou = KugouProvider(registerDeviceOnStart: false);
    stats = ListenStatsProvider();
    player = PlayerProvider();
  });

  tearDown(() {
    kugou.dispose();
    stats.dispose();
    player.dispose();
    uninstallFakeSecureStorage();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<ListenStatsProvider>.value(value: stats),
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          // SongListItem.build 硬 select 收藏集合，harness 必须提供；
          // syncOnStart=false 防止构造期自动同步云收藏（FakeAsync 下 Dio Timer 挂起）
          ChangeNotifierProvider<FavoritesProvider>(
            create: (_) => FavoritesProvider(syncOnStart: false),
          ),
          ChangeNotifierProvider<LocalFavoritesProvider>(
            create: (_) => LocalFavoritesProvider(),
          ),
        ],
        child: const MaterialApp(home: PlayHistoryPage()),
      ),
    );
    // initState 拉本地历史 + 云端首页；M3ELoadingIndicator 是常驻动画，
    // 不能 pumpAndSettle，用固定拍数推进到数据态
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

    testWidgets('未登录：云端 Tab 显示登录提示', (tester) async {
      await pumpPage(tester);

      expect(find.text('登录后可查看云端听歌历史'), findsOneWidget);
      // Tab 标签（M3EToggleButtonGroup 会重复渲染 label，按 ≥1 断言）
      expect(find.text('云端历史'), findsWidgets);
      expect(find.text('本地歌曲'), findsWidgets);
    });

  group('已登录', () {
    setUp(() async {
      await client.setLoginCookies('token-abc', '10086');
      await kugou.refreshUserInfo();
    });

    testWidgets('云端 Tab（默认）：渲染云端条目与相对时间', (tester) async {
      await pumpPage(tester);

      expect(find.text('云歌一'), findsOneWidget);
      expect(find.text('云歌二'), findsOneWidget);
      expect(find.text('共 2 条'), findsOneWidget);
      expect(find.text('播放记录已云端同步'), findsOneWidget);
      // 无游标 → 不出现加载更多指示
      expect(find.byKey(const ValueKey('history-load-more')), findsNothing);
    });

    testWidgets('有游标时显示已加载数与加载指示', (tester) async {
      adapter.historyResponses = [
        {
          'status': 1,
          'data': {
            'list': [
              {'hash': 'h1', 'filename': '云歌一', 'timestamp': 1700000000},
            ],
            'bp': 'cursor-1',
          },
        },
      ];
      await pumpPage(tester);

      expect(find.text('已加载 1 条'), findsOneWidget);
      // 列表尾部有加载更多指示（未再滚动则保持 pending 展示）
      expect(find.byKey(const ValueKey('history-load-more')), findsOneWidget);
    });

    testWidgets('切本地 Tab：显示本地空态（在线记录不进本地页）', (tester) async {
      await pumpPage(tester);

      await tester.tap(find.text('本地歌曲').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('暂无本地歌曲播放记录'), findsOneWidget);
      expect(find.text('在线歌曲的播放记录请查看「云端历史」'), findsOneWidget);
    });

    testWidgets('本地 Tab：播放全部只出现在顶栏，行内不再重复一颗', (tester) async {
      await pumpPage(tester);

      await tester.tap(find.text('本地歌曲').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 回归：顶栏 [SplitPlayAllEntry] 已提供播放入口，行内「共 N 首」那行
      // 的旧 `TextButton.icon('播放全部')` 曾在非玻璃态同时渲染，同一页出现
      // 两个播放入口。非 TV 构建下必须只有一个。
      //
      // 顶栏那颗是纯图标分体钮（无文字），行内那颗带「播放全部」文字，
      // 所以按文字断言即可区分：有文字 = 旧的重复按钮又回来了。
      expect(find.text('播放全部'), findsNothing);
    });

    testWidgets('右上角数据源按钮：从酷狗音乐切到概念版并重新拉取', (tester) async {
      await pumpPage(tester);

      expect(find.text('酷狗音乐'), findsOneWidget);
      expect(adapter.historyQueries, hasLength(1));

      await tester.tap(find.text('酷狗音乐'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('settings_play_history_read_source'),
        'concept',
      );
      expect(adapter.youthHistoryQueries, hasLength(1));
      expect(find.text('概念版'), findsOneWidget);
      expect(find.text('概念新歌'), findsOneWidget);
    });

    testWidgets('本地 Tab 编辑态：底部 Vibrant 悬浮工具栏 + chrome 让位', (tester) async {
      final repo = HistoryRepository();
      await repo.addHistory(
        const Song(id: 'local-1', title: '本地一', artist: '甲', album: '', duration: Duration(seconds: 100)),
      );
      await repo.addHistory(
        const Song(id: 'local-2', title: '本地二', artist: '乙', album: '', duration: Duration(seconds: 100)),
      );
      await repo.flush();
      addTearDown(() => kPrimaryChromeSuppressed.value = false);

      await pumpPage(tester);
      await tester.tap(find.text('本地歌曲').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('本地一'), findsOneWidget);

      await tester.longPress(find.text('本地一'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(kPrimaryChromeSuppressed.value, isTrue);
      expect(find.byType(M3EFloatingToolbar), findsOneWidget);
      expect(find.text('已选 1 首'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('history-edit-select-all')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('history-edit-delete')), findsOneWidget);
      expect(find.byKey(const ValueKey('history-edit-exit')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('history-edit-select-all')));
      await tester.pump();
      expect(find.text('已选 2 首'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('history-edit-exit')));
      await tester.pump();
      expect(find.byType(M3EFloatingToolbar), findsNothing);
      expect(kPrimaryChromeSuppressed.value, isFalse);
      expect(tester.takeException(), isNull);
      // 长按进入编辑态会触发手势类震动反馈，冲掉其 300ms 收尾计时器。
      await tester.pump(const Duration(milliseconds: 400));
    });
  });
}

class _HistoryApiAdapter implements HttpClientAdapter {
  /// /user/history 按调用次序弹出的响应队列
  List<Map<String, dynamic>> historyResponses = [
    {
      'status': 1,
      'data': {
        'list': [
          {'hash': 'h1', 'filename': '云歌一', 'timestamp': 1700000000},
          {'hash': 'h2', 'filename': '云歌二', 'timestamp': 1700086400},
        ],
      },
    },
  ];

  /// 概念版 `/youth/playhistory/get` 响应（默认一条，供切换源用例断言）
  List<Map<String, dynamic>> youthResponses = [
    {
      'status': 1,
      'data': {
        'songs': [
          {
            'mxid': 1001,
            'ot': 1800000000,
            'pc': 1,
            'info': {'hash': 'ch1', 'filename': '概念新歌'},
          },
        ],
        'has_more': 0,
      },
    },
  ];
  final List<Map<String, String>> historyQueries = [];
  final List<Map<String, String>> youthHistoryQueries = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    if (path == '/user/history') {
      historyQueries.add(options.uri.queryParameters);
      if (historyResponses.isNotEmpty) {
        return _json(historyResponses.removeAt(0));
      }
      return _json(
        const {
          'status': 1,
          'data': {'list': []},
        },
      );
    }
    if (path == '/youth/playhistory/get') {
      youthHistoryQueries.add(options.uri.queryParameters);
      if (youthResponses.isNotEmpty) {
        return _json(youthResponses.removeAt(0));
      }
      return _json(const {
        'status': 1,
        'data': {'songs': [], 'has_more': 0},
      });
    }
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
