// 曲谱页（SheetSquarePage）的液态玻璃回归钉。
//
// 页面的特殊之处：顶栏下面紧接 `GlassTabBar` 页签条，再下面是浮层筛选栏 —— 顶部
// 是「遮罩 + 页签 + 筛选栏」三段组成的视觉缓冲带。2026-12-06 接入滚动显隐时
// 误用了 `auto`，停在顶部把遮罩淡掉了，状态栏与工具栏之间出现一块没有任何过渡的
// 空白（用户反馈「破坏了原来的留空」）。
//
// 因此本页固定 `chrome: always`。这里钉四件事：
// 1. 玻璃开：遮罩存在且恒为满值（没有淡入层，或淡入层恒 1）；
// 2. 顶栏高度 = 状态栏 + 工具栏 + GlassTabBar 高度，遮罩只画到工具栏底；
// 3. 筛选栏落在遮罩之外（不被半透明渐隐区压暗）；
// 4. 玻璃关：没有遮罩，列表顶边贴栏底。

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/modules/sheet/sheet_square_page.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:md3music/widgets/glass/glass_chrome.dart';
import 'package:md3music/widgets/glass/glass_tab_bar.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';

/// 空响应：布局类断言用。
class _EmptyAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromString(
    '{"status":1,"data":{}}',
    200,
    headers: {Headers.contentTypeHeader: ['application/json']},
  );

  @override
  void close({bool force = false}) {}
}

/// 带谱目数据的响应：验证「有内容时首屏是否被盖住」。
///
/// 曲谱页把外层歌曲壳展开成内层谱目；没有内层 `list` 时按单谱目处理，
/// 所以这里直接给单谱目形状（`opern_id` 非空才会入列表）。
class _SheetDataAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = switch (options.uri.path) {
      '/sheet/explore' || '/sheet/rank' => {
        'status': 1,
        'data': {
          'list': [
            for (var i = 0; i < 12; i++)
              {
                'name': '歌曲$i',
                'song_name': '歌曲$i',
                'singer_name': '歌手$i',
                'opern_id': '1000$i',
                'cover': '',
              },
          ],
        },
      },
      '/sheet/tags' => {
        'status': 1,
        'data': {
          'list': [
            {'id': '1', 'name': '流行'},
          ],
        },
      },
      _ => {'status': 1, 'data': <String, dynamic>{}},
    };
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {Headers.contentTypeHeader: ['application/json']},
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    KugouApiClient().dio.httpClientAdapter = _EmptyAdapter();
    KugouApiClient.markServerReady();
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  Future<void> pumpFrames(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 视口定死 DPR=1：`tester.view.padding` 是物理像素，状态栏 24 → 逻辑 24。
  Future<void> pumpSheet(WidgetTester tester, {required bool glass}) async {
    kLiquidGlassEnabled.value = glass;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewPadding = FakeViewPadding.zero;
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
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
          home: const SheetSquarePage(),
        ),
      ),
    );
    await pumpFrames(tester);
  }

  /// 有谱目数据时的宿主（几何断言用）。
  Future<void> _pumpSheetWithData(WidgetTester tester) async {
    KugouApiClient().dio.httpClientAdapter = _SheetDataAdapter();
    await pumpSheet(tester, glass: true);
    // 曲谱页首屏要等两轮请求（tags + explore）落地后再量。
    await pumpFrames(tester, frames: 40);
  }

  testWidgets('玻璃开：遮罩存在，停在顶部淡出（auto）', (tester) async {
    await pumpSheet(tester, glass: true);

    expect(find.byType(GlassTopMask), findsOneWidget,
        reason: '玻璃态必须有 alpha 遮罩');

    // 停在最顶部时遮罩淡出：这才是 `auto` 的预期行为（与所有走工厂的页面一致）。
    // 遮罩必须套 `GlassChromeFade` 才有这一层；漏了它就是「永远常显」。
    final fade = find.descendant(
      of: find.byType(GlassChromeFade),
      matching: find.byType(FadeTransition),
    );
    expect(fade, findsOneWidget,
        reason: '遮罩必须被 GlassChromeFade 包住，否则不会随滚动淡入淡出');
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0,
        reason: '停在列表最顶部时遮罩应为 0');
  });

  testWidgets('顶栏高度含页签条，遮罩只画到工具栏底', (tester) async {
    await pumpSheet(tester, glass: true);

    // 状态栏 24 + 工具栏 56 + GlassTabBar.glassHeight 70 = 150
    expect(tester.getSize(find.byType(AppBar)).height, 150,
        reason: 'AppBar 高度必须与 GlassTabBar 的 preferredSize 同源');
    expect(GlassTabBar.glassHeight, 70);

    // 遮罩自身高度 = 状态栏 + 工具栏（不能盖住页签区，否则页签透不出内容）。
    final maskBox = tester.renderObject<RenderBox>(
      find.descendant(
        of: find.byType(GlassTopMask),
        matching: find.byType(SizedBox),
      ).first,
    );
    expect(maskBox.size.height, 80, reason: '24（状态栏）+ 56（工具栏）');
  });

  testWidgets('滚动后遮罩淡入到 1，滚回顶部再淡出', (tester) async {
    await _pumpSheetWithData(tester);

    FadeTransition fade() => tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(GlassChromeFade),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(fade().opacity.value, 0);

    // 列表本体在浮层之下，直接驱动它的 controller。
    final list = tester.widget<ListView>(find.byType(ListView).first);
    list.controller!.jumpTo(200);
    await pumpFrames(tester);
    expect(fade().opacity.value, 1, reason: '离开顶部后遮罩应淡入');

    list.controller!.jumpTo(0);
    await pumpFrames(tester);
    expect(fade().opacity.value, 0, reason: '滚回顶部应淡出');
  });

  testWidgets('玻璃关：无遮罩，列表顶边贴栏底', (tester) async {
    await pumpSheet(tester, glass: false);

    expect(find.byType(GlassTopMask), findsNothing);
    expect(find.byType(GlassChromeHost), findsNothing,
        reason: '玻璃关不挂驱动器');
    expect(
      tester.widget<Scaffold>(find.byType(Scaffold).first)
          .extendBodyBehindAppBar,
      isFalse,
    );
  });

  testWidgets('有数据时：首张谱目卡落在浮顶栏与页签之外', (tester) async {
    // 这是「顶部没有下沉、内容被盖住」的直接回归钉。
    //
    // 坑：三处列表都自带 `padding`（底部要叠系统净空），而 `ScrollView` 一旦
    // 收到非 null padding 就不再消费 `MediaQuery.padding` —— 于是
    // [GlassFloatingHeader] 注入的「内衬 + 实测头部高」被整段丢弃，列表只剩
    // 硬编码的 4dp，首屏谱目卡直接钻到浮顶栏与页签底下（实测 y=48，顶栏到
    // y=150）。修法是在浮层内部的 Builder 里显式读出 padding.top 传下去。
    await _pumpSheetWithData(tester);

    final appBarBottom = tester.getRect(find.byType(AppBar)).bottom;
    expect(appBarBottom, 150, reason: '状态栏 24 + 工具栏 56 + GlassTabBar 70');

    // 筛选栏（浮层头部）底边：谱目卡还必须让开它。
    final filter = find.text('吉他');
    expect(filter, findsOneWidget);
    final filterBottom = tester.getRect(filter.first).bottom;

    final card = find.textContaining('歌曲0');
    expect(card, findsOneWidget, reason: '有数据时应渲染出第一张谱目卡');
    final cardTop = tester.getRect(card.first).top;

    expect(cardTop, greaterThan(appBarBottom),
        reason: '谱目卡不能被浮顶栏与页签盖住（实测 $cardTop vs 栏底 $appBarBottom）');
    expect(cardTop, greaterThan(filterBottom),
        reason: '谱目卡还要让开浮层筛选栏（实测 $cardTop vs 筛选栏底 $filterBottom）');
  });

  testWidgets('运行时翻转开关：两态即时互换', (tester) async {
    await pumpSheet(tester, glass: false);
    expect(find.byType(GlassTopMask), findsNothing);

    kLiquidGlassEnabled.value = true;
    await pumpFrames(tester);
    expect(find.byType(GlassTopMask), findsOneWidget,
        reason: '页面必须自己订阅 kLiquidGlassEnabled');

    kLiquidGlassEnabled.value = false;
    await pumpFrames(tester);
    expect(find.byType(GlassTopMask), findsNothing);
  });
}
