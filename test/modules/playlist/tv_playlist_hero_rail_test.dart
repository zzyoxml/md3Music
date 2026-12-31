import 'package:dpad/dpad.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:md3music/widgets/tv_detail_hero_rail.dart';

/// TV 歌单详情左栏主视觉：长标题 + 1.3× 字号不溢出，封面装饰不进语义树，
/// 唯一可点控件是左上返回钮。
void main() {
  Widget host({
    String title = '我的私人歌单',
    String metadata = '小明 · 12 首 · 约 48 分钟',
    List<String?> songArtworkUris = const [null, null, null],
    VoidCallback? onBack,
    double textScale = 1.0,
    String? description,
    String descriptionLabel = '介绍',
    String? descriptionDebugLabel,
    Widget? details,
  }) {
    return MaterialApp(
      theme: ThemeData(useMaterial3: true),
      builder: textScale == 1.0
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 320,
            height: 520,
            child: TvDetailHeroRail(
              title: title,
              kicker: '歌单 · Playlist',
              metadata: metadata,
              artworkUri: null,
              songArtworkUris: songArtworkUris,
              description: description,
              descriptionLabel: descriptionLabel,
              descriptionDebugLabel: descriptionDebugLabel,
              details: details,
              onBack: onBack ?? () {},
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('长标题、1.3× 字号、3 首小封面时无溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(
        title: '一个非常非常长的歌单标题用来验证两行截断不会撑破左栏边界',
        metadata: '一个名字也很长的创建者 · 128 首 · 约 12 小时 40 分',
        songArtworkUris: [null, null, null],
        textScale: 1.3,
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('tv-playlist-hero-rail')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-playlist-rail-mini-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-playlist-rail-mini-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-playlist-rail-mini-2')), findsOneWidget);
  });

  testWidgets('返回钮是唯一可点控件，封面临时占位不进图像语义', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(host());
    await tester.pump();
    expect(find.byKey(const ValueKey('tv-playlist-rail-back')), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.bySemanticsLabel('返回'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('我的私人歌单')), findsWidgets);
    // 封面装饰被 ExcludeSemantics 包住，不产生图片/队列图标语义。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('tv-playlist-rail-artwork')),
        matching: find.bySemanticsLabel(RegExp('.+')),
      ),
      findsNothing,
    );
    semantics.dispose();
  });

  testWidgets('详情左栏封面显式开启 PhysicalShape 裁剪（避免退化成矩形）', (
    tester,
  ) async {
    await tester.pumpWidget(host(songArtworkUris: [null, null, null]));
    await tester.pump();
    final artwork = find.byKey(const ValueKey('tv-playlist-rail-artwork'));
    final shapes = tester.widgetList<PhysicalShape>(
      find.descendant(of: artwork, matching: find.byType(PhysicalShape)),
    );
    expect(shapes, isNotEmpty);
    expect(shapes.first.clipBehavior, Clip.antiAlias);
    final minis = tester.widgetList<PhysicalShape>(
      find.descendant(
        of: find.byKey(const ValueKey('tv-playlist-rail-mini-0')),
        matching: find.byType(PhysicalShape),
      ),
    );
    expect(minis.single.clipBehavior, Clip.antiAlias);
  });

  testWidgets('四张 shapes 封面等大、同顶对齐且第一张在最上层', (tester) async {
    await tester.pumpWidget(host(songArtworkUris: [null, null, null]));
    await tester.pump();
    final main = find.byKey(const ValueKey('tv-playlist-rail-artwork'));
    final minis = [
      for (var i = 0; i < 3; i++)
        find.byKey(ValueKey('tv-playlist-rail-mini-$i')),
    ];
    expect(tester.getSize(main), const Size(136, 136));
    final mainTop = tester.getTopLeft(main).dy;
    for (final mini in minis) {
      expect(tester.getSize(mini), const Size(136, 136));
      expect(tester.getTopLeft(mini).dy, mainTop, reason: '四张封面应同顶同高');
    }
    // 层级：主封面最后绘制（位于 Stack children 末尾），其余依次向下。
    final stack = tester.widget<Stack>(
      find
          .ancestor(of: main, matching: find.byType(Stack))
          .first,
    );
    final keys = [
      for (final child in stack.children)
        (child as Positioned).child.key as ValueKey<String>?,
    ];
    expect(keys.last, const ValueKey('tv-playlist-rail-artwork'));
    expect(keys.indexOf(const ValueKey('tv-playlist-rail-mini-0')),
        lessThan(keys.indexOf(const ValueKey('tv-playlist-rail-artwork'))));
    expect(keys.indexOf(const ValueKey('tv-playlist-rail-mini-1')),
        lessThan(keys.indexOf(const ValueKey('tv-playlist-rail-mini-0'))));
    expect(keys.indexOf(const ValueKey('tv-playlist-rail-mini-2')),
        lessThan(keys.indexOf(const ValueKey('tv-playlist-rail-mini-1'))));
    // 透明度梯度：主封面 1.0，越靠后越透明。
    double opacityOf(Finder finder) => tester
        .widget<Opacity>(
          find.descendant(of: finder, matching: find.byType(Opacity)).first,
        )
        .opacity;
    expect(opacityOf(main), 1.0);
    expect(opacityOf(minis[0]), 0.8);
    expect(opacityOf(minis[1]), 0.6);
    expect(opacityOf(minis[2]), 0.4);
  });

  testWidgets('左栏介绍卡可聚焦，OK 可展开/收起', (tester) async {
    const longDesc =
        '这是一段很长的歌单介绍，用来验证左侧介绍卡默认只显示两行，'
        '聚焦后按选中键可以完整展开，再次按下可以收起。';
    await tester.pumpWidget(
      host(
        description: longDesc,
        descriptionLabel: '歌单介绍',
        descriptionDebugLabel: 'tv-playlist-description',
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('tv-playlist-description')),
      findsOneWidget,
    );
    expect(find.text('歌单介绍'), findsOneWidget);
    DpadFocusable descFocusable() => tester.widget<DpadFocusable>(
          find.byWidgetPredicate(
            (w) =>
                w is DpadFocusable &&
                w.debugLabel == 'tv-playlist-description',
          ),
        );
    Text descText() => tester.widget<Text>(find.text(longDesc));
    expect(descFocusable().onSelect, isNotNull);
    expect(descText().maxLines, 2);

    descFocusable().onSelect!();
    await tester.pump(const Duration(milliseconds: 300));
    expect(descText().maxLines, isNull);

    descFocusable().onSelect!();
    await tester.pump(const Duration(milliseconds: 300));
    expect(descText().maxLines, 2);
  });

  testWidgets('附加信息区（专辑发行时间/语言等）显示在左栏简介之上', (tester) async {
    await tester.pumpWidget(
      host(
        details: const Text('发行时间：2024-01-01'),
        description: '专辑介绍正文',
        descriptionLabel: '专辑介绍',
      ),
    );
    await tester.pump();
    final detailsFinder = find.text('发行时间：2024-01-01');
    final descriptionFinder = find.text('专辑介绍');
    expect(detailsFinder, findsOneWidget);
    expect(descriptionFinder, findsOneWidget);
    expect(
      tester.getTopLeft(detailsFinder).dy,
      lessThan(tester.getTopLeft(descriptionFinder).dy),
      reason: '专辑元数据应位于左栏简介卡上方',
    );
  });

  testWidgets('返回钮回调生效', (tester) async {
    var backs = 0;
    await tester.pumpWidget(host(onBack: () => backs++));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tv-playlist-rail-back')));
    expect(backs, 1);
  });
}