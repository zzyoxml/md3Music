import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/lyrics_view.dart';
import 'package:kupod_musicdisk/widgets/lyric_text_selection_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

EditableTextState _editable(WidgetTester tester) =>
    tester.state<EditableTextState>(find.byType(EditableText));

String _selected(WidgetTester tester) {
  final value = _editable(tester).textEditingValue;
  return value.selection.textInside(value.text);
}

void main() {
  Future<void> open(
    WidgetTester tester,
    List<SelectableLyricLine> lines,
    int index,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showLyricTextSelectionSheet(
                context,
                lines: lines,
                index: index,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  testWidgets('选中被长按的行，复制写入剪贴板；空行略过、副行接在正文后', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await open(tester, const [
      (text: 'first', aux: '第一'),
      (text: ' ', aux: null),
      (text: 'second', aux: '第二'),
    ], 2);
    expect(_editable(tester).textEditingValue.text, 'first\n第一\nsecond\n第二');
    expect(_selected(tester), 'second');
    expect(find.text('全选'), findsOneWidget);
    expect(find.text('粘贴'), findsNothing);
    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied, 'second');
  });

  testWidgets('长按靠后的行会滚到该行', (tester) async {
    await open(tester, [
      for (var i = 0; i < 80; i++) (text: 'line $i', aux: null),
    ], 60);
    expect(_selected(tester), 'line 60');
    final editable = _editable(tester);
    final selection = editable.textEditingValue.selection;
    final top = editable.renderEditable
        .localToGlobal(
          editable.renderEditable.getLocalRectForCaret(selection.base).topLeft,
        )
        .dy;
    final sheet = tester.getRect(find.byType(LyricTextSelectionView));
    expect(top, inInclusiveRange(sheet.top, sheet.bottom - 20));
  });

  testWidgets('M3E 歌词页长按打开面板，不跳句', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final seeks = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LyricsView(
            lyrics: '[00:01.00]hello\n[00:05.00]world\n[00:09.00]again',
            position: Duration.zero,
            onSeek: seeks.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.longPress(find.text('world').first);
    await tester.pumpAndSettle();
    expect(seeks, isEmpty);
    expect(_selected(tester), 'world');
  });
}
