/// P1-6 帧工作量计数器单测（纯 Dart 累加器）。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/controllers/lyric_frame_work_counters.dart';

void registerFrameWorkCounterTests() {
  group('LyricFrameWorkCounters', () {
    test('新建实例全零', () {
      final s = LyricFrameWorkSnapshot(
        frames: 0,
        geometryRecomputes: 0,
        geometryCacheHits: 0,
        wrapPlanCacheHits: 0,
        wrapPlanCacheMisses: 0,
        blurBakes: 0,
        blurBakeQueuePumps: 0,
        blurBakeSkippedByBudget: 0,
        fadeLayers: 0,
        rendererPrunes: 0,
        hitTestScans: 0,
        cascadeRounds: 0,
        cascadeReleases: 0,
        springTicks: 0,
        saveLayers: 0,
        maxExtraLayoutPixels: 0,
      );
      final c = LyricFrameWorkCounters();
      expect(c.snapshot().toString(), s.toString());
      expect(c.snapshot().frames, 0);
      expect(c.snapshot().maxExtraLayoutPixels, 0);
    });

    test('各项独立累加', () {
      final c = LyricFrameWorkCounters()
        ..countFrame()
        ..countFrame()
        ..countGeometryRecompute()
        ..countGeometryCacheHit()
        ..countWrapPlanCacheHit()
        ..countWrapPlanCacheMiss()
        ..countBlurBake()
        ..countBlurBakeQueuePump()
        ..countBlurBakeSkippedByBudget()
        ..countFadeLayer()
        ..countRendererPrune()
        ..countHitTestScan()
        ..countCascadeRound()
        ..countCascadeRelease()
        ..countSpringTick()
        ..countSaveLayer();

      final s = c.snapshot();
      expect(s.frames, 2);
      expect(s.geometryRecomputes, 1);
      expect(s.geometryCacheHits, 1);
      expect(s.wrapPlanCacheHits, 1);
      expect(s.wrapPlanCacheMisses, 1);
      expect(s.blurBakes, 1);
      expect(s.blurBakeQueuePumps, 1);
      expect(s.blurBakeSkippedByBudget, 1);
      expect(s.fadeLayers, 1);
      expect(s.rendererPrunes, 1);
      expect(s.hitTestScans, 1);
      expect(s.cascadeRounds, 1);
      expect(s.cascadeReleases, 1);
      expect(s.springTicks, 1);
      expect(s.saveLayers, 1);
    });

    test('maxExtraLayoutPixels 取历史最大值', () {
      final c = LyricFrameWorkCounters()
        ..recordExtraLayoutPixels(120)
        ..recordExtraLayoutPixels(40)
        ..recordExtraLayoutPixels(300);
      expect(c.snapshot().maxExtraLayoutPixels, 300);
    });

    test('reset 归零', () {
      final c = LyricFrameWorkCounters()
        ..countFrame()
        ..countBlurBake()
        ..recordExtraLayoutPixels(88)
        ..reset();
      final s = c.snapshot();
      expect(s.frames, 0);
      expect(s.blurBakes, 0);
      expect(s.maxExtraLayoutPixels, 0);
    });

    test('快照不可变：后续累加不影响已取快照', () {
      final c = LyricFrameWorkCounters()..countFrame();
      final before = c.snapshot();
      c.countFrame();
      expect(before.frames, 1);
      expect(c.snapshot().frames, 2);
    });
  });
}
