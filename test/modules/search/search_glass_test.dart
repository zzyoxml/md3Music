import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/modules/search/search_page.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/providers/car_mode_provider.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
// 同上：material_ui 自家的 MaterialLocalizations 与 flutter/material 同名不同型，
// 测试容器与真实 app 同款（见 explore_sections_cover_hero_test 顶部说明）。
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

/// 记录替身：请求 URL 记入 [urls]，统一回 502 让搜索失败（页面仍能到结果态：
/// 空态派生只看输入框文本，不依赖网络返回）。
class _RecordingAdapter implements HttpClientAdapter {
  final List<String> urls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    urls.add('${options.method} ${options.path}');
    return ResponseBody.fromString(
      '{"status":0}',
      502,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

/// fluttertoast 通道替身（搜索失败路径会弹 toast，不 mock 会报 pending timer）。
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

/// SecondaryMiniPlayerHost / 音乐探索区 / PinchableGridView 所需的最小 Provider 集。
Widget _host() {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<KugouProvider>.value(
        value: KugouProvider(registerDeviceOnStart: false),
      ),
      ChangeNotifierProvider<PlayerProvider>.value(value: PlayerProvider()),
      ChangeNotifierProvider<CarModeProvider>.value(value: CarModeProvider()),
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => DeviceProvider(),
      ),
      ChangeNotifierProvider<GridColumnsProvider>(
        create: (_) => GridColumnsProvider(),
      ),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
    ],
    child: const MaterialApp(home: SearchPage(initialQuery: '周杰伦')),
  );
}

/// 与 [_host] 同 Provider 集，但**不预置查询**：停在空态（历史 + 热搜），
/// 供「清空搜索历史」入口用例使用。玻璃宿主层按 app.dart 同构接上，
/// 弹窗落在根导航器上即处于玻璃作用域内。
Widget _host2() {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<KugouProvider>.value(
        value: KugouProvider(registerDeviceOnStart: false),
      ),
      ChangeNotifierProvider<PlayerProvider>.value(value: PlayerProvider()),
      ChangeNotifierProvider<CarModeProvider>.value(value: CarModeProvider()),
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => DeviceProvider(),
      ),
      ChangeNotifierProvider<GridColumnsProvider>(
        create: (_) => GridColumnsProvider(),
      ),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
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
      home: const SearchPage(),
    ),
  );
}

/// 交替推进两个时钟：dio 的即时 Timer 归 FakeAsync（pump 才走），
/// MethodChannel 与响应回包归真实事件循环（runAsync 才走）——见同目录
/// hot_search_board_card_test 的 _settleRequest 口径。
Future<void> _advance(WidgetTester tester, {int rounds = 25}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 与 [_host] 同 Provider 集，但走命名路由：首页按钮 push 到 /search。
/// 真实场景里本页是被 push 的二级路由（canPop 为真），返回键才会出现；
/// 首页直挂时无可退，返回键按设计不渲染。
Widget _hostRoute() {
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<KugouProvider>.value(
        value: KugouProvider(registerDeviceOnStart: false),
      ),
      ChangeNotifierProvider<PlayerProvider>.value(value: PlayerProvider()),
      ChangeNotifierProvider<CarModeProvider>.value(value: CarModeProvider()),
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => DeviceProvider(),
      ),
      ChangeNotifierProvider<GridColumnsProvider>(
        create: (_) => GridColumnsProvider(),
      ),
      ChangeNotifierProvider<ThemeProvider>(create: (_) => ThemeProvider()),
    ],
    child: MaterialApp(
      initialRoute: '/',
      routes: {
        '/': (_) => Builder(
              builder: (c) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(c).pushNamed('/search'),
                    child: const Text('进入搜索'),
                  ),
                ),
              ),
            ),
        '/search': (_) =>
            const SearchPage(initialQuery: '周杰伦'),
      },
    ),
  );
}

void main() {
  late HttpClientAdapter previous;
  late _RecordingAdapter adapter;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    kLiquidGlassEnabled.value = false;
    installFakeSecureStorage();
    previous = KugouApiClient().dio.httpClientAdapter;
    adapter = _RecordingAdapter();
    KugouApiClient().dio.httpClientAdapter = adapter;
    // 就绪等待置位：构造期设备注册请求与页内请求都不再挂起 8s 未决 Timer。
    KugouApiClient.markServerReady(KugouApiClient.markServerStarting());
    _installToastMock();
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = previous;
    uninstallFakeSecureStorage();
    kLiquidGlassEnabled.value = false;
  });

  /// 空态用例会真实构造 Provider 树并触发网络探测，补齐设备侧通道替身，
  /// 免得 MissingPluginException / 未决 timer 干扰断言。
  void mockDeviceChannels() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(
        onListen: (_, events) => events.success(<String>['wifi']),
      ),
    );
  }

  testWidgets('玻璃关：M3 SearchBar + TabBar 真身，无玻璃件', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle(const Duration(seconds: 5));

    // 结果态（initialQuery 预置）顶栏搜索框与切换行都在，且全为原 Material 件。
    expect(find.byType(SearchBar), findsOneWidget);
    expect(find.byType(TabBar), findsWidgets);
    expect(find.byType(prism.LiquidGlass), findsNothing);
  });

  testWidgets('玻璃开：按住拖动胶囊跟手滑动，松手吸附目标页签类型',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host());
    await _advance(tester, rounds: 40);
    while (!find.byType(prism.LiquidGlass).evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 「歌曲」中心 x≈97，拖到「歌单」中心约 +450（3 个页签间距）后松手。
    // 拖动期间胶囊跟手；松手吸附最近页签，类型切换请求随之发出。
    await tester.drag(find.text('歌曲').first, const Offset(450, 0));
    var waited = 0;
    while (!adapter.urls.any((u) => u.contains('special')) && waited < 80) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
      waited++;
    }
    expect(
      adapter.urls.any((u) => u.contains('special')),
      isTrue,
      reason: '从「歌曲」拖到「歌单」松手后应发出歌单类型搜索，实际请求：${adapter.urls}',
    );
  });

  testWidgets('玻璃开：路由形态下返回键走正圆玻璃、切换行换真 Dock，点击触发类型切换',
      (tester) async {
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_hostRoute());
    // 以真实二级路由形态进入（可退 → 返回键渲染）。
    await tester.tap(find.text('进入搜索'));
    await tester.pump();
    // 等外壳与滑动胶囊都挂载完成；
    // 玻璃件含持续动效，pumpAndSettle 会超时提前返回，用有界帧泵等待。
    await _advance(tester, rounds: 40);
    while (!find.byType(prism.LiquidGlass).evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 搜索框真身仍在（外壳内），且切换行换成了 prism NavigationDock 本体
    // （与底部导航完全同款实现，含按压缩镜 / 拖动跟手 / 松手吸附交互）。
    expect(find.byType(SearchBar), findsOneWidget);
    expect(find.byType(prism.NavigationDock), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsWidgets);
    // 原 TabBar 让位给 Dock。
    expect(find.byType(TabBar), findsNothing);

    // 顶栏返回键同样走正圆玻璃（报障「只有一瞬间有、之后只剩箭头」即此遗漏）。
    expect(find.byType(AppBackButton), findsOneWidget);

    // 清除键不得是玻璃按钮：它在玻璃输入胶囊内部，二次折射会抢视觉。
    expect(find.byIcon(Icons.clear), findsOneWidget);
    expect(
      find
          .ancestor(
            of: find.byIcon(Icons.clear),
            matching: find.byType(AppIconButton),
          )
          .evaluate()
          .isEmpty,
      isTrue,
      reason: '搜索框内清除键不应再走 AppIconButton 玻璃分支',
    );

    // 点「专辑」标签：交棒到该类型，带 type=album 的搜索请求真实发出。
    await tester.tap(find.text('专辑'));
    var waited = 0;
    while (!adapter.urls.any((u) => u.contains('album')) && waited < 60) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
      waited++;
    }
    expect(
      adapter.urls.any((u) => u.contains('album')),
      isTrue,
      reason: '点击切换行标签后应发出专辑类型的搜索，实际请求：${adapter.urls}',
    );
  });

  testWidgets('玻璃开：清空搜索历史的确认弹窗走 prism 玻璃对话框，确认后历史被清空',
      (tester) async {
    // 预置两条历史：不预置时「搜索历史」段与「清空」入口都不渲染。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'search_history': <String>['周杰伦', '林俊杰'],
    });
    mockDeviceChannels();
    kLiquidGlassEnabled.value = true;
    await tester.pumpWidget(_host2());
    await _advance(tester, rounds: 40);

    // 等空态（历史段）挂载出来。
    var waited = 0;
    while (find.text('清空').evaluate().isEmpty && waited < 80) {
      await tester.pump(const Duration(milliseconds: 20));
      waited++;
    }
    expect(find.text('清空'), findsWidgets, reason: '有历史时应渲染「清空」入口');

    await tester.tap(find.text('清空').first);
    // 玻璃弹窗入场动效约 404ms，给足帧数。
    for (var i = 0; i < 60 && find.byType(prism.AlertDialog).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(
      find.byType(prism.AlertDialog),
      findsOneWidget,
      reason: '玻璃开启时清空确认弹窗应换成 prism 液态玻璃对话框',
    );
    expect(find.byType(AlertDialog), findsNothing);

    // 弹窗内的「清空」是确认键（与入口同名，取弹窗作用域内的最后一个）。
    await tester.tap(find.text('清空').last);
    await _advance(tester, rounds: 30);

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getStringList('search_history'),
      isNull,
      reason: '确认后应移除 search_history 持久化键',
    );

    // 清空成功会弹 toast（fluttertoast 内部挂 1s 定时器）：推进掉，
    // 否则测试结束时报「A Timer is still pending」。
    await tester.pump(const Duration(seconds: 2));
  });
}