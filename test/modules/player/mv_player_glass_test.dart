// MV 播放页与弹幕输入条的液态玻璃适配回归钉。
//
// 此前的缺陷（同 charts_scene_glass_test.dart 钉过的一批页面）：顶栏换透明
// 写法但**没开 extendBodyBehindAppBar、列表没让出顶栏高度、页面不订阅玻璃
// 开关** → 栏体透明了却没有内容从背后经过；开关翻转运行的页面也不换型。
//
// 钉四件事：
// 1. 玻璃开：遮罩 + body 在栏下 + 正圆玻璃返回键；
// 2. 玻璃关：无遮罩、body 不在栏下，逐像素回落；
// 3. 运行时翻转开关：两态即时互换（缺 ListenableBuilder 时必失败）；
// 4. 弹幕输入条两态：玻璃胶囊开启入口 / 玻璃输入框 / 主色玻璃发送钮 vs
//    原描边按钮与实色输入框。
//
// 页面用 albumAudioId 为 null 的歌曲：`_loadMv` 直接落 noMv 态 —— 不走查询
// 链、不初始化视频控制器（测试环境没有 video_player 插件），Scaffold +
// AppBar 的玻璃装配即可完整断言。视频控件条（Chewie customControls）依赖
// 真实视频，布局与交互留给真机验证。

import 'package:flutter_test/flutter_test.dart';
// MaterialApp / Scaffold / AppBar 一律取 material_ui 的 fork 版：mv_player_page
// 的 AppBar 来自 material_ui，其 build 首行断言 fork 版 MaterialLocalizations
// —— 官方 MaterialApp 注册的是官方类型，断言找不到会整页炸掉（与
// charts_scene_glass_test.dart 同款 import 口径）。
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/player/mv_player_page.dart';
import 'package:md3music/modules/player/widgets/mv_danmaku_input_bar.dart';
import 'package:md3music/modules/player/widgets/video_frost_glass.dart';
import 'package:md3music/providers/dlna_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';
import 'package:md3music/widgets/glass/glass_top_mask.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    kLiquidGlassEnabled.value = false;
    kGlassStyleOverrides.value = const GlassStyleOverrides();
  });

  /// 玻璃件含持续动效，pumpAndSettle 会超时；有界帧泵代替。
  Future<void> pumpFrames(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  const Song song = Song(
    id: 's1',
    title: '测试歌曲',
    artist: '测试歌手',
    album: '测试专辑',
    duration: Duration(seconds: 100),
  );

  /// MV 页作为二级路由 push（返回键才会出现），provider 栈给 initState 用。
  Future<void> pumpMvPage(WidgetTester tester, {required bool glass}) async {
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
          ChangeNotifierProvider<PlayerProvider>(
            create: (_) => PlayerProvider(),
          ),
          ChangeNotifierProvider<DlnaProvider>(create: (_) => DlnaProvider()),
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
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const MvPlayerPage(song: song),
                    ),
                  ),
                  child: const Text('进入 MV'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入 MV'));
    await pumpFrames(tester);
  }

  group('MV 播放页', () {
    testWidgets('玻璃开：遮罩 + body 在栏下 + 正圆玻璃返回键', (tester) async {
      await pumpMvPage(tester, glass: true);

      expect(find.byType(GlassTopMask), findsOneWidget,
          reason: '玻璃态顶栏必须有 alpha 渐变遮罩');
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isTrue,
          reason: 'body 不在栏下，玻璃顶栏背后就没有内容可透出');
      expect(find.byType(AppBackButton), findsOneWidget,
          reason: '二级页返回键必须是玻璃圆钮（默认 leading 是裸图标）');
      expect(
        find.descendant(
          of: find.byType(AppBackButton),
          matching: find.byType(prism.LiquidGlass),
        ),
        findsOneWidget,
      );
    });

    testWidgets('玻璃关：逐像素回落（无遮罩 / body 不在栏下）', (tester) async {
      await pumpMvPage(tester, glass: false);

      expect(find.byType(GlassTopMask), findsNothing);
      expect(find.byType(AppBackButton), findsNothing);
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).last);
      expect(scaffold.extendBodyBehindAppBar, isFalse);
    });

    testWidgets('运行时翻转开关：两态即时互换', (tester) async {
      await pumpMvPage(tester, glass: false);
      expect(find.byType(GlassTopMask), findsNothing);

      kLiquidGlassEnabled.value = true;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsOneWidget);
      expect(
        tester
            .widget<Scaffold>(find.byType(Scaffold).last)
            .extendBodyBehindAppBar,
        isTrue,
        reason: '页面必须订阅 kLiquidGlassEnabled，否则缓存的子树不会重跑 build',
      );

      kLiquidGlassEnabled.value = false;
      await pumpFrames(tester);
      expect(find.byType(GlassTopMask), findsNothing);
    });
  });

  group('弹幕输入条', () {
    Future<void> pumpInputBar(
      WidgetTester tester, {
      required bool glass,
      bool enabled = true,
    }) async {
      kLiquidGlassEnabled.value = glass;
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(400, 800);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MvDanmakuInputBar(enabled: enabled, onSubmit: (_) {}),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('玻璃关：原描边按钮与实色输入框', (tester) async {
      await pumpInputBar(tester, glass: false, enabled: false);
      expect(find.byType(GlassPillButton), findsNothing);
      expect(find.byType(OutlinedButton), findsOneWidget);

      await pumpInputBar(tester, glass: false);
      expect(find.byType(prism.LiquidGlass), findsNothing);
      expect(find.byType(GlassCircleButton), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('玻璃开：胶囊开启入口 + 玻璃输入框 + 玻璃发送钮', (tester) async {
      await pumpInputBar(tester, glass: true, enabled: false);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byType(GlassPillButton), findsOneWidget);

      // 开启态：输入框胶囊 + 发送钮各一个玻璃面
      await pumpInputBar(tester, glass: true);
      expect(find.byType(prism.LiquidGlass), findsNWidgets(2));
      expect(find.byType(GlassCircleButton), findsOneWidget);
    });
  });

  group('视频毛玻璃面板', () {
    // VideoFrostGlass 是合成器级 BackdropFilter（能采样真实视频纹理），与
    // prism 玻璃（picture 捕获，捕不到视频）是两个体系：钉住其结构，防止
    // 被误改回 prism 面板 —— 压在视频上的 prism 面板只能折射到黑底。
    testWidgets('毛玻璃面板：ClipRRect + BackdropFilter 结构', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFrostGlass(
              borderRadius: BorderRadius.circular(24),
              padding: const EdgeInsets.all(8),
              child: const SizedBox(width: 200, height: 40),
            ),
          ),
        ),
      );
      expect(find.byType(ClipRRect), findsOneWidget,
          reason: '必须先裁剪再 blur，否则模糊会沿矩形边缘向外扩散');
      expect(find.byType(BackdropFilter), findsOneWidget);
    });

    testWidgets('毛玻璃圆钮：含 BackdropFilter 与图标', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoFrostCircleButton(
              onPressed: () {},
              icon: const Icon(Icons.play_arrow),
              side: 56,
            ),
          ),
        ),
      );
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
    });
  });
}
