import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/modules/settings/settings_search_index.g.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_aux_animation.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';

/// 翻译副行动画模式（日历翻转 / 逐字罗马同款渐显展开）的纯逻辑与持久化契约。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() async {
    await LyricPreferences.instance.reset();
  });

  group('LyricAuxAnim 解析与文案', () {
    test('未知 / 空值回退日历翻转', () {
      expect(auxAnimFromName(null), LyricAuxAnim.flip);
      expect(auxAnimFromName(''), LyricAuxAnim.flip);
      expect(auxAnimFromName('bogus'), LyricAuxAnim.flip);
      expect(auxAnimFromName('Flip'), LyricAuxAnim.flip);
      expect(auxAnimFromName('flip'), LyricAuxAnim.flip);
      expect(auxAnimFromName('reveal'), LyricAuxAnim.reveal);
    });

    test('下拉标签稳定且覆盖两种模式', () {
      expect(auxAnimLabel(LyricAuxAnim.flip), '日历翻转');
      expect(auxAnimLabel(LyricAuxAnim.reveal), '逐字罗马同款');
      for (final anim in LyricAuxAnim.values) {
        expect(auxAnimLabel(anim).isNotEmpty, isTrue, reason: 'anim=$anim');
      }
    });
  });

  group('逐字罗马同款时长公式', () {
    test('基准 400ms：入场 200ms、出场 400ms', () {
      expect(auxRevealEnterDurationMs(400), 200);
      expect(auxRevealExitDurationMs(400), 400);
    });

    test('长基准钳制到上限 500ms / 600ms', () {
      expect(auxRevealEnterDurationMs(1000), 500);
      expect(auxRevealExitDurationMs(1000), 600);
      expect(auxRevealEnterDurationMs(5000), 500);
      expect(auxRevealExitDurationMs(5000), 600);
    });

    test('短基准钳制到下限 40ms', () {
      expect(auxRevealEnterDurationMs(60), 40);
      expect(auxRevealExitDurationMs(10), 40);
      expect(auxRevealEnterDurationMs(0), 40);
    });
  });

  group('LyricPreferences 持久化', () {
    test('默认日历翻转；写入逐字罗马同款后落盘可还原', () async {
      final prefs = LyricPreferences.instance;
      expect(prefs.auxAnim, LyricAuxAnim.flip);

      await prefs.setAuxAnim(LyricAuxAnim.reveal);
      expect(prefs.auxAnim, LyricAuxAnim.reveal);

      final stored = await SharedPreferences.getInstance();
      expect(stored.getString('lyric_aux_anim'), 'reveal');
      expect(
        auxAnimFromName(stored.getString('lyric_aux_anim')),
        LyricAuxAnim.reveal,
      );

      await prefs.setAuxAnim(LyricAuxAnim.flip);
      expect(prefs.auxAnim, LyricAuxAnim.flip);
      expect(stored.getString('lyric_aux_anim'), 'flip');
    });

    test('load 读取已持久化值，reset 回默认并清除键', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'lyric_aux_anim': 'reveal',
      });
      final prefs = LyricPreferences.instance;
      await prefs.load();
      expect(prefs.auxAnim, LyricAuxAnim.reveal);

      await prefs.reset();
      expect(prefs.auxAnim, LyricAuxAnim.flip);
      final stored = await SharedPreferences.getInstance();
      expect(stored.containsKey('lyric_aux_anim'), isFalse);
    });
  });

  test('搜索索引收录翻译副行动画及同义别名', () {
    final entry = kSettingsSearchIndex.firstWhere(
      (e) => e.label == '翻译副行动画',
    );
    expect(entry.category, '歌词');
    expect(entry.aliases, contains('副行'));
    expect(entry.aliases, contains('翻译'));
    expect(entry.aliases, contains('翻转'));
    expect(entry.aliases, contains('罗马音'));
    expect(entry.aliases, contains('渐显'));
    expect(entry.aliases, contains('出入场'));
  });
}