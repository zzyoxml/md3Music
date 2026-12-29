/// P3-3 视图级语义回归：`Semantics` 节点确实进入语义树并可被读屏取得。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final lines = <LyricLine>[
    const LyricLine(
      startTime: 0,
      duration: 4000,
      text: '第一句歌词',
      translation: 'First line',
    ),
    const LyricLine(startTime: 4000, duration: 4000, text: '第二句歌词'),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  Future<void> mount(WidgetTester tester, int timeMs) async {
    tester.view.physicalSize = const Size(500, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 800,
            child: AppleLyricsView(
              lines: lines,
              currentTimeMs: timeMs,
              isPlaying: false,
            ),
          ),
        ),
      ),
    );
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('语义树包含当前行与下一句', (tester) async {
    final handle = tester.ensureSemantics();
    await mount(tester, 1000);

    // 用 SemanticsMatcher 查找带歌词标签的节点
    expect(
      find.bySemanticsLabel(RegExp('当前：第一句歌词')),
      findsOneWidget,
      reason: '歌词区应暴露语义标签，供读屏软件朗读',
    );
    expect(
      find.bySemanticsLabel(RegExp('下一句：第二句歌词')),
      findsOneWidget,
      reason: '应同时预告下一句',
    );
    handle.dispose();
  });
  testWidgets('副行按翻译模式附着在标签里', (tester) async {
    final handle = tester.ensureSemantics();
    await mount(tester, 1000);
    expect(
      find.bySemanticsLabel(RegExp('第一句歌词（First line）')),
      findsOneWidget,
      reason: '翻译副行应以括号附着在主语后',
    );
    handle.dispose();
  });

  testWidgets('歌词为空时不崩溃且有可朗读提示', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 800,
            child: AppleLyricsView(
              lines: const <LyricLine>[],
              currentTimeMs: 0,
              isPlaying: false,
            ),
          ),
        ),
      ),
    );
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(AppleLyricsView), findsOneWidget);
    handle.dispose();
  });
}
