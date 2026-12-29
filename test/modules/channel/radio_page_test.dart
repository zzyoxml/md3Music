import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/channel/radio_page.dart';
import 'package:md3music/modules/channel/radio_station_player.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

class _FakeChannelAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final List<Map<String, dynamic>> fmSongsBodies = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    Object body = const <String, dynamic>{'status': 1, 'error_code': 0};
    switch (options.path) {
      case '/fm/class':
        body = {
          'status': 1,
          'error_code': 0,
          'data': {
            'class_list': [
              {
                'classid': '2',
                'classname': '风格',
                'sort_app': 6,
                'fmlist': [
                  {
                    'fmid': '675',
                    'fmname': '布鲁斯',
                    'parentId': '0',
                    'fmtype': 2,
                    'songlist': [
                    {'name': '周杰伦 - 免费教学录影带'},
                    ],
                  },
                  {
                    'fmid': '16',
                    'fmname': '民谣',
                    'parentId': '0',
                    'fmtype': 2,
                  },
                  {
                    'fmid': '1524',
                    'fmname': '经典布鲁斯',
                    'parentId': '675',
                    'fmtype': 2,
                  },
                  {
                    'fmid': '1522',
                    'fmname': '原声布鲁斯',
                    'parentId': '675',
                    'fmtype': 2,
                  },
                ],
              },
            ],
          },
        };
        break;
      case '/fm/recommend':
        body = {
          'status': 1,
          'error_code': 0,
          'data': [
            {
              'fmid': '3',
              'fmname': '中文DJ',
              'parentId': '0',
              'rcmdlist': [
                {'name': '王斩 - 压声你都压不稳'},
              ],
            },
          ],
        };
        break;
      case '/fm/songs':
        if (fmSongsBodies.isNotEmpty) body = fmSongsBodies.removeAt(0);
        break;
      case '/youth/channel/all':
        body = {
          'status': 1,
          'error_code': 0,
          'data': {
            'list': [
              {
                'global_collection_id': '9001',
                'name': '我的订阅频道',
                'channel_avatar': null,
              },
            ],
          },
        };
        break;
    }
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeRadioPlayer extends PlayerProvider {
  List<Song> queue = [];
  int index = -1;
  int nextCalls = 0;

  @override
  List<Song> get playlist => queue;

  @override
  int get currentIndex => index;

  @override
  Song? get currentSong => index >= 0 && index < queue.length ? queue[index] : null;

  void setCurrent(int value) {
    index = value;
    notifyListeners();
  }

  @override
  Future<void> appendPlaylist(List<Song> songs) async {
    queue = [...queue, ...songs];
    notifyListeners();
  }

  @override
  Future<void> next({bool autoPlay = true}) async {
    nextCalls++;
    if (index + 1 < queue.length) {
      index++;
      notifyListeners();
    }
  }
}

Song _song(String id) => Song(
      id: id,
      title: id,
      artist: '测试歌手',
      album: '测试专辑',
      duration: const Duration(minutes: 3),
      isOnline: true,
    );

Map<String, dynamic> _songsBody(String firstId, int nextOffset) {
  return {
    'status': 1,
    'error_code': 0,
    'data': [
      {
        'fmid': '675',
        'offset': nextOffset,
        'songs': [
          {
            'hash': firstId,
            'songname': '歌曲 $firstId',
            'singername': '测试歌手',
            'album_audio_id': firstId,
          },
        ],
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late KugouApiClient client;
  late ThemeProvider theme;
  late _FakeChannelAdapter adapter;
  late HttpClientAdapter previousAdapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    installFakeSecureStorage();
    client = KugouApiClient();
    previousAdapter = client.dio.httpClientAdapter;
    adapter = _FakeChannelAdapter();
    client.dio.httpClientAdapter = adapter;
    theme = ThemeProvider();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    kLiquidGlassEnabled.value = false;
    await client.setLoginCookies('token-test', 'user-test');
  });

  tearDown(() async {
    await client.clearCookies();
    theme.dispose();
    client.dio.httpClientAdapter = previousAdapter;
    uninstallFakeSecureStorage();
    kLiquidGlassEnabled.value = false;
  });

  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpChannelPage(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<GridColumnsProvider>(
            create: (_) => GridColumnsProvider(),
          ),
          ChangeNotifierProvider<ThemeProvider>.value(value: theme),
          ChangeNotifierProvider<DeviceProvider>(
            create: (_) => DeviceProvider(),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          home: const RadioPage(),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  test('电台分类解析保留父子关系、封面和 fmtype', () {
    final fmClass = KugouFmClass.fromJson({
      'classid': 2,
      'classname': '风格',
      'sort_app': 6,
      'fmlist': [
        {
          'fmid': 675,
          'fmname': '布鲁斯',
          'parentId': 0,
          'fmtype': 2,
          'imgurl': 'http://example.invalid/{size}/cover.jpg',
          'songlist': [
            {'name': '周杰伦 - 免费教学录影带'},
          ],
        },
        {'fmid': 1524, 'fmname': '经典布鲁斯', 'parentId': 675},
      ],
    });

    expect(fmClass.id, '2');
    expect(fmClass.name, '风格');
    expect(fmClass.sort, 6);
    expect(fmClass.roots.single.id, '675');
    expect(fmClass.roots.single.coverUrl, contains('/400/cover.jpg'));
    expect(fmClass.childrenOf('675').single.name, '经典布鲁斯');
  });

  testWidgets('推荐页切换到风格后可展开并收起子频道', (tester) async {
    await pumpChannelPage(tester);

    expect(find.text('推荐频道'), findsOneWidget);
    expect(find.text('中文DJ'), findsOneWidget);
    expect(find.text('王斩 - 压声你都压不稳'), findsNothing);

    await tester.tap(find.text('风格'));
    await pumpFrames(tester);

    expect(find.text('布鲁斯'), findsOneWidget);
    expect(find.text('民谣'), findsOneWidget);
    expect(find.text('经典布鲁斯'), findsNothing);

    await tester.tap(find.byTooltip('展开布鲁斯子分类'));
    await pumpFrames(tester);

    expect(find.text('经典布鲁斯'), findsOneWidget);
    expect(find.text('原声布鲁斯'), findsOneWidget);
    expect(find.byTooltip('收起布鲁斯子分类'), findsOneWidget);

    await tester.tap(find.byTooltip('收起布鲁斯子分类'));
    await pumpFrames(tester);
    expect(find.text('经典布鲁斯'), findsNothing);
  });

  test('电台批次使用响应 offset 作为下一批游标', () async {
    adapter.fmSongsBodies.add(_songsBody('song-1', 13));
    final first = await fetchRadioSongBatch(
      const KugouFmInfo(id: '675', name: '布鲁斯'),
    );
    expect(first, isNotNull);
    expect(first!.songs.single.hash, 'song-1');
    expect(first.nextOffset, 13);

    adapter.fmSongsBodies.add(_songsBody('song-2', 18));
    final second = await fetchRadioSongBatch(
      const KugouFmInfo(id: '675', name: '布鲁斯'),
      offset: first.nextOffset,
    );
    expect(second!.songs.single.hash, 'song-2');
    final request = adapter.requests.last;
    expect(request.queryParameters['offset'], 13);
    expect(second.nextOffset, 18);
  });

  test('队列到底自动追加下一批并切到新歌，切走后交还回调槽位', () async {
    final player = _FakeRadioPlayer();
    final initial = [_song('a'), _song('b')];
    player.queue = List.of(initial);
    player.index = 1;
    final refill = RadioRefill(
      station: const KugouFmInfo(id: '675', name: '布鲁斯'),
      player: player,
      songs: initial,
      nextOffset: 5,
    );
    player.onPlaylistEnd = refill.onQueueEnd;
    adapter.fmSongsBodies.add(_songsBody('c', 10));
    adapter.fmSongsBodies.add(_songsBody('d', 15));

    await refill.onQueueEnd();

    expect(player.queue.map((song) => song.id), ['a', 'b', 'c']);
    expect(player.index, 2);
    expect(player.nextCalls, 1);
    // next 到最后一首会触发下一批预取；等它收尾，避免测试结束后请求仍在途。
    await refill.append();

    player.queue = [_song('other')];
    player.index = 0;
    player.notifyListeners();
    expect(player.onPlaylistEnd, isNull);
  });

  test('电台歌曲请求使用 fmid/fmtype/offset/size 契约', () async {
    await client.getFmSongs('675', fmtype: 2, offset: 7, size: 30);

    final request = adapter.requests.singleWhere(
      (options) => options.path == '/fm/songs',
    );
    expect(request.queryParameters, containsPair('fmid', '675'));
    expect(request.queryParameters, containsPair('fmtype', 2));
    expect(request.queryParameters, containsPair('offset', 7));
    expect(request.queryParameters, containsPair('size', 30));
  });
}
