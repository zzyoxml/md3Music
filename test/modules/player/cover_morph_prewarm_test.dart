import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/artwork_quality_gate.dart';
import 'package:kupod_musicdisk/modules/player/cover_morph_prewarm.dart';
import 'package:kupod_musicdisk/modules/player/full_player_route.dart';
import 'package:kupod_musicdisk/utils/landscape_immersive.dart';

/// 封面形变预热协调器（冷启动 / 切歌后 / 暂停落地）的行为测试。
///
/// 这里不测网络与真实解码（那部分在 `test/widgets/player_artwork_image_prewarm_test.dart`
/// 钉缓存键），只测**什么时候预热、预热哪些键、不抢帧、不泄漏 Timer**：
/// - 首次延后 firstDelay、后续防抖取最新、nudge 立即催；
/// - 转场 / 拖拽 / 播放页打开期间不启动，回到端点后补跑；
/// - 音频 ready 门控翻转后把 1440 主键补上（Android 400 占位先于主键）；
/// - 单飞、失败最多重试 1 次、skip 终态不重试、同键只成功预热一次、detach 取消定时器。
void main() {
  const kugouLow =
      'https://imge.kugou.com/stdmusic/400/20250619/20250619063312370660.jpg';
  const kugouHigh =
      'https://imge.kugou.com/stdmusic/1440/20250619/20250619063312370660.jpg';
  const plain = 'https://cdn.example.com/cover.jpg';

  setUp(() {
    artworkHighResolutionAllowed.value = false;
    artwork400OnlyEnabled.value = false;
    playerExpansion.value = 0.0;
    playerDragActive.value = false;
  });

  tearDown(() {
    artworkHighResolutionAllowed.value = false;
    artwork400OnlyEnabled.value = false;
    playerExpansion.value = 0.0;
    playerDragActive.value = false;
  });

  group('estimateMorphCoverLogicalWidth（冷启动无 settledRect 时的落地宽度估算）', () {
    test('竖屏 compact：扣顶栏 56、封面 tab Padding(16,8)，再走 compactCoverSide', () {
      final width = estimateMorphCoverLogicalWidth(
        const MediaQueryData(size: Size(360, 800), devicePixelRatio: 3),
      );
      // pageWidth 360 → maxWidth 328 → 328-32=296；高度充足不参与限制。
      expect(width, 296);
      // 412dp 宽：380-32=348（未触 380 封顶）。
      expect(
        estimateMorphCoverLogicalWidth(
          const MediaQueryData(
            size: Size(412, 915),
            padding: EdgeInsets.only(top: 24),
            devicePixelRatio: 2.75,
          ),
        ),
        348,
      );
      // 宽平板竖屏（≥600 → 走宽屏分支，不在此断言范围）。
    });

    test('横屏手机（medium）：左栏 1:1、gutter 20、band 成立 → 74', () {
      final width = estimateMorphCoverLogicalWidth(
        const MediaQueryData(size: Size(800, 360), devicePixelRatio: 3),
      );
      // content 800×304；pane 400；gutter 20；inner 360×264；
      // bandFits(264) = 264-190=74 ≥ 64 → chrome 190 → min(360, 74)=74。
      expect(width, 74);
    });

    test('关掉独立控制页（detached）后 chrome 变 titleChrome → 封面变大', () {
      kLandscapeDetachedControlsEnabled.value = true;
      addTearDown(() => kLandscapeDetachedControlsEnabled.value = false);
      final width = estimateMorphCoverLogicalWidth(
        const MediaQueryData(size: Size(800, 360), devicePixelRatio: 3),
      );
      // 无 band：chrome = titleChrome 66 → min(360, 264-66=198) = 198。
      expect(width, 198);
    });

    test('Windows 1280×800 expanded：顶栏 48、gutter 封顶 24 → 514', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final width = estimateMorphCoverLogicalWidth(
        const MediaQueryData(size: Size(1280, 800), devicePixelRatio: 1.5),
      );
      // content 1280×752；pane 640；gutter 24；inner 592×704；
      // band 成立 → min(592, 704-190=514) = 514。
      expect(width, 514);
    });

    test('自定义宽屏边距 + 忽略挖孔：gutter 走覆盖值、cutout 归零', () {
      kWidePaneMarginOverride.value = 0;
      kWidePaneIgnoreCutoutEnabled.value = true;
      addTearDown(() {
        kWidePaneMarginOverride.value = null;
        kWidePaneIgnoreCutoutEnabled.value = false;
      });
      final width = estimateMorphCoverLogicalWidth(
        const MediaQueryData(
          size: Size(800, 360),
          padding: EdgeInsets.only(left: 30, right: 30),
          devicePixelRatio: 3,
        ),
      );
      // cutout=0，宽 800；gutter=0；inner 400×304；band → min(400, 304-190=114)=114。
      expect(width, 114);
    });
  });

  group('CoverMorphPrewarmController', () {
    /// 记录每次驱动调用的 (uri, lowResPlaceholder)。
    List<Map<String, Object?>> makeCalls() => <Map<String, Object?>>[];

    CoverMorphPrewarmDriver recordingOkDriver(
      List<Map<String, Object?>> calls,
    ) {
      return ({
        required String? artworkUri,
        required double settledLogicalWidth,
        required double devicePixelRatio,
        required bool lowResPlaceholder,
      }) async {
        calls.add(<String, Object?>{
          'uri': artworkUri,
          'placeholder': lowResPlaceholder,
        });
        return 'ok tier=1024 src=400x400';
      };
    }

    test('首次延后 firstDelay，同输入重复 update 不重置防抖', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 400));
        // 输入未变：不重置首次延迟。
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 199));
        expect(calls, isEmpty);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        expect(calls.single['uri'], plain);
        expect(c.debugWarmedKeys, contains('$plain@1024'));

        // 同键已预热：后续 update 不再重复预热。
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 340,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
      });
    });

    test('切歌防抖取最新：连切两次只预热最后一首', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: '$plain?1',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(1));

        c.update(
          artworkUri: '$plain?2',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 200));
        c.update(
          artworkUri: '$plain?3',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 249));
        expect(calls, hasLength(1), reason: '防抖未到，不应提前预热');
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(calls.last['uri'], '$plain?3');
      });
    });

    test('nudge 取消防抖立即预热；无歌 / 已预热时为空操作', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.nudge(); // 还没有歌 → 空操作
        async.flushMicrotasks();
        expect(calls, isEmpty);

        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 50));
        expect(calls, isEmpty);
        c.nudge();
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        c.nudge(); // 已预热 → 空操作
        async.flushMicrotasks();
        expect(calls, hasLength(1));
      });
    });

    test('转场 / 拖拽 / 播放页打开期间不预热，回到端点后补跑', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        // 转场进行中：防抖到点也不跑。
        playerExpansion.value = 0.4;
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(calls, isEmpty);
        // 回到 0 → 32ms 后补跑。
        playerExpansion.value = 0.0;
        async.elapse(const Duration(milliseconds: 31));
        expect(calls, isEmpty);
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(1));

        // 拖拽中切歌：不跑；松手（仍停在 0）后补跑。
        playerDragActive.value = true;
        c.update(
          artworkUri: '$plain?drag',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        // nudge 在拖拽中也应被忽略。
        c.nudge();
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        playerDragActive.value = false;
        async.elapse(const Duration(milliseconds: 32));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(calls.last['uri'], '$plain?drag');

        // 播放页打开（expansion == 1）：页面自己在用图，预热让路。
        playerExpansion.value = 1.0;
        c.update(
          artworkUri: '$plain?full',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        playerExpansion.value = 0.0;
        async.elapse(const Duration(milliseconds: 32));
        async.flushMicrotasks();
        expect(calls, hasLength(3));
        expect(calls.last['uri'], '$plain?full');
      });
    });

    test('Android 高清门控：ready 前只预热 400，ready 后补预热 1440（含占位键）', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: kugouLow,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        expect(calls.single['placeholder'], isFalse);
        expect(c.debugWarmedKeys, contains('$kugouLow@1024'));
        expect(c.debugDesiredKeys, <String>['$kugouLow@1024']);

        // 音频 ready → 组件升 1440；预热目标升 1440，并补 400 占位键
        // （400@1024 刚才已预热过，直接命中 warmed，只需再跑 1440）。
        artworkHighResolutionAllowed.value = true;
        async.elapse(const Duration(milliseconds: 249));
        expect(calls, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(calls.last['placeholder'], isFalse);
        expect(c.debugWarmedKeys, contains('$kugouHigh@1024'));
      });
    });

    test('高清一开始就生效：单飞按顺序先占位 400 再主档 1440', () {
      artworkHighResolutionAllowed.value = true;
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: kugouLow,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        expect(c.debugDesiredKeys, <String>[
          '$kugouLow@1024',
          '$kugouHigh@1024',
        ]);
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        // 顺序：先占位（_originalNetworkCover 的 400 键），后主档 1440。
        expect(calls[0]['placeholder'], isTrue);
        expect(calls[1]['placeholder'], isFalse);
        expect(
          c.debugWarmedKeys,
          containsAll(<String>['$kugouLow@1024', '$kugouHigh@1024']),
        );
      });
    });

    test('本会话没进过播放页：只预热 400，不逐首下载 1440；进过之后补上', () {
      artworkHighResolutionAllowed.value = true;
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        void update({required bool opened}) => c.update(
          artworkUri: kugouLow,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
          allowHighResolution: opened,
        );
        update(opened: false);
        expect(c.debugDesiredKeys, <String>['$kugouLow@1024']);
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        expect(calls.single['placeholder'], isTrue);

        update(opened: true);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(c.debugWarmedKeys, contains('$kugouHigh@1024'));
      });
    });

    test('单飞：上一个还在跑时切歌，不并发；跑完立刻接力新目标', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final gate = Completer<String>();
        var first = true;
        Future<String> driver({
          required String? artworkUri,
          required double settledLogicalWidth,
          required double devicePixelRatio,
          required bool lowResPlaceholder,
        }) async {
          calls.add(<String, Object?>{
            'uri': artworkUri,
            'placeholder': lowResPlaceholder,
          });
          if (first) {
            first = false;
            return gate.future;
          }
          return 'ok tier=1024 src=400x400';
        }

        final c = CoverMorphPrewarmController(driver: driver);
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: '$plain?a',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(1));

        // 第一首还在解码：切歌 + nudge 都不能并发第二次。
        c.update(
          artworkUri: '$plain?b',
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        c.nudge();
        async.flushMicrotasks();
        expect(calls, hasLength(1));

        gate.complete('ok tier=1024 src=400x400');
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(calls.last['uri'], '$plain?b');
        expect(c.debugWarmedKeys, contains('$plain?b@1024'));
      });
    });

    test('失败最多重试 1 次（间隔 retryDelay），用尽后放弃且不留定时器', () {
      fakeAsync((async) {
        final calls = makeCalls();
        Future<String> failDriver({
          required String? artworkUri,
          required double settledLogicalWidth,
          required double devicePixelRatio,
          required bool lowResPlaceholder,
        }) async {
          calls.add(<String, Object?>{
            'uri': artworkUri,
            'placeholder': lowResPlaceholder,
          });
          return 'fail:resolve-empty';
        }

        final c = CoverMorphPrewarmController(driver: failDriver);
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        expect(c.hasPendingTimer, isTrue);
        async.elapse(const Duration(milliseconds: 1499));
        expect(calls, hasLength(1), reason: '重试必须等 retryDelay');
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(c.hasPendingTimer, isFalse, reason: '重试用尽后不得留下定时器');
        async.elapse(const Duration(seconds: 5));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(c.debugWarmedKeys, isNot(contains('$plain@1024')));
      });
    });

    test('skip 是终态：不重试、不留定时器', () {
      fakeAsync((async) {
        final calls = makeCalls();
        Future<String> skipDriver({
          required String? artworkUri,
          required double settledLogicalWidth,
          required double devicePixelRatio,
          required bool lowResPlaceholder,
        }) async {
          calls.add(<String, Object?>{
            'uri': artworkUri,
            'placeholder': lowResPlaceholder,
          });
          return 'skip:file-missing';
        }

        final c = CoverMorphPrewarmController(driver: skipDriver);
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
        expect(c.hasPendingTimer, isFalse);
        async.elapse(const Duration(seconds: 5));
        async.flushMicrotasks();
        expect(calls, hasLength(1));
      });
    });

    test('视口变化换档：同曲按新宽度重新预热新档位键', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        addTearDown(c.detach);
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(c.debugWarmedKeys, contains('$plain@1024'));

        // 250 × 3 = 750 → 768 档；后续变化走防抖（250ms）而不是首次 600ms。
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 250,
          devicePixelRatio: 3,
        );
        async.elapse(const Duration(milliseconds: 249));
        expect(calls, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(calls, hasLength(2));
        expect(c.debugWarmedKeys, contains('$plain@768'));
      });
    });

    test('detach 取消待定定时器与监听（widget 测试不留 pending timer）', () {
      fakeAsync((async) {
        final calls = makeCalls();
        final c = CoverMorphPrewarmController(driver: recordingOkDriver(calls));
        c.attach();
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        expect(c.hasPendingTimer, isTrue);
        c.detach();
        expect(c.hasPendingTimer, isFalse);
        expect(c.isAttached, isFalse);
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(calls, isEmpty);
        // 监听已摘：门控变化不再触发任何动作。
        artworkHighResolutionAllowed.value = true;
        c.update(
          artworkUri: plain,
          settledLogicalWidth: 336,
          devicePixelRatio: 3,
        );
        expect(c.hasPendingTimer, isFalse);
      });
    });
  });
}
