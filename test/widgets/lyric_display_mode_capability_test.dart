import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/md3_lyric_preferences.dart';

/// 副行（翻译 / 罗马音）按钮的「随歌曲能力自动切换」契约。
///
/// 两条播放页（AM / MD3）共用同一套口径，故两张偏好各测一遍：
/// 1. 两者都有 → 默认翻译；
/// 2. 只有罗马音 → 罗马音；
/// 3. 只有翻译 / 都没有 → 翻译；
/// 4. 开关开着时自动切到有数据源的那一个，且不改开关态；
/// 5. 开关关着时保持关闭，模式回落默认翻译（打开开关时再由按钮按能力校正）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AM LyricPreferences 按歌曲能力校正副行模式', () {
    late LyricPreferences prefs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = LyricPreferences.instance;
      await prefs.reset();
    });

    test('解析口径：都有→翻译；只有罗马音→罗马音；只有翻译/都没有→翻译', () {
      expect(
        prefs.resolveDisplayMode(hasTranslation: true, hasRoma: true),
        LyricDisplayMode.translation,
      );
      expect(
        prefs.resolveDisplayMode(hasTranslation: false, hasRoma: true),
        LyricDisplayMode.roma,
      );
      expect(
        prefs.resolveDisplayMode(hasTranslation: true, hasRoma: false),
        LyricDisplayMode.translation,
      );
      expect(
        prefs.resolveDisplayMode(hasTranslation: false, hasRoma: false),
        LyricDisplayMode.translation,
      );
    });

    test('开关开着：只有罗马音的歌自动切到罗马音，不改开关态', () async {
      await prefs.setShowTranslation(true);
      await prefs.setDisplayMode(LyricDisplayMode.translation);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: false,
        hasRoma: true,
      );

      expect(prefs.displayMode, LyricDisplayMode.roma);
      expect(prefs.showTranslation, isTrue);
    });

    test('开关开着：翻译、罗马音都有时回落默认翻译（覆盖上一首的罗马音）', () async {
      await prefs.setShowTranslation(true);
      await prefs.setDisplayMode(LyricDisplayMode.roma);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: true,
        hasRoma: true,
      );

      expect(prefs.displayMode, LyricDisplayMode.translation);
      expect(prefs.showTranslation, isTrue);
    });

    test('开关关着：只有音译时保持音译，不改成不存在的翻译', () async {
      await prefs.setShowTranslation(false);
      await prefs.setDisplayMode(LyricDisplayMode.roma);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: false,
        hasRoma: true,
      );

      expect(prefs.showTranslation, isFalse);
      expect(prefs.displayMode, LyricDisplayMode.roma);
    });

    test('开关关着：两者都有时保持关闭，模式默认翻译', () async {
      await prefs.setShowTranslation(false);
      await prefs.setDisplayMode(LyricDisplayMode.roma);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: true,
        hasRoma: true,
      );

      expect(prefs.showTranslation, isFalse);
      expect(prefs.displayMode, LyricDisplayMode.translation);
    });
  });

  group('MD3 Md3LyricPreferences 按歌曲能力校正副行模式', () {
    late Md3LyricPreferences prefs;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = Md3LyricPreferences.instance;
      await prefs.reset();
    });

    test('解析口径与 AM 一致', () {
      expect(
        prefs.resolveDisplayMode(hasTranslation: true, hasRoma: true),
        Md3LyricDisplayMode.translation,
      );
      expect(
        prefs.resolveDisplayMode(hasTranslation: false, hasRoma: true),
        Md3LyricDisplayMode.roma,
      );
      expect(
        prefs.resolveDisplayMode(hasTranslation: false, hasRoma: false),
        Md3LyricDisplayMode.translation,
      );
    });

    test('开关开着：只有罗马音的歌自动切到罗马音，不改开关态', () async {
      await prefs.setShowAuxiliary(true);
      await prefs.setDisplayMode(Md3LyricDisplayMode.translation);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: false,
        hasRoma: true,
      );

      expect(prefs.displayMode, Md3LyricDisplayMode.roma);
      expect(prefs.showAuxiliary, isTrue);
    });

    test('开关关着：只有音译时保持音译，不改成不存在的翻译', () async {
      await prefs.setShowAuxiliary(false);
      await prefs.setDisplayMode(Md3LyricDisplayMode.roma);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: false,
        hasRoma: true,
      );

      expect(prefs.showAuxiliary, isFalse);
      expect(prefs.displayMode, Md3LyricDisplayMode.roma);
    });

    test('开关关着：两者都有时保持关闭，模式默认翻译', () async {
      await prefs.setShowAuxiliary(false);
      await prefs.setDisplayMode(Md3LyricDisplayMode.roma);

      await prefs.syncDisplayModeToCapability(
        hasTranslation: true,
        hasRoma: true,
      );

      expect(prefs.showAuxiliary, isFalse);
      expect(prefs.displayMode, Md3LyricDisplayMode.translation);
    });
  });
}
