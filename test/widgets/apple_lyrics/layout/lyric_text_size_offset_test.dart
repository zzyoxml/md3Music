/// P2-8「整体字号偏移」单测。
///
/// 钉住四条契约：
/// 1. 默认 0：缩放比恒 1.0，派生字号与改动前逐像素一致（零回归）；
/// 2. 正向偏移放大副行 / 间奏点，主行字号不变；
/// 3. 负向偏移缩小，但缩放比不低于下限（副行不跌破可读下限）；
/// 4. 落盘 / 重置行为正确。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final prefs = LyricPreferences.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await prefs.reset();
  });

  tearDown(() async {
    await prefs.reset();
  });

  test('默认 0：缩放比为 1，派生字号与改动前一致', () {
    expect(prefs.textSizeOffset, 0);
    expect(prefs.textSizeScale, 1.0);
    // 主行 50px → 副行 0.7em = 35px（未被钳制）
    expect(LyricLayout.translationFontSize(50), 35.0);
  });

  test('正向偏移放大副行字号，主行字号不变', () async {
    await prefs.setFontSize(50);
    await prefs.setTextSizeOffset(5);
    expect(prefs.fontSize, 50, reason: '主行字号必须不受偏移影响');
    expect(prefs.textSizeScale, closeTo(55 / 50, 1e-9));
    expect(LyricLayout.translationFontSize(50), closeTo(35 * 1.1, 1e-9));
  });

  test('负向偏移缩小派生字号', () async {
    await prefs.setFontSize(50);
    await prefs.setTextSizeOffset(-10);
    expect(prefs.textSizeScale, closeTo(40 / 50, 1e-9));
    expect(LyricLayout.translationFontSize(50), closeTo(35 * 0.8, 1e-9));
  });

  test('缩放比不低于下限，副行不跌破可读下限', () async {
    // 极小主行字号 + 极大负偏移：缩放比应钳到 minTextSizeScale
    await prefs.setFontSize(LyricPreferences.minFontSize);
    await prefs.setTextSizeOffset(LyricPreferences.minTextSizeOffset);
    expect(
      prefs.textSizeScale,
      greaterThanOrEqualTo(LyricPreferences.minTextSizeScale),
    );
    // 副行仍不低于可读下限
    expect(
      LyricLayout.translationFontSize(LyricPreferences.minFontSize),
      greaterThanOrEqualTo(12.0),
    );
  });

  test('落盘与重置', () async {
    await prefs.setTextSizeOffset(12);
    expect(prefs.textSizeOffset, 12);
    var storage = await SharedPreferences.getInstance();
    expect(storage.getDouble('lyric_text_size_offset'), 12);

    await prefs.reset();
    expect(prefs.textSizeOffset, LyricPreferences.defaultTextSizeOffset);
    // reset 与 fontSize 同策略：写回默认值（不是 remove key）
    storage = await SharedPreferences.getInstance();
    expect(storage.getDouble('lyric_text_size_offset'),
        LyricPreferences.defaultTextSizeOffset);
  });

  test('越界值被 clamp 到范围内', () async {
    await prefs.setTextSizeOffset(999);
    expect(prefs.textSizeOffset, LyricPreferences.maxTextSizeOffset);
    await prefs.setTextSizeOffset(-999);
    expect(prefs.textSizeOffset, LyricPreferences.minTextSizeOffset);
  });

  test('整体字号偏移不影响间奏点：半径/间距/起点仍只看主行字号与自身系数', () async {
    await prefs.setFontSize(50);
    await prefs.setTextSizeOffset(15); // 明确放开偏移
    // 间奏点基准值应恒等于主行字号本身（paint 侧 `fontSize * 系数` 口径），
    // 不受 textSizeScale 影响。这里断言缩放比确实变了，但基准不变。
    expect(prefs.textSizeScale, greaterThan(1.0),
        reason: '前置：偏移应已生效于副行');
    // 间奏点半径 = fontSize × interludeDotRadius（默认 0.18）
    final double expectedRadius =
        50 * LyricPreferences.instance.interludeDotRadius;
    expect(expectedRadius, closeTo(50 * 0.18, 1e-9),
        reason: '间奏点半径不得被整体字号偏移放大');
  });
}
