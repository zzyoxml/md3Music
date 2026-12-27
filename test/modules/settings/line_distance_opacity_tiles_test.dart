import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/a11y/semantic_slider.dart';
import 'package:kupod_musicdisk/modules/settings/line_distance_opacity_tiles.dart';
import 'package:kupod_musicdisk/modules/settings/settings_search_index.g.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「歌词效果」页的按行距渐隐设置。
void main() {
  final prefs = LyricPreferences.instance;
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await prefs.reset();
  });
  tearDown(() => prefs.reset());

  Future<void> pumpTiles(WidgetTester tester) => tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: LineDistanceOpacityTiles()),
      ),
    ),
  );
  SemanticSlider slider(WidgetTester tester, String label) => tester.widget(
    find.byWidgetPredicate((w) => w is SemanticSlider && w.label == label),
  );

  testWidgets('默认开启，关闭后两条滑块收起', (tester) async {
    await pumpTiles(tester);
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    await tester.tap(find.text('按行距渐隐歌词'));
    await tester.pumpAndSettle();
    expect(prefs.useLineDistanceOpacity, isFalse);
    expect(find.text('距离衰减系数'), findsNothing);
    expect(find.text('远端透明度下限'), findsNothing);
  });

  testWidgets('拖动只更新显示，松手才写入', (tester) async {
    await pumpTiles(tester);
    slider(tester, '距离衰减系数').onChanged!(0.6);
    await tester.pump();
    expect(find.text('60%'), findsOneWidget);
    expect(prefs.lineDistanceOpacityStep, 0.8);
    slider(tester, '距离衰减系数').onChangeEnd!(0.6);
    slider(tester, '远端透明度下限').onChangeEnd!(0.1);
    await tester.pumpAndSettle();
    expect(prefs.lineDistanceOpacityStep, 0.6);
    expect(prefs.lineDistanceOpacityFloor, 0.1);
    expect(find.text('10%'), findsOneWidget);
  });

  test('可在设置搜索中找到，位于「歌词效果」', () {
    final entry = kSettingsSearchIndex.firstWhere(
      (e) => e.label == '按行距渐隐歌词',
    );
    expect(entry.category, '播放页样式');
    expect(entry.subpage, '歌词效果');
  });
}
