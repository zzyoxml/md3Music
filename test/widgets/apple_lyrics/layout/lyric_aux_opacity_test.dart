import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 副行亮度可自定义（用户需求）的契约测试。
///
/// 核心约束：**默认必须与升级前完全一致**（跟随主行 = 主行 × 0.5），
/// 关闭跟随后才用副行自己的已播/未播亮度。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    addTearDown(() => LyricPreferences.instance.reset());
  });

  test('A1. 默认跟随主行：副行 alpha = 主行 × 0.5（与升级前一致）', () async {
    await LyricPreferences.instance.reset();
    final prefs = LyricPreferences.instance;
    expect(prefs.auxFollowsMain, isTrue);
    // 主行已播 1.0 → 副行 0.5
    expect(
      LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 1.0),
      closeTo(0.5, 1e-9),
    );
    // 主行未播 0.4 → 副行 0.2
    expect(
      LyricLayout.auxAlphaFor(isPlayed: false, mainAlpha: 0.4),
      closeTo(0.2, 1e-9),
    );
  });

  test('A2. 关闭跟随后：副行用自定义绝对值，不再随主行变', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxFollowsMain(false);
    await prefs.setAuxPlayedOpacity(0.8);
    await prefs.setAuxUnplayedOpacity(0.35);
    expect(prefs.auxFollowsMain, isFalse);

    // 主行传任何值都不影响副行
    expect(
      LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 1.0),
      closeTo(0.8, 1e-9),
    );
    expect(
      LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 0.1),
      closeTo(0.8, 1e-9),
    );
    expect(
      LyricLayout.auxAlphaFor(isPlayed: false, mainAlpha: 0.4),
      closeTo(0.35, 1e-9),
    );
  });

  test('A3. 已播与未播可分别设置（互不影响）', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxFollowsMain(false);
    await prefs.setAuxPlayedOpacity(0.9);
    await prefs.setAuxUnplayedOpacity(0.1);
    expect(
      LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 0.5),
      closeTo(0.9, 1e-9),
    );
    expect(
      LyricLayout.auxAlphaFor(isPlayed: false, mainAlpha: 0.5),
      closeTo(0.1, 1e-9),
    );
  });

  test('A4. 重新开启跟随：立刻回到主行 × 0.5（自定义值被保留但忽略）', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxFollowsMain(false);
    await prefs.setAuxPlayedOpacity(0.9);
    await prefs.setAuxFollowsMain(true);
    expect(
      LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 1.0),
      closeTo(0.5, 1e-9),
    );
    // 自定义值仍被保留，供再次关闭时恢复
    expect(prefs.auxPlayedOpacity, closeTo(0.9, 1e-9));
  });

  test('A5. 取值被钳到合法区间', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxPlayedOpacity(5.0);
    expect(prefs.auxPlayedOpacity, lessThanOrEqualTo(1.0));
    await prefs.setAuxPlayedOpacity(-3.0);
    expect(prefs.auxPlayedOpacity, greaterThanOrEqualTo(0.0));
    await prefs.setAuxUnplayedOpacity(9.0);
    expect(prefs.auxUnplayedOpacity, lessThanOrEqualTo(1.0));
  });

  test('A6. 副行亮度为 0 时 alpha 为 0（可完全隐藏）', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxFollowsMain(false);
    await prefs.setAuxPlayedOpacity(0);
    await prefs.setAuxUnplayedOpacity(0);
    expect(LyricLayout.auxAlphaFor(isPlayed: true, mainAlpha: 1.0), 0);
    expect(LyricLayout.auxAlphaFor(isPlayed: false, mainAlpha: 1.0), 0);
  });

  test('A7. reset 恢复默认（跟随主行）', () async {
    final prefs = LyricPreferences.instance;
    await prefs.setAuxFollowsMain(false);
    await prefs.setAuxPlayedOpacity(0.9);
    await prefs.reset();
    expect(prefs.auxFollowsMain, isTrue);
    expect(
      prefs.auxPlayedOpacity,
      closeTo(LyricPreferences.defaultAuxPlayedOpacity, 1e-9),
    );
    expect(
      prefs.auxUnplayedOpacity,
      closeTo(LyricPreferences.defaultAuxUnplayedOpacity, 1e-9),
    );
  });

  test('A8. 默认值口径：已播 0.5 / 未播 0.2（= 主行默认 × 0.5）', () {
    expect(LyricPreferences.defaultAuxPlayedOpacity, closeTo(0.5, 1e-9));
    expect(LyricPreferences.defaultAuxUnplayedOpacity, closeTo(0.2, 1e-9));
    // 与主行默认值的 0.5 倍一致，保证升级后观感不变
    expect(
      LyricPreferences.defaultAuxPlayedOpacity,
      closeTo(LyricPreferences.defaultPlayedOpacity * 0.5, 1e-9),
    );
    expect(
      LyricPreferences.defaultAuxUnplayedOpacity,
      closeTo(LyricPreferences.defaultUnplayedOpacity * 0.5, 1e-9),
    );
  });
}
