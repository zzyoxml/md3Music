// 发现页模块网格的滚动重建回归测试。
//
// 钉住：纵向滚动只改变 scrollOffset 时，网格不重新构建各模块（sectionBuilder
// 调用次数不随滚动增加）；面板宽度、配置、档位变化时才重新构建。

import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/core/build_flags.dart';
import 'package:md3music/core/services/device_memory_info.dart';
import 'package:md3music/modules/discover/discover_sections.dart';

void main() {
  testWidgets('纵向滚动不重建模块；宽度/档位变化时才重新构建', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.reset);

    var builds = 0;
    Widget buildPage({
      double width = 420,
      DiscoverSectionConfig config = const DiscoverSectionConfig(hidden: {}),
    }) {
      return MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: CustomScrollView(
                slivers: [
                  DiscoverSectionsSliver(
                    config: config,
                    onEdit: () {},
                    sectionBuilder: (section) {
                      builds++;
                      return SizedBox(
                        key: ValueKey('cell-${section.name}'),
                        height: 260,
                        child: Text(section.label),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(buildPage());
    await tester.pumpAndSettle();
    final initialBuilds = builds;
    expect(initialBuilds, greaterThan(0));

    // 连续上下滚动多次：网格布局每帧约束不变，缓存命中后 sectionBuilder 不再被调用。
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 180));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(builds, initialBuilds,
        reason: '纵向滚动期间模块构建器不应被重复调用');
    expect(tester.takeException(), isNull);

    // 面板宽度变化后允许重新构建。
    await tester.pumpWidget(buildPage(width: 720));
    await tester.pumpAndSettle();
    expect(builds, greaterThan(initialBuilds),
        reason: '宽度变化应重新构建布局');
    final afterResize = builds;

    // 再次滚动仍不重建。
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(builds, afterResize);
    expect(tester.takeException(), isNull);

    // 仅改档位（尺寸）才使缓存失效并重建。
    await tester.pumpWidget(buildPage(
      width: 720,
      config: const DiscoverSectionConfig(hidden: {})
          .withSize(DiscoverSection.daily, DiscoverSectionSize.large),
    ));
    await tester.pumpAndSettle();
    expect(builds, greaterThan(afterResize),
        reason: '档位变化应重新构建布局');
    expect(tester.takeException(), isNull);
  });

  testWidgets('卡片数从 0 变 N 时重建网格，概念卡片槽位无需编辑态即出现', (tester) async {
    // 冷启动回归：首帧 discoverCards 为空（availableCardCount=0），数据到达后
    // 变为 N。若缓存键漏掉 availableCardCount，网格会命中旧空布局，卡片要等
    // 进入编辑态使缓存失效后才显示。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1600);
    addTearDown(tester.view.reset);

    var builds = 0;
    Widget buildPage(int cardCount) => MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 420,
                child: CustomScrollView(
                  slivers: [
                    DiscoverSectionsSliver(
                      config: DiscoverSectionConfig(hidden: const {})
                          .withAvailableCardCount(cardCount),
                      onEdit: () {},
                      sectionBuilder: (section) {
                        builds++;
                        return SizedBox(
                          key: ValueKey('cell-${section.name}'),
                          height: 120,
                          child: Text(section.label),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

    // 首帧：无任何卡片数据，概念卡片槽位全部被 visible 过滤。
    await tester.pumpWidget(buildPage(0));
    await tester.pumpAndSettle();
    final initialBuilds = builds;
    expect(find.byKey(const ValueKey('cell-conceptCard1')), findsNothing);

    // 数据到达：卡片数变成 3，网格必须重建并让前三张槽位进入布局。
    await tester.pumpWidget(buildPage(3));
    await tester.pumpAndSettle();
    expect(builds, greaterThan(initialBuilds),
        reason: '卡片数变化应使网格缓存失效并重建');
    expect(find.byKey(const ValueKey('cell-conceptCard1')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('低内存设备：非 TV 正常浏览只挂载视口内模块，滚到底部才懒加载', (tester) async {
    debugSetLowMemoryDeviceForTest(true);
    addTearDown(() => debugSetLowMemoryDeviceForTest(false));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          controller: controller,
          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
          slivers: [
            DiscoverSectionsSliver(
              config: DiscoverSectionConfig(hidden: const {})
                  .withAvailableCardCount(10),
              onEdit: () {},
              sectionBuilder: (section) => SizedBox(
                key: ValueKey('cell-${section.name}'),
                height: 320,
                child: Text(section.label),
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('cell-conceptCard10'), skipOffstage: false),
      findsNothing,
      reason: '低内存设备非 TV 也只挂载视口内模块，末位模块不得提前创建 Element',
    );

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cell-conceptCard10'), skipOffstage: false),
      findsOneWidget,
      reason: '滚到底部后末位模块才懒加载挂载',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('加载中（availableCardCount=-1）槽位仍在布局里，骨架有位置渲染', (tester) async {
    // 冷启动首帧数据未到：页面用 -1 保留全部槽位，sectionBuilder 拿到槽位后
    // 才能渲染 DiscoverSectionFadeSwap 的骨架。若这里被裁掉，骨架无从显示。
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1600);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 420,
            child: CustomScrollView(
              slivers: [
                DiscoverSectionsSliver(
                  config: DiscoverSectionConfig(hidden: const {})
                      .withAvailableCardCount(-1),
                  onEdit: () {},
                  sectionBuilder: (section) => SizedBox(
                    key: ValueKey('cell-${section.name}'),
                    height: 120,
                    child: Text(section.label),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('cell-conceptCard1')), findsOneWidget,
        reason: '加载中槽位应留在布局里供骨架占位');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV：整行分带懒加载，视口外的模块与页尾不提前挂载', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(960, 540);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CustomScrollView(
          controller: controller,
          slivers: [
            DiscoverSectionsSliver(
              config: DiscoverSectionConfig(hidden: const {})
                  .withAvailableCardCount(10),
              onEdit: () {},
              sectionBuilder: (section) => SizedBox(
                key: ValueKey('cell-${section.name}'),
                height: 320,
                child: Text(section.label),
              ),
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('cell-conceptCard10'), skipOffstage: false),
      findsNothing,
      reason: 'TV 下未滚到的整行模块不应提前挂载（否则离屏焦点会把下键直接拉到底部）',
    );
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('cell-conceptCard10'), skipOffstage: false),
      findsOneWidget,
      reason: '滚到底部后最后模块才挂载',
    );
  }, skip: !kTvBuild);
}
