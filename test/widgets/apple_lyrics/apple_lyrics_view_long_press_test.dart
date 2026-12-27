import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/apple_lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:kupod_musicdisk/widgets/lyric_text_selection_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<List<int>> pump(WidgetTester tester, {bool doubleTap = false}) async {
    SharedPreferences.setMockInitialValues({});
    final seeks = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 400,
              height: 600,
              child: AppleLyricsView(
                lines: [
                  for (var i = 0; i < 12; i++)
                    LyricLine(
                      startTime: i * 1000,
                      duration: 1000,
                      text: '第${i + 1}行歌词',
                    ),
                ],
                currentTimeMs: 0,
                doubleTapToJump: doubleTap,
                onSeek: seeks.add,
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    return seeks;
  }

  // 目前這一行固定落在視口 35% 高度。
  const firstLine = Offset(400, 210);

  testWidgets('長按歌詞開啟選取面板並選好該行，不跳句', (tester) async {
    final seeks = await pump(tester);
    await tester.longPressAt(firstLine);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(seeks, isEmpty);
    expect(find.byType(LyricTextSelectionView), findsOneWidget);
    final value = tester
        .state<EditableTextState>(find.byType(EditableText))
        .textEditingValue;
    expect(value.selection.textInside(value.text), '第1行歌词');
    expect(value.text, contains('第12行歌词'));
    expect(find.text('复制'), findsOneWidget);
  });

  testWidgets('點一下仍會跳到那一句', (tester) async {
    final seeks = await pump(tester);
    await tester.tapAt(firstLine);
    await tester.pump(const Duration(milliseconds: 400));
    expect(seeks, [0]);
  });

  testWidgets('雙擊跳轉開啟時：單擊不跳，雙擊才跳', (tester) async {
    final seeks = await pump(tester, doubleTap: true);
    await tester.tapAt(firstLine);
    await tester.pump(const Duration(milliseconds: 400));
    expect(seeks, isEmpty);
    await tester.tapAt(firstLine);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(firstLine);
    await tester.pump(const Duration(milliseconds: 400));
    expect(seeks, [0]);
  });
}
