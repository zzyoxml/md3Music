// 年度回顾页 TV 焦点/翻页契约测试。
//
// 参考库风格的全屏故事页：
//   - 进入页面 autofocus 落在故事区（整页单停点），无焦点死区；
//   - 左右键翻页、OK 下一页（裸 Focus.onKeyEvent）；
//   - 新 UI 不再有顶部时段/年份胶囊，页面在元素树中不引入额外 TV 停点。
//
// kTvBuild 是编译期常量（普通 flutter test 里恒 false），两组用例用 skip 互斥
// （同 test/core/remote/tv_card_focus_test.dart 先例），TV 契约需单跑：
//   flutter test test/modules/user/listen_wrapped_page_tv_test.dart \
//     --dart-define=MD3_TV=true

import 'dart:io';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:md3music/core/build_flags.dart';
import 'package:md3music/data/db/listen_stats_db.dart';
import 'package:md3music/modules/user/listen_wrapped_page.dart';
import 'package:md3music/modules/user/listening_rewind/listening_rewind_artwork.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';

import '../../test_helpers/fake_secure_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tmpDir;
  late String dbPath;
  late ListenStatsDb db;
  late ListeningRewindArtworkResolver artworkResolver;

  final now = DateTime.now();
  final year = now.year;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final client = KugouApiClient();
    await client.clearCookies();
    tmpDir = await Directory.systemTemp.createTemp('wrapped_page_tv_test');
    dbPath = '${tmpDir.path}${Platform.pathSeparator}listen_stats.db';
    db = ListenStatsDb(dbPath: dbPath);
    artworkResolver = ListeningRewindArtworkResolver(
      historyLoader: () async => const [],
      onlineEnabled: () => false,
    );
  });

  tearDown(() async {
    await db.close();
    uninstallFakeSecureStorage();
    try {
      await tmpDir.delete(recursive: true);
    } catch (_) {
      // 清理失败不影响测试结论
    }
  });

  Future<void> seedCurrentYear() async {
    await db.insertRecord(
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      playedMs: 600000,
      playedAt: DateTime(year, 1, 2, 12).millisecondsSinceEpoch,
      valid: true,
    );
    await db.insertRecord(
      title: '稻香',
      artist: '周杰伦',
      album: '魔杰座',
      playedMs: 600000,
      playedAt: DateTime(year, 2, 3, 12).millisecondsSinceEpoch,
      valid: true,
    );
  }

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int maxLoops = 60,
  }) async {
    var loops = 0;
    while (loops < maxLoops) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      loops++;
    }
    fail('等待超时：未出现 $finder');
  }

  Future<void> pumpWidgetPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: Dpad.wrap(theme: const DpadThemeData()),
        home: ListenWrappedPage(db: db, artworkResolver: artworkResolver),
      ),
    );
    await tester.pump();
  }

  bool focusIsStory() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context is! Element) return false;
    final widget = context.widget;
    return widget is Focus && widget.autofocus && widget.onKeyEvent != null;
  }

  double? currentPage(WidgetTester tester) {
    final pageView = tester.widget<PageView>(find.byType(PageView));
    return pageView.controller?.page;
  }

  Future<void> pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }

  group('非 TV 构建（普通 flutter test）', () {
    testWidgets('裸 Focus 不含 TV 停点，桌面键盘左右键翻页', (tester) async {
      await tester.runAsync(seedCurrentYear);
      await pumpWidgetPage(tester);
      await pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('rewind_slide_intro')),
      );

      // kTvBuild 为 const false：TV 停点/区域不得进入元素树
      expect(find.byType(DpadFocusable), findsNothing);
      expect(find.byType(DpadRegion), findsNothing);

      await pressKey(tester, LogicalKeyboardKey.arrowRight);
      expect(currentPage(tester), closeTo(1, 0.001));
      expect(find.text('你收听了'), findsOneWidget);

      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
      expect(currentPage(tester), closeTo(0, 0.001));

      // 左边界：夹取不回绕（线性叙事，非轮播）
      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
      expect(currentPage(tester), closeTo(0, 0.001));
    }, skip: kTvBuild);
  });

  group('TV 构建（MD3_TV=true）', () {
    testWidgets('autofocus 落故事区（无焦点死区），左右键翻页', (tester) async {
      await tester.runAsync(seedCurrentYear);
      await pumpWidgetPage(tester);
      await pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('rewind_slide_intro')),
      );

      expect(focusIsStory(), isTrue, reason: '进入页面后必须有焦点落点（无死区）');

      await pressKey(tester, LogicalKeyboardKey.arrowRight);
      expect(currentPage(tester), closeTo(1, 0.001));
      expect(find.text('你收听了'), findsOneWidget);

      await pressKey(tester, LogicalKeyboardKey.arrowLeft);
      expect(currentPage(tester), closeTo(0, 0.001));
    });

    testWidgets('OK 键翻到下一页', (tester) async {
      await tester.runAsync(seedCurrentYear);
      await pumpWidgetPage(tester);
      await pumpUntil(
        tester,
        find.byKey(const ValueKey<String>('rewind_slide_intro')),
      );

      await pressKey(tester, LogicalKeyboardKey.select);
      expect(currentPage(tester), closeTo(1, 0.001));
      expect(find.text('你收听了'), findsOneWidget);
    });
  }, skip: !kTvBuild);
}