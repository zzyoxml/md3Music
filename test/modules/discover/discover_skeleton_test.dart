import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/modules/discover/discover_skeleton.dart';
import 'package:kupod_musicdisk/widgets/app_animation.dart';

void main() {
  testWidgets('ShimmerLoading 全行程（含水平/倾斜）无 stops/轴越界断言',
      (tester) async {
    // 逐帧推进共享 60fps 节拍：旧实现在 t<0.3 / t>0.7 时 stops 越出 [0,1]
    // 触发 Flutter 断言；倾斜扫光用平移渐变轴，同样要扫满一轮不出错。
    for (final diagonal in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: ShimmerLoading(height: 52, diagonal: diagonal),
            ),
          ),
        ),
      ));
      // 1000ms 一轮：每 16ms 步进推进节拍，跑满一整圈（100×16=1600ms）。
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull,
          reason: diagonal ? '倾斜扫光扫满一轮不应有异常' : '水平扫光不应有异常');
    }
  });

  testWidgets('液态玻璃开启时 ShimmerLoading 降频重绘且无异常', (tester) async {
    // 玻璃宿主每帧全屏抓图 + 模糊，骨架每帧重绘会让捕获指纹失效、拖慢整帧。
    // 开启玻璃后扫光应降频推进（约 60ms 一拍），但不能抛 stops/轴越界断言。
    kLiquidGlassEnabled.value = true;
    addTearDown(() => kLiquidGlassEnabled.value = false);
    for (final diagonal in [false, true]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              child: ShimmerLoading(height: 52, diagonal: diagonal),
            ),
          ),
        ),
      ));
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
    expect(tester.takeException(), isNull,
        reason: '玻璃开启时降频扫光不应有异常');
  });

  testWidgets('减弱动态效果：骨架静态渲染、扫光不推进', (tester) async {
    // 与 glass_chrome / prism_ui SkeletonPill 同口径：disableAnimations
    // 为 true 时不挂共享节拍，扫光停在初始静态底色块。
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 200,
                child: const ShimmerLoading(height: 52),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);

    CustomPainter? painterOf() => tester.widget<CustomPaint>(
          find.descendant(
            of: find.byType(ShimmerLoading),
            matching: find.byType(CustomPaint),
          ),
        ).painter;
    final first = painterOf();
    // 跑满两轮（100 拍 × 16ms）：挂节拍的话 painter 每拍重建。
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(painterOf(), same(first),
        reason: '减弱动效下扫光不推进：painter 实例应保持不变');
    expect(tester.takeException(), isNull);
  });

  testWidgets('歌曲行骨架渲染 4 行、无按钮 / 焦点语义', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: DiscoverSongRowsSkeleton()),
      ),
    ));
    await tester.pump();
    final shimmers = find.byType(ShimmerLoading);
    // 4 行 ×（封面 + 标题 + 副标题 + 尾部圆钮位）= 16 块。
    expect(shimmers, findsNWidgets(16));
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(InkWell), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('专辑格骨架渲染 4 格、无交互控件', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: DiscoverAlbumGridSkeleton()),
      ),
    ));
    await tester.pump();
    // 4 格 ×（封面 + 两行标题）= 12 块。
    expect(find.byType(ShimmerLoading), findsNWidgets(12));
    expect(find.byType(InkWell), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // 注意：ShimmerLoading 挂的是 PlayerFrameDriver 的周期 Timer，永远在产帧，
  // 这些用例一律用显式时长 pump，不能用 pumpAndSettle（必然超时）。
  testWidgets('骨架 → 内容：加载期出标题 + 骨架，翻回后淡入替换', (tester) async {
    Widget wrap(bool loading) => MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: DiscoverSectionFadeSwap(
                title: '每日推荐',
                loading: loading,
                skeleton: const DiscoverSongRowsSkeleton(rows: 2),
                content: const Text('真实内容'),
              ),
            ),
          ),
        );

    await tester.pumpWidget(wrap(true));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('每日推荐'), findsOneWidget, reason: '标题不依赖网络，冷启动就定稿');
    expect(find.text('真实内容'), findsNothing);
    // 2 行 × 4 块 = 8 块骨架。
    expect(find.byType(ShimmerLoading), findsNWidgets(8));

    await tester.pumpWidget(wrap(false));
    await tester.pump();
    // 交叉淡入进行中：新旧两棵树同时在树上，且都钉在顶边不跳位。
    final skeletonTree =
        find.byKey(const ValueKey('discover-skeleton-每日推荐'));
    final contentTree = find.byKey(const ValueKey('discover-content-每日推荐'));
    expect(contentTree, findsOneWidget);
    expect(skeletonTree, findsOneWidget);
    expect(find.text('真实内容'), findsOneWidget);
    // 2 行 × 4 块 = 8 块骨架仍在（未淡完）。
    expect(find.byType(ShimmerLoading), findsNWidgets(8));
    expect(tester.getTopLeft(skeletonTree), tester.getTopLeft(contentTree),
        reason: 'layoutBuilder 钉顶：淡入过程只有透明度在动，区块不上下跳');

    await tester.pump(const Duration(milliseconds: 320));
    await tester.pump(const Duration(milliseconds: 16));
    // 动画结束后骨架整棵退场，只剩真实内容。
    expect(find.byType(ShimmerLoading), findsNothing);
    expect(find.text('真实内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整行区块底板与方形卡同色，骨架也套同一层', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DiscoverSectionFadeSwap(
            title: '每日推荐',
            loading: true,
            skeleton: DiscoverSongRowsSkeleton(rows: 1),
            content: SizedBox.shrink(),
          ),
        ),
      ),
    ));
    await tester.pump();
    final panel = find.byType(DiscoverSectionPanel);
    expect(panel, findsOneWidget);
    final material = tester.widget<Material>(
      find.descendant(of: panel, matching: find.byType(Material)).first,
    );
    expect(material.color,
        Theme.of(tester.element(panel)).colorScheme.surfaceContainerLow);
  });
}
