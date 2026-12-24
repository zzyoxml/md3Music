import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/listen_together/listen_together_page.dart';
import 'package:md3music/modules/listen_together/room_page.dart';
import 'package:md3music/modules/listen_together/widgets/guest_play_confirm_dialog.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/listen_together_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 统一假网络：所有请求回 200 + 空成功包，避免真网络。
class _FakeAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    // 广场页需要至少一条有效房间才走「列表 + 搜索框」分支，
    // 否则停在空态、测不到玻璃搜索胶囊。
    final op = options.queryParameters['operation'];
    final body = op == 'genting_square'
        ? '{"status":1,"data":{"list":[{"room_id":"123456","room_name":"测试房间","user_info":{"nick_name":"房主"}}]}}'
        : '{"status":1,"data":{}}';
    return ResponseBody.fromString(
      body,
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

void _installToastMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('PonnamKarthik/fluttertoast'),
    (MethodCall call) async => null,
  );
  addTearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('PonnamKarthik/fluttertoast'),
      null,
    );
  });
}

/// 与 app.dart 同构的玻璃宿主：MaterialApp.builder 上挂 GlassLayer，
/// 保证 prism 组件处于 LiquidGlassScope 内。
Widget _host({required Widget home}) {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<KugouProvider>(
        create: (_) => KugouProvider(registerDeviceOnStart: false),
      ),
      ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
      ChangeNotifierProvider<TabConfigProvider>(
        create: (_) => TabConfigProvider(),
      ),
      ChangeNotifierProvider<ListenTogetherProvider>(
        create: (_) => ListenTogetherProvider(),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: const [GlassUiLocalizations.delegate],
      builder: (context, child) => ListenableBuilder(
        listenable: Listenable.merge([kLiquidGlassEnabled, kGlassStyleOverrides]),
        builder: (context, _) => GlassLayer(
          enabled: kLiquidGlassEnabled.value,
          tier: GlassTier.standard,
          child: child!,
        ),
      ),
      home: home,
    ),
  );
}

/// 玻璃件含持续动画，pumpAndSettle 会超时；有界帧泵代替。
/// 网络请求经 KugouApiClient 拦截器时会挂 LocalServerLifecycle 等待定时器
/// （真事件循环），故交替推进两个时钟，避免 test 结束时残留 pending timer。
Future<void> _pump(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _installToastMock();
    KugouApiClient().dio.httpClientAdapter = _FakeAdapter();
    // 初始状态是 starting，拦截器会挂 8s 就绪等待定时器；测试中直接标记
    // 服务已就绪，避免残留 pending timer。
    KugouApiClient.markServerReady();
    // RoomPage 构造 PlayerProvider 会订阅网络状态，补齐 connectivity 通道替身，
    // 免得 MissingPluginException 打断断言（同 search_glass_test 的做法）。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(
        onListen: (_, events) => events.success(<String>['wifi']),
      ),
    );
  });
  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  group('广场页玻璃适配', () {
    testWidgets('玻璃关：无玻璃 Dock / 玻璃搜索胶囊', (tester) async {
      kLiquidGlassEnabled.value = false;
      await tester.pumpWidget(_host(home: const ListenTogetherPage()));
      await _pump(tester);

      expect(find.byType(GlassTabBar), findsNothing);
      expect(find.byType(prism.NavigationDock), findsNothing);
      expect(find.byType(prism.LiquidGlass), findsNothing);
      expect(find.text('广场'), findsWidgets);
      expect(find.text('我的房间'), findsWidgets);
    });

    testWidgets('玻璃开：玻璃页签 + 搜索胶囊 + 实心/描边玻璃按钮', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(_host(home: const ListenTogetherPage()));
      await _pump(tester);

      expect(find.byType(GlassTabBar), findsOneWidget);
      expect(find.byType(prism.NavigationDock), findsOneWidget);
      // 搜索框本身必须被玻璃胶囊包裹（不是只看页面上有任意玻璃件）
      expect(
        find.ancestor(
          of: find.byType(TextField),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );
      expect(find.text('广场'), findsWidgets);
      expect(find.text('我的房间'), findsWidgets);
    });

    testWidgets('运行时翻转开关：两态结构即时互换', (tester) async {
      kLiquidGlassEnabled.value = false;
      await tester.pumpWidget(_host(home: const ListenTogetherPage()));
      await _pump(tester);
      expect(find.byType(GlassTabBar), findsNothing);

      kLiquidGlassEnabled.value = true;
      await _pump(tester);
      expect(find.byType(GlassTabBar), findsOneWidget);

      kLiquidGlassEnabled.value = false;
      await _pump(tester);
      expect(find.byType(GlassTabBar), findsNothing);
    });

    testWidgets('搜索胶囊高度锁定（让位常量与它同源）', (tester) async {
      kLiquidGlassEnabled.value = true;
      await tester.pumpWidget(_host(home: const ListenTogetherPage()));
      await _pump(tester);

      // 搜索胶囊的真身：包住 TextField 的那个 LiquidGlass。
      final capsule = find.ancestor(
        of: find.byType(TextField),
        matching: find.byType(prism.LiquidGlass),
      );
      expect(capsule, findsOneWidget);

      // 胶囊实测高度 = 字段 48 + 胶囊内 4×2 = 56dp。
      //
      // 页面的列表顶部让位由 `_kGlassSearchRowHeight`（= 56 + 外层 6×2 = 68）
      // 推导，与这里同源。此断言钉住 56：一旦改动了字段高度或胶囊内边距，
      // 推导出的让位会跟着自动更新；但若有人把这个数改回写死值，就会失配。
      final double capsuleHeight = tester.getSize(capsule).height;
      expect(capsuleHeight, closeTo(56, 0.5),
          reason: '搜索胶囊实测高度应为 56dp（字段 48 + 胶囊内 4×2），'
              '实测 $capsuleHeight；改了内边距就要核对 _kGlassSearchRowHeight');
    });
  });

  group('房间页玻璃适配', () {
    /// 先通过公开 enter() 建一个会话（假网络下 joinRoom 返回空包也能成功）。
    /// enter() 经 KugouApiClient 拦截器走真事件循环，必须在 runAsync 里等它，
    /// 否则 fake-async 的 pump 永远等不到网络回包。
    Future<ListenTogetherProvider> enterRoom(WidgetTester tester) async {
      final provider = ListenTogetherProvider();
      await tester.runAsync(() => provider.enter(
            roomId: '123456',
            roomName: '测试房间',
            player: PlayerProvider(),
            account: KugouProvider(registerDeviceOnStart: false),
          ));
      addTearDown(provider.dispose);
      return provider;
    }

    Widget roomHost(ListenTogetherProvider lt) {
      return MultiProvider(
        providers: [
          ChangeNotifierProvider<KugouProvider>(
            create: (_) => KugouProvider(registerDeviceOnStart: false),
          ),
          ChangeNotifierProvider<PlayerProvider>(create: (_) => PlayerProvider()),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
          ChangeNotifierProvider<TabConfigProvider>(
            create: (_) => TabConfigProvider(),
          ),
          ChangeNotifierProvider<ListenTogetherProvider>.value(value: lt),
        ],
        child: MaterialApp(
          localizationsDelegates: const [GlassUiLocalizations.delegate],
          builder: (context, child) => ListenableBuilder(
            listenable: kLiquidGlassEnabled,
            builder: (context, _) => GlassLayer(
              enabled: kLiquidGlassEnabled.value,
              tier: GlassTier.standard,
              child: child!,
            ),
          ),
          home: const RoomPage(roomId: '123456'),
        ),
      );
    }

    testWidgets('玻璃开：玻璃播放键 + 顶部遮罩；玻璃关：原 IconButton', (tester) async {
      kLiquidGlassEnabled.value = true;
      final lt = await enterRoom(tester);
      await tester.pumpWidget(roomHost(lt));
      await _pump(tester, frames: 40);

      expect(find.byType(GlassCircleButton), findsOneWidget);
      expect(find.byType(GlassTopMask), findsOneWidget);

      kLiquidGlassEnabled.value = false;
      await _pump(tester, frames: 10);
      expect(find.byType(GlassCircleButton), findsNothing);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });

  group('听众点播三选一确认窗', () {
    const song = Song(
      id: 'HASH1',
      title: '测试歌曲',
      artist: '歌手',
      album: '',
      duration: Duration(seconds: 60),
      isOnline: true,
    );

    Widget dialogHost({required bool glass, required ValueChanged<GuestPlayChoice?> onResult}) {
      return _host(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () async {
                  onResult(await showGuestPlayConfirmDialog(
                    context: context,
                    song: song,
                    roomName: '测试房间',
                    alreadyDetached: false,
                  ));
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('玻璃关：Material AlertDialog，三动作可点并返回', (tester) async {
      kLiquidGlassEnabled.value = false;
      GuestPlayChoice? result;
      await tester.pumpWidget(dialogHost(
        glass: false,
        onResult: (v) => result = v,
      ));
      await _pump(tester);

      await tester.tap(find.text('打开'));
      await _pump(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.byType(prism.AlertDialog), findsNothing);

      await tester.tap(find.text('申请点歌'));
      await _pump(tester);
      expect(result, GuestPlayChoice.orderSong);
    });

    testWidgets('玻璃开：prism 玻璃对话框，末位动作可点', (tester) async {
      kLiquidGlassEnabled.value = true;
      GuestPlayChoice? result;
      await tester.pumpWidget(dialogHost(
        glass: true,
        onResult: (v) => result = v,
      ));
      await _pump(tester);

      await tester.tap(find.text('打开'));
      await _pump(tester);
      expect(find.byType(prism.AlertDialog), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);

      await tester.tap(find.text('脱离房间播放'));
      await _pump(tester);
      expect(result, GuestPlayChoice.detachAndPlay);
    });
  });
}
