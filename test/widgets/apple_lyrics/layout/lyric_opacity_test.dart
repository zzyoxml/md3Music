import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/line_renderer.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/renderers/word_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 已播 / 未播歌词透明度：公式零回归、渲染接线、缓存失效、模糊层系数、预设。
///
/// 默认值 1.0 / 0.4 代入新公式必须逐点等于原
/// `factor*0.8+0.2` / `factor*0.2+0.2`，这是升级后观感不变的验收点。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final prefs = LyricPreferences.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await prefs.reset();
  });

  group('默认值零视觉回归', () {
    test('alpha 公式逐点等于原公式', () {
      for (final f in <double>[0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(LyricLayout.brightAlphaFor(f), closeTo(f * 0.8 + 0.2, 1e-9));
        expect(LyricLayout.darkAlphaFor(f), closeTo(f * 0.2 + 0.2, 1e-9));
      }
      expect(LyricLayout.alphaBase, closeTo(0.2, 1e-9));
      expect(LyricLayout.brightAlphaFor(1.0), closeTo(1.0, 1e-9));
      expect(LyricLayout.darkAlphaFor(0.0), closeTo(0.2, 1e-9));
    });

    test('WordRenderer 两 getter 默认值下等于原式', () {
      final renderer = WordRenderer();
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(renderer.factor, closeTo(1.0, 1e-9));
      expect(renderer.dynamicBrightAlpha, closeTo(1.0, 1e-9));
      expect(renderer.dynamicDarkAlpha, closeTo(0.4, 1e-9));
      renderer.setLineState(isActive: false, scale: LyricLayout.inactiveScale);
      expect(renderer.dynamicBrightAlpha, closeTo(0.2, 1e-9));
      expect(renderer.dynamicDarkAlpha, closeTo(0.2, 1e-9));
    });

    test('LineRenderer 默认初值 / target 保持 0.2 与 1.0', () {
      final renderer = LineRenderer();
      expect(renderer.currentAlpha, closeTo(0.2, 1e-9));
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(renderer.targetAlpha, closeTo(1.0, 1e-9));
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));
    });
  });

  group('当前行未播字与未播行同色', () {
    test('默认偏好：字内渐变未播端 == 未播行 SOLID alpha（0.2）', () {
      final WordRenderer active = WordRenderer();
      active.setLineState(isActive: true, scale: LyricLayout.activeScale);
      final LineRenderer below = LineRenderer();
      below.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      expect(active.sweepDarkAlpha, closeTo(0.2, 1e-9));
      expect(active.sweepDarkAlpha, closeTo(below.targetAlpha, 1e-9),
          reason: '当前行"还没唱到的部分"必须与下方未播歌词同色；'
              '旧实现随 factor 放大到 unplayedOpacity(0.4)，切到当前行时'
              '整行未唱部分会突然亮半档（用户 2026-11-13 反馈）');
      // 已播端仍走亮档
      expect(active.dynamicBrightAlpha, closeTo(1.0, 1e-9));
    });

    test('自定义未播透明度：两者同步跟随（base = U × 0.5）', () async {
      await prefs.setUnplayedOpacity(0.2);
      final WordRenderer active = WordRenderer();
      active.setLineState(isActive: true, scale: LyricLayout.activeScale);
      final LineRenderer below = LineRenderer();
      below.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      expect(active.sweepDarkAlpha, closeTo(0.1, 1e-9));
      expect(active.sweepDarkAlpha, closeTo(below.targetAlpha, 1e-9));
    });
  });

  group('非默认值生效', () {
    test('WordRenderer 亮/暗档跟随偏好且保留 factor 线性联动', () async {
      await prefs.setPlayedOpacity(0.5);
      await prefs.setUnplayedOpacity(0.2);
      final renderer = WordRenderer();
      renderer.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(renderer.dynamicBrightAlpha, closeTo(0.5, 1e-9));
      expect(renderer.dynamicDarkAlpha, closeTo(0.2, 1e-9));
      renderer.setLineState(isActive: false, scale: LyricLayout.inactiveScale);
      expect(renderer.dynamicBrightAlpha, closeTo(0.1, 1e-9));
      expect(renderer.dynamicDarkAlpha, closeTo(0.1, 1e-9));

      final mid = (LyricLayout.inactiveScale + LyricLayout.activeScale) / 2;
      renderer.setLineState(isActive: true, scale: mid);
      expect(renderer.factor, closeTo(0.5, 1e-9));
      expect(renderer.dynamicBrightAlpha,
          closeTo(LyricLayout.brightAlphaFor(0.5), 1e-9));
      expect(renderer.dynamicDarkAlpha,
          closeTo(LyricLayout.darkAlphaFor(0.5), 1e-9));
    });

    test('LineRenderer 稳态下偏好变化不被输入缓存早退吞掉', () async {
      final renderer = LineRenderer();
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(0.2, 1e-9));

      await prefs.setUnplayedOpacity(0.8);
      // 5 个原始输入完全不变，仅偏好变化：必须重算 targetAlpha。
      // 变异验证：删掉 setLineState 早退判断里的两条偏好比较，此断言必须失败。
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
      );
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.currentAlpha, closeTo(0.4, 1e-9),
          reason: 'base = 0.8 * 0.5，偏好变化必须穿透输入缓存');
    });
  });

  group('边界', () {
    test('inactiveScale == activeScale 时 factor 退化为 1，无 NaN', () async {
      await prefs.setInactiveScale(
          LyricPreferences.maxInactiveScaleForCurrentPlatform);
      expect(LyricLayout.factorFor(LyricLayout.activeScale), 1.0);
      final line = LineRenderer();
      line.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(line.targetAlpha.isNaN, isFalse);
      final word = WordRenderer();
      word.setLineState(isActive: true, scale: LyricLayout.activeScale);
      expect(word.dynamicBrightAlpha.isNaN, isFalse);
    });

    test('U=0 时暗态完全隐藏；P<U 时不做 clamp', () async {
      await prefs.setUnplayedOpacity(0.0);
      await prefs.setPlayedOpacity(0.1);
      expect(LyricLayout.darkAlphaFor(1.0), closeTo(0.0, 1e-9));
      expect(LyricLayout.brightAlphaFor(1.0), closeTo(0.1, 1e-9));
    });
  });

  group('高斯模糊层系数', () {
    test('模糊层有效 alpha == 同行清晰层 alpha（默认偏好）', () {
      // 上方已播行：目标 = aboveLineAlpha = playedOpacity × 0.5 = 0.5
      expect(
        LyricLayout.blurOpacityScaleFor(isAbove: true) *
            LyricLayout.blurBakedAlpha,
        closeTo(LyricLayout.aboveLineAlpha, 1e-9),
      );
      // 下方未播行：目标 = alphaBase = unplayedOpacity × 0.5 = 0.2
      // （旧口径按 U/0.4 缩放 → 有效 0.5，比清晰层亮 2.5 倍，模糊层发白）
      expect(
        LyricLayout.blurOpacityScaleFor(isAbove: false) *
            LyricLayout.blurBakedAlpha,
        closeTo(LyricLayout.alphaBase, 1e-9),
      );
      expect(LyricLayout.blurOpacityScaleFor(isAbove: true), 1.0);
      expect(LyricLayout.blurOpacityScaleFor(isAbove: false), closeTo(0.4, 1e-9));
    });

    test('跟随偏好：U=0 全隐藏，U=1 到顶不叠加', () async {
      await prefs.setPlayedOpacity(0.0);
      await prefs.setUnplayedOpacity(0.0);
      expect(LyricLayout.blurOpacityScaleFor(isAbove: true), 0.0);
      expect(LyricLayout.blurOpacityScaleFor(isAbove: false), 0.0);
      await prefs.setUnplayedOpacity(1.0);
      expect(LyricLayout.blurOpacityScaleFor(isAbove: false), 1.0,
          reason: '目标 α = 0.5 = 烘焙 α，系数到顶；再调高由清晰层生效，'
              '模糊层不叠加（Opacity 上限 1.0）');
      expect(
        LyricLayout.blurOpacityScaleFor(isAbove: false) *
            LyricLayout.blurBakedAlpha,
        closeTo(LyricLayout.alphaBase, 1e-9),
        reason: '系数 × 烘焙 alpha 必须始终等于 alphaBase（含钳到 1.0 的区间）',
      );
    });
  });

  group('预设 20 项', () {
    test('导出 / 导入包含两项，且缺失键保持当前值', () async {
      expect(LyricPreferences.animationValueKeys, hasLength(20));
      final values = prefs.exportAnimationValues();
      expect(values.keys.toSet(), LyricPreferences.animationValueKeys.toSet());
      expect(values['playedOpacity'], 1.0);
      expect(values['unplayedOpacity'], 0.4);

      await prefs.applyAnimationValues(<String, Object?>{
        'playedOpacity': 0.25,
        'unplayedOpacity': 0.75,
      });
      expect(prefs.playedOpacity, 0.25);
      expect(prefs.unplayedOpacity, 0.75);

      await prefs.applyAnimationValues(<String, Object?>{
        'alignPosition': 0.4,
      });
      expect(prefs.playedOpacity, 0.25);
      expect(prefs.unplayedOpacity, 0.75);
      expect(
        LyricPreferences.sanitizeAnimationValues(<String, Object?>{
          'playedOpacity': 'x',
          'unplayedOpacity': 'y',
        }),
        isEmpty,
      );
    });

    test('按行距渐隐三参数不进入 20 键动画预设', () {
      final values = prefs.exportAnimationValues();
      expect(values.keys.toSet(), LyricPreferences.animationValueKeys.toSet());
      expect(values.containsKey('useLineDistanceOpacity'), isFalse);
      expect(values.containsKey('lineDistanceOpacityStep'), isFalse);
      expect(values.containsKey('lineDistanceOpacityFloor'), isFalse);
      expect(LyricPreferences.animationValueKeys, isNot(contains('lineDistanceOpacityStep')));
    });
  });

  group('按行距渐隐', () {
    test('默认值与范围：开关开 / 80% / 25%', () {
      expect(prefs.useLineDistanceOpacity, isTrue);
      expect(prefs.lineDistanceOpacityStep, closeTo(0.80, 1e-9));
      expect(prefs.lineDistanceOpacityFloor, closeTo(0.25, 1e-9));
      expect(
        LyricPreferences.defaultLineDistanceOpacityStep,
        closeTo(0.80, 1e-9),
      );
      expect(
        LyricPreferences.defaultLineDistanceOpacityFloor,
        closeTo(
          (LyricPreferences.minLineDistanceOpacityFloor +
                  LyricPreferences.maxLineDistanceOpacityFloor) /
              2,
          1e-9,
        ),
      );
    });

    test('默认倍率序列：d0=1，逐步递减并在 floor 封底', () {
      final expected = <double>[
        1.0,
        0.80,
        0.64,
        0.512,
        0.4096,
        0.32768,
      ];
      for (int d = 0; d < expected.length; d++) {
        expect(
          LyricLayout.lineDistanceOpacityScale(d),
          closeTo(expected[d], 1e-9),
          reason: 'distance=$d 的默认倍率应与公式 max(0.25, 0.80^d) 一致',
        );
      }
      expect(LyricLayout.lineDistanceOpacityScale(14), closeTo(0.25, 1e-9));
      expect(LyricLayout.lineDistanceOpacityScale(100), closeTo(0.25, 1e-9));
      for (int d = 1; d <= 8; d++) {
        expect(
          LyricLayout.lineDistanceOpacityScale(d),
          lessThanOrEqualTo(LyricLayout.lineDistanceOpacityScale(d - 1)),
        );
      }
    });

    test('自定义 step / floor 即时生效，无旧表缓存残留', () async {
      expect(LyricLayout.lineDistanceOpacityScale(2), closeTo(0.64, 1e-9));

      await prefs.setLineDistanceOpacityStep(0.5);
      expect(LyricLayout.lineDistanceOpacityScale(1), closeTo(0.5, 1e-9));
      expect(LyricLayout.lineDistanceOpacityScale(2), closeTo(0.25, 1e-9));

      await prefs.setLineDistanceOpacityFloor(0.05);
      expect(LyricLayout.lineDistanceOpacityScale(2), closeTo(0.25, 1e-9));
      expect(LyricLayout.lineDistanceOpacityScale(3), closeTo(0.125, 1e-9));
      expect(LyricLayout.lineDistanceOpacityScale(5), closeTo(0.05, 1e-9));

      await prefs.setLineDistanceOpacityStep(1.0);
      expect(LyricLayout.lineDistanceOpacityScale(5), closeTo(1.0, 1e-9),
          reason: '衰减系数 100% 等价于不渐隐');

      await prefs.setLineDistanceOpacityFloor(0.0);
      await prefs.setLineDistanceOpacityStep(0.5);
      expect(LyricLayout.lineDistanceOpacityScale(32), closeTo(0.0, 1e-9),
          reason: '下限 0% 时远端趋近完全透明');
    });

    test('总开关关闭时所有距离倍率恒为 1', () async {
      await prefs.setUseLineDistanceOpacity(false);
      for (final d in <int>[0, 1, 2, 4, 10, 100]) {
        expect(LyricLayout.lineDistanceOpacityScale(d), 1.0);
      }
      await prefs.setUseLineDistanceOpacity(true);
      expect(LyricLayout.lineDistanceOpacityScale(1), closeTo(0.80, 1e-9));
    });

    test('setter clamp、持久化与 reset 移除 key', () async {
      await prefs.setUseLineDistanceOpacity(false);
      await prefs.setLineDistanceOpacityStep(1.5);
      expect(prefs.lineDistanceOpacityStep,
          equals(LyricPreferences.maxLineDistanceOpacityStep));
      await prefs.setLineDistanceOpacityStep(-1);
      expect(prefs.lineDistanceOpacityStep,
          equals(LyricPreferences.minLineDistanceOpacityStep));

      await prefs.setLineDistanceOpacityFloor(0.8);
      expect(prefs.lineDistanceOpacityFloor,
          equals(LyricPreferences.maxLineDistanceOpacityFloor));
      await prefs.setLineDistanceOpacityFloor(-0.2);
      expect(prefs.lineDistanceOpacityFloor,
          equals(LyricPreferences.minLineDistanceOpacityFloor));

      final storage = await SharedPreferences.getInstance();
      expect(storage.getBool('lyric_line_distance_opacity'), isFalse);
      expect(
        storage.getDouble('lyric_line_distance_opacity_step'),
        LyricPreferences.minLineDistanceOpacityStep,
      );
      expect(
        storage.getDouble('lyric_line_distance_opacity_floor'),
        LyricPreferences.minLineDistanceOpacityFloor,
      );

      await prefs.setLineDistanceOpacityStep(0.6);
      await prefs.setLineDistanceOpacityFloor(0.1);
      await prefs.reset();
      expect(prefs.useLineDistanceOpacity, isTrue);
      expect(prefs.lineDistanceOpacityStep,
          LyricPreferences.defaultLineDistanceOpacityStep);
      expect(prefs.lineDistanceOpacityFloor,
          LyricPreferences.defaultLineDistanceOpacityFloor);
      expect(storage.getBool('lyric_line_distance_opacity'), isNull);
      expect(storage.getDouble('lyric_line_distance_opacity_step'), isNull);
      expect(storage.getDouble('lyric_line_distance_opacity_floor'), isNull);
    });

    test('LineRenderer：距离倍率进入 targetAlpha 与输入缓存', () async {
      final renderer = LineRenderer();
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
        distanceOpacityScale: 1.0,
      );
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.targetAlpha, closeTo(0.2, 1e-9));

      // 5 个原始输入全不变，仅距离倍率变化：必须穿透输入缓存重算目标。
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
        distanceOpacityScale: 0.75,
      );
      for (int i = 0; i < 200; i++) {
        renderer.tick(0.016);
      }
      expect(renderer.targetAlpha, closeTo(0.15, 1e-9));
      expect(renderer.currentAlpha, closeTo(0.15, 1e-9));

      // 上方已播行同样叠距离倍率。
      renderer.setLineState(
        isActive: false,
        scale: LyricLayout.inactiveScale,
        blurActive: false,
        isAboveCurrent: true,
        distanceOpacityScale: 0.75,
      );
      expect(renderer.targetAlpha, closeTo(0.5 * 0.75, 1e-9));

      // 当前行距离 0（倍率 1.0）不受影响。
      final active = LineRenderer();
      active.setLineState(
        isActive: true,
        scale: LyricLayout.activeScale,
        blurActive: false,
        distanceOpacityScale: 1.0,
      );
      expect(active.targetAlpha, closeTo(1.0, 1e-9));
    });

    test('清晰 / 模糊主行与副行使用同一距离倍率且等亮', () async {
      await prefs.setUseLineDistanceOpacity(true);
      final p = LyricPreferences.instance;

      // 默认跟随主行：模糊层有效 alpha == 清晰层目标 alpha。
      for (final isAbove in <bool>[true, false]) {
        for (final distance in <int>[0, 1, 2, 4]) {
          final double scale = LyricLayout.lineDistanceOpacityScale(distance);
          final double base = isAbove ? LyricLayout.aboveLineAlpha : LyricLayout.alphaBase;
          final double blurAlpha =
              LyricLayout.blurOpacityScaleFor(isAbove: isAbove, distance: distance) *
                  LyricLayout.blurBakedAlpha;
          expect(blurAlpha, closeTo(base * scale, 1e-9));

          final double auxClear = LyricLayout.auxAlphaFor(
            isPlayed: isAbove,
            mainAlpha: base * scale,
          );
          final double auxBlur =
              LyricLayout.blurAuxOpacityScaleFor(isAbove: isAbove, distance: distance) *
                  LyricLayout.blurAuxBakedAlpha;
          expect(auxBlur, closeTo(auxClear, 1e-9),
              reason: 'isAbove=$isAbove distance=$distance 时副行清晰/模糊应等亮');
        }
      }

      // 自定义副行亮度也必须乘距离倍率（且不依赖 mainAlpha）。
      await p.setAuxFollowsMain(false);
      await p.setAuxPlayedOpacity(0.4);
      await p.setAuxUnplayedOpacity(0.2);
      for (final isAbove in <bool>[true, false]) {
        for (final distance in <int>[1, 2, 4]) {
          final double scale = LyricLayout.lineDistanceOpacityScale(distance);
          final double base = isAbove ? 0.4 : 0.2;
          final double auxClear = LyricLayout.auxAlphaFor(
            isPlayed: isAbove,
            mainAlpha: 999.0,
            distanceScale: scale,
          );
          expect(auxClear, closeTo(base * scale, 1e-9));
          final double auxBlur =
              LyricLayout.blurAuxOpacityScaleFor(isAbove: isAbove, distance: distance) *
                  LyricLayout.blurAuxBakedAlpha;
          expect(auxBlur, closeTo(base * scale, 1e-9));
        }
      }
    });

    test('开关关闭后模糊/副行倍率回到改造前数值', () async {
      await prefs.setUseLineDistanceOpacity(false);
      expect(LyricLayout.blurOpacityScaleFor(isAbove: true), closeTo(1.0, 1e-9));
      expect(LyricLayout.blurOpacityScaleFor(isAbove: false, distance: 5),
          closeTo(0.4, 1e-9));
      expect(LyricLayout.blurOpacityScaleFor(isAbove: true, distance: 5),
          closeTo(1.0, 1e-9));
    });
  });
}
