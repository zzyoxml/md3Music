// 本地音乐「文件夹」页签多选按钮的回归钉。
//
// 背景（2026-11-25 用户报障）：玻璃态下切到「文件夹」页签，列表上方那行
// 「N 个文件夹 + 多选 / 全选 / 移除」被 alpha 遮罩盖住、并且**点不动**。
// 根因不是遮罩吃了手势，而是位置：`extendBodyBehindAppBar` 让 body 顶到栏下
// （library_page.dart 的 `Scaffold`），而 Scaffold 把 appBar 画在 body **之后**
// （scaffold.dart:3028 body → :3062 appBar），AppBar 内部的
// `Material(type: canvas)` 默认 `absorbHitTest = true`（material.dart:491/618）
// —— 整个顶栏矩形（含透明区）吞掉指针事件。那一行正好落在顶栏矩形里。
//
// 修法与「曲目」页签一致：把操作上提到顶栏 `actions`（FoldersToolbarActions），
// 列表侧传 `showHeaderActions: false`。本文件钉四件事：
// 1. 文件夹页签不再有 body 内那一行（否则又会被吞）；
// 2. 顶栏按钮**真实可点**（改造前 tester.tap 命中的是 AppBar，断言会失败）；
// 3. 玻璃关 / 玻璃开两种形态与门控（曲目页签不出现「多选」、无文件夹不出现）；
// 4. controller 的状态机（可见集合回填、全选、空列表自动退出多选）。

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/core/glass/glass_layer.dart';
import 'package:md3music/core/glass/glass_localizations.dart';
import 'package:md3music/core/glass/glass_mode.dart';
import 'package:md3music/core/glass/glass_style.dart';
import 'package:md3music/data/models/music_folder.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/library/folders_page.dart';
import 'package:md3music/modules/library/folders_toolbar.dart';
import 'package:md3music/modules/library/library_page.dart';
import 'package:md3music/providers/device_provider.dart';
import 'package:md3music/providers/grid_columns_provider.dart';
import 'package:md3music/providers/library_provider.dart';
import 'package:md3music/providers/local_favorites_provider.dart';
import 'package:md3music/providers/player_provider.dart';
import 'package:md3music/providers/tab_config_provider.dart';
import 'package:md3music/widgets/glass/glass_controls.dart';

/// 只回放内存状态的 LibraryProvider：不碰仓库 / 文件系统，`removeFoldersFromIndex`
/// 直接在同一份内存数据上删掉目录，够验「按钮点下去真的触达了业务」。
class _Library extends LibraryProvider {
  _Library(this.mutableFolders);

  List<MusicFolder> mutableFolders;
  final List<Set<String>> removedRequests = [];

  @override
  bool get hasMusic => true;

  @override
  List<MusicFolder> get folders => mutableFolders;

  @override
  Future<void> loadSavedSongs() async {}

  @override
  Future<void> loadScanFolders() async {}

  @override
  Future<void> loadLocalMusic() async {}

  @override
  Future<void> removeFoldersFromIndex(Iterable<String> paths) async {
    final targets = paths.toSet();
    removedRequests.add(targets);
    mutableFolders = mutableFolders
        .where((folder) => !targets.contains(folder.path))
        .toList();
    notifyListeners();
  }
}

class _Player extends ChangeNotifier implements PlayerProvider {
  @override
  Song? get currentSong => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MusicFolder _folder(String name) => MusicFolder(
  path: '/Music/$name',
  name: name,
  songIds: const [],
);

/// 与 app.dart 同构的宿主：玻璃宿主层 + prism 文案委托（缺了它 prism 组件
/// 取 `UiLocalizations` 会 assert）。
Widget _host(LibraryProvider library, {required bool glass}) {
  kLiquidGlassEnabled.value = glass;
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<LibraryProvider>.value(value: library),
      ChangeNotifierProvider<PlayerProvider>(create: (_) => _Player()),
      ChangeNotifierProvider(create: (_) => LocalFavoritesProvider()),
      ChangeNotifierProvider(create: (_) => TabConfigProvider()),
      ChangeNotifierProvider(create: (_) => GridColumnsProvider()),
      ChangeNotifierProvider(create: (_) => DeviceProvider()),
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
      home: const LibraryPage(),
    ),
  );
}

/// 玻璃件含持续动效，pumpAndSettle 会超时提前返回；用有界帧泵。
Future<void> _pumpFrames(WidgetTester tester, {int frames = 30}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

/// 切到「文件夹」页签（玻璃态页签是 prism Dock，标签文字仍是同一份文案）。
Future<void> _openFoldersTab(WidgetTester tester) async {
  await tester.tap(find.text('文件夹').first);
  await _pumpFrames(tester);
}

Finder _inAppBar(Finder matching) =>
    find.descendant(of: find.byType(AppBar), matching: matching);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => kLiquidGlassEnabled.value = false);

  group('FoldersToolbarController', () {
    test('回填可见项时剔除已消失的选中项，列表清空自动退出多选', () {
      final controller = FoldersToolbarController();
      addTearDown(controller.dispose);

      controller.syncFolders(['/a', '/b']);
      controller.toggleSelecting();
      controller.toggleSelectAll();
      expect(controller.selectedCount, 2);
      expect(controller.allSelected, isTrue);

      // 一个目录消失：只保留仍可见的那项，多选态保持。
      controller.syncFolders(['/a']);
      expect(controller.selected, {'/a'});
      expect(controller.selecting, isTrue);

      // 全部消失：退出多选，不留在空的多选态。
      controller.syncFolders(const []);
      expect(controller.selected, isEmpty);
      expect(controller.selecting, isFalse);
    });

    test('列表清空时即使没有选中项也要退出多选（顶栏不能停在多选态）', () {
      final controller = FoldersToolbarController();
      addTearDown(controller.dispose);

      controller.syncFolders(['/a']);
      controller.toggleSelecting();
      expect(controller.selecting, isTrue);
      expect(controller.selected, isEmpty);

      var notified = 0;
      controller.addListener(() => notified++);
      // 非构建期发生（真实点击后的重建 / 单测）：直接通知，不等帧。
      controller.syncFolders(const []);
      // 选中项数量没变（都是 0），但 selecting 翻了 —— 必须通知，
      // 否则顶栏会一直停在「全选/移除/退出」那组按钮上。
      expect(controller.selecting, isFalse);
      expect(notified, 1);
    });

    test('全选 / 取消全选与移除可用性三态', () {
      final controller = FoldersToolbarController();
      addTearDown(controller.dispose);
      controller.syncFolders(['/a', '/b']);
      controller.toggleSelecting();

      // 未注册回调（页面未挂载）：即使有选中也不可用。
      controller.toggle('/a');
      expect(controller.canRemove, isFalse);

      controller.onRemoveSelected = () {};
      expect(controller.canRemove, isTrue);

      controller.setRemoving(true);
      expect(controller.canRemove, isFalse, reason: '移除进行中不能重复点');
      controller.setRemoving(false);

      controller.toggleSelectAll();
      expect(controller.allSelected, isTrue);
      controller.toggleSelectAll();
      expect(controller.selected, isEmpty);
    });

    test('长按只选中该项，重复多选态下长按是切换', () {
      final controller = FoldersToolbarController();
      addTearDown(controller.dispose);
      controller.syncFolders(['/a', '/b']);

      controller.selectOnly('/b');
      expect(controller.selecting, isTrue);
      expect(controller.selected, {'/b'});

      controller.toggle('/a');
      expect(controller.selected, {'/a', '/b'});
    });
  });

  for (final glass in [true, false]) {
    testWidgets('文件夹页签多选按钮在顶栏且可点（玻璃=${glass ? '开' : '关'}）',
        (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final library = _Library([_folder('A'), _folder('B')]);
      addTearDown(library.dispose);
      await tester.pumpWidget(_host(library, glass: glass));
      await _pumpFrames(tester);
      await _openFoldersTab(tester);

      // 1) body 里那一行已不存在：它原本是报障的承载体
      //    （留在列表上方就会被透明顶栏吞掉点击）。
      expect(
        find.text('2 个文件夹'),
        findsNothing,
        reason: '计数行必须让位给顶栏按钮，不能再压在顶栏矩形里',
      );
      expect(find.byType(Checkbox), findsNothing);

      // 2) 点屏幕上的「多选」——**故意用不带作用域的 finder**，就是用户真手指
      //    点的那个位置。改造前这个位置落在 AppBar 的 Material 上，点击被吞、
      //    Checkbox 不会出现，下面的断言必失败。
      await tester.tap(find.byTooltip('多选'));
      await _pumpFrames(tester);
      expect(
        find.byType(Checkbox),
        findsNWidgets(2),
        reason: '点击必须真正进入多选态（Checkbox 是 body 内的状态见证，不经过 AppBar）',
      );
      expect(_inAppBar(find.text('已选 0 个')), findsOneWidget);

      // 3) 全选 → 移除：一路点通到确认框。
      await tester.tap(find.byTooltip('全选'));
      await _pumpFrames(tester);
      expect(_inAppBar(find.text('已选 2 个')), findsOneWidget);
      expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            .every((box) => box.value == true),
        isTrue,
      );

      await tester.tap(find.byTooltip('移除所选文件夹索引'));
      await _pumpFrames(tester);
      expect(find.text('移除 2 个文件夹？'), findsOneWidget);

      // 取消后仍留在多选态（与改造前同口径）。
      await tester.tap(find.text('取消'));
      await _pumpFrames(tester);
      expect(library.removedRequests, isEmpty);

      // 4) 退出多选回到常态。
      await tester.tap(find.byTooltip('退出多选'));
      await _pumpFrames(tester);
      expect(_inAppBar(find.byTooltip('多选')), findsOneWidget);
      expect(find.byType(Checkbox), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('玻璃关回落 Material 图标钮，玻璃开才出现 prism 玻璃',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final library = _Library([_folder('A')]);
    addTearDown(library.dispose);
    await tester.pumpWidget(_host(library, glass: false));
    await _pumpFrames(tester);
    await _openFoldersTab(tester);

    expect(_inAppBar(find.byType(AppIconButton)), findsOneWidget);
    expect(find.byType(prism.LiquidGlass), findsNothing);
    expect(tester.takeException(), isNull);

    // 运行中翻转开关：AppIconButton 内部订阅，能即时换型。
    kLiquidGlassEnabled.value = true;
    await _pumpFrames(tester);
    expect(find.byType(prism.LiquidGlass), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('门控：曲目页签不出现「多选」，无文件夹时也不出现',
      (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final library = _Library([_folder('A')]);
    addTearDown(library.dispose);
    await tester.pumpWidget(_host(library, glass: true));
    await _pumpFrames(tester);

    // 默认停在曲目页签：随机/定位/排序在，多选不在。
    expect(_inAppBar(find.byTooltip('多选')), findsNothing);
    expect(_inAppBar(find.byTooltip('随机播放')), findsOneWidget);

    // 没有文件夹时，文件夹页签同样不挂这组按钮。
    library.mutableFolders = [];
    library.notifyListeners();
    await _pumpFrames(tester);
    await _openFoldersTab(tester);
    expect(_inAppBar(find.byTooltip('多选')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('独立使用形态（showHeaderActions 默认 true）仍可用', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FoldersPage(folders: [_folder('A'), _folder('B')]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2 个文件夹'), findsOneWidget);
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 根因钉（不涉及生产代码，只钉「为什么不能把按钮留在 body 顶部」）：
  // `extendBodyBehindAppBar` 下 Scaffold 把 appBar 画在 body 之后，AppBar 的
  // `Material(type: canvas)` 默认吸收命中，整个顶栏矩形（含透明区）吃掉指针。
  // 这条用例证明该机制真实存在 —— 上一条「多选能点」的用例才有意义。
  testWidgets('对照：透明浮顶栏会吞掉 body 顶部按钮的点击', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            title: const Text('标题'),
          ),
          body: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              // 落在工具栏（kToolbarHeight）正下方一点点：仍在顶栏矩形内。
              padding: const EdgeInsets.only(top: 8, left: 8),
              child: TextButton(
                onPressed: () => taps++,
                child: const Text('body 顶部按钮'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // warnIfMissed: false —— 命中失败正是本用例要证明的现象（顶栏 Material 先接住）。
    await tester.tap(find.text('body 顶部按钮'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(
      taps,
      0,
      reason: '浮顶栏的 Material 吸收了这一次点击 —— 这正是报障的机制',
    );
  });
}
