import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/audio_service_io.dart';

void main() {
  group('焦点策略映射 mapFocusPolicy（D3）', () {
    test('忽略焦点：任意中断模式 → FocusPolicy.ignore', () {
      for (final mode in AudioFocusInterruptionMode.values) {
        expect(
          mapFocusPolicy(ignoreAudioFocus: true, mode: mode),
          FocusPolicy.ignore,
        );
      }
    });

    test('未忽略：三模式一律 → FocusPolicy.dartManaged', () {
      for (final mode in AudioFocusInterruptionMode.values) {
        expect(
          mapFocusPolicy(ignoreAudioFocus: false, mode: mode),
          FocusPolicy.dartManaged,
        );
      }
    });

    test('策略名与原生 parseFocusPolicy 取值一致', () {
      expect(FocusPolicy.native.name, 'native');
      expect(FocusPolicy.dartManaged.name, 'dartManaged');
      expect(FocusPolicy.ignore.name, 'ignore');
    });

    test('duck 比例固定为 0.5', () {
      expect(kDuckVolumeRatio, closeTo(0.5, 1e-9));
    });
  });

  group('通话级中断（callStart / callEnd）', () {
    test('callStart + playing → PauseForCall', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callStart,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusPauseForCall>());
    });

    test('callStart + 未播放 → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callStart,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('callEnd + pausedByCall && !playing → ResumeAfterCall', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: true,
      );
      expect(a, isA<FocusResumeAfterCall>());
    });

    test('callEnd + 未置通话暂停标记 → None（用户已主动暂停，挂断不自动恢复）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('callEnd + 中断暂停标记但非通话暂停 → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: true,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('callEnd + 正在播放 → None（不覆盖用户播放）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: true,
      );
      expect(a, isA<FocusNone>());
    });

    test('忽略开关不豁免通话：callStart 仍 PauseForCall', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callStart,
        mode: AudioFocusInterruptionMode.keepPlaying,
        ignore: true,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusPauseForCall>());
    });

    test('忽略开关不豁免通话：callEnd 仍 ResumeAfterCall', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callEnd,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: true,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: true,
      );
      expect(a, isA<FocusResumeAfterCall>());
    });

    test('通话中 GAIN 不动作：callStart 后重复 gain → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: true,
        duckedByInterruption: false,
        pausedByCall: true,
      );
      // 通话优先：不因暂停中断标记触发恢复。
      expect(a, isA<FocusNone>());
    });
  });

  group('永久抢占（LOSS, focusChange=-1）', () {
    test('LOSS + playing → PausePermanent（清自动恢复标记）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: true,
        duckedByInterruption: true,
        pausedByCall: true,
      );
      expect(a, isA<FocusPausePermanent>());
    });

    test('LOSS + 未播放且无中断标记 → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.keepPlaying,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('LOSS + 中断暂停残留标记且未播放 → PausePermanent（执行层只清标不放音）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: true,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusPausePermanent>());
    });

    test('LOSS + duck 残留标记且未播放 → PausePermanent', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: true,
        pausedByCall: false,
      );
      expect(a, isA<FocusPausePermanent>());
    });

    test('LOSS + 通话暂停标记且未播放 → PausePermanent', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: true,
      );
      expect(a, isA<FocusPausePermanent>());
    });

    test('忽略模式下 LOSS → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: true,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });
  });

  group('短暂中断（TRANSIENT, -2 / -3）', () {
    test('keepPlaying + playing → None（保持播放与音量）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.keepPlaying,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('pauseAndResume + playing → PauseForInterruption', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusPauseForInterruption>());
    });

    test('pauseAndResume + 未播放 → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('duckAndRestore + playing → Duck', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusDuck>());
    });

    test('duckAndRestore + 未播放 → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('嵌套 TRANSIENT：已 duck 再来 transient → Duck（幂等由执行层兜底）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: true,
        pausedByCall: false,
      );
      expect(a, isA<FocusDuck>());
    });
  });

  group('中断结束（GAIN, +1）', () {
    test('pauseAndResume + pausedByInterruption && !playing → Resume', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: false,
        pausedByInterruption: true,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusResume>());
    });

    test('pauseAndResume + 未被中断暂停 → None（重复 GAIN 不动作）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('duckAndRestore + duckedByInterruption → RestoreVolume', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: true,
        pausedByCall: false,
      );
      expect(a, isA<FocusRestoreVolume>());
    });

    test('duckAndRestore + 通话暂停态 → None（不还原 duck，恢复走通话结束链路）', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: false,
        pausedByInterruption: false,
        duckedByInterruption: true,
        pausedByCall: true,
      );
      expect(a, isA<FocusNone>());
    });

    test('duckAndRestore + 未 duck → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('keepPlaying + gain → None', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.gain,
        mode: AudioFocusInterruptionMode.keepPlaying,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });
  });

  group('序列：TRANSIENT → LOSS', () {
    test('先 duck 后永久抢占 → PausePermanent', () {
      final duck = classifyFocusAction(
        kind: FocusEventKind.transient,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(duck, isA<FocusDuck>());
      final loss = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.duckAndRestore,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: true,
        pausedByCall: false,
      );
      expect(loss, isA<FocusPausePermanent>());
    });
  });

  group('忽略模式切换（暂停中切 ignore）', () {
    test('暂停中切 ignore：后续 LOSS 不响应', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.loss,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: true,
        playing: false,
        pausedByInterruption: true,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusNone>());
    });

    test('用户中断中点播：callStart 优先于手动播放', () {
      final a = classifyFocusAction(
        kind: FocusEventKind.callStart,
        mode: AudioFocusInterruptionMode.pauseAndResume,
        ignore: false,
        playing: true,
        pausedByInterruption: false,
        duckedByInterruption: false,
        pausedByCall: false,
      );
      expect(a, isA<FocusPauseForCall>());
    });
  });
}
