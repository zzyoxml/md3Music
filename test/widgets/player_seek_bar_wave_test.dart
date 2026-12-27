/// 进度条共享节拍订阅的帧率约定回归测试（AGENTS.md §10）
///
/// 进度（≈10Hz，每 6 拍）与波浪（60fps）共用 PlayerFrameDriver 的同一个订阅：
/// 1. md3Style + 播放中 → 订阅共享 60fps 节拍
/// 2. 暂停后波幅 250ms 收敛完成 → 必须解绑（不留空转帧提交）
/// 3. AM 皮肤播放中也订阅（只推 10Hz 进度，不起波），暂停即解绑
/// 4. 回退开关只关波浪，进度仍走共享节拍；暂停后解绑
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/player_frame_driver.dart';
import 'package:kupod_musicdisk/widgets/player_seek_bar.dart';

PlayerSeekBar _bar({
  required bool isPlaying,
  bool md3Style = true,
  bool waveEnabled = true,
}) => PlayerSeekBar(
  position: const Duration(seconds: 30),
  duration: const Duration(seconds: 100),
  isPlaying: isPlaying,
  md3Style: md3Style,
  waveEnabled: waveEnabled,
  activeColor: Colors.blue,
  inactiveColor: Colors.grey,
  labelColor: Colors.black,
);

Widget _harness(PlayerSeekBar bar) =>
    MaterialApp(home: Scaffold(body: bar));

void main() {
  testWidgets('md3 皮肤播放中订阅共享节拍，暂停收敛后解绑', (tester) async {
    await tester.pumpWidget(_harness(_bar(isPlaying: true)));
    expect(
      PlayerFrameDriver.instance.hasListeners,
      isTrue,
      reason: '播放中波浪相位与进度应挂到共享 60fps 节拍上',
    );

    await tester.pumpWidget(_harness(_bar(isPlaying: false)));
    // 等波幅 250ms 收敛动画走完再断言解绑（§10.4：停帧条件覆盖动画收敛）
    await tester.pump(const Duration(milliseconds: 320));
    expect(
      PlayerFrameDriver.instance.hasListeners,
      isFalse,
      reason: '波形压平后必须解绑，不可持续产帧',
    );
  });

  testWidgets('AM 皮肤播放中订阅共享节拍推进进度，暂停即解绑', (tester) async {
    await tester.pumpWidget(_harness(_bar(isPlaying: true, md3Style: false)));
    expect(
      PlayerFrameDriver.instance.hasListeners,
      isTrue,
      reason: 'AM 皮肤不起波，但进度自驱动（≈10Hz）同样走共享节拍',
    );

    await tester.pumpWidget(_harness(_bar(isPlaying: false, md3Style: false)));
    await tester.pump(const Duration(milliseconds: 320));
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
  });

  testWidgets('回退开关关闭只停波浪，播放中进度仍走共享节拍；暂停后解绑', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_bar(isPlaying: true, waveEnabled: false)),
    );
    expect(
      PlayerFrameDriver.instance.hasListeners,
      isTrue,
      reason: '关波浪不是回退到 2fps Timer：进度照常挂共享节拍',
    );

    await tester.pumpWidget(
      _harness(_bar(isPlaying: false, waveEnabled: false)),
    );
    await tester.pump(const Duration(milliseconds: 320));
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
  });

  testWidgets('播放中关闭回退开关：进度继续绑定共享节拍，暂停后才解绑', (
    tester,
  ) async {
    await tester.pumpWidget(_harness(_bar(isPlaying: true)));
    expect(PlayerFrameDriver.instance.hasListeners, isTrue);

    await tester.pumpWidget(
      _harness(_bar(isPlaying: true, waveEnabled: false)),
    );
    // 波幅 250ms 收敛完成后波浪停拍，但进度仍在跑 → 共享订阅必须保留
    await tester.pump(const Duration(milliseconds: 320));
    expect(PlayerFrameDriver.instance.hasListeners, isTrue);

    await tester.pumpWidget(
      _harness(_bar(isPlaying: false, waveEnabled: false)),
    );
    await tester.pump(const Duration(milliseconds: 320));
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
  });

  testWidgets('播放中重新打开回退开关：共享节拍保持订阅，暂停后解绑', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(_bar(isPlaying: true, waveEnabled: false)),
    );
    expect(PlayerFrameDriver.instance.hasListeners, isTrue);

    await tester.pumpWidget(_harness(_bar(isPlaying: true)));
    expect(PlayerFrameDriver.instance.hasListeners, isTrue);

    await tester.pumpWidget(_harness(_bar(isPlaying: false)));
    await tester.pump(const Duration(milliseconds: 320));
    expect(PlayerFrameDriver.instance.hasListeners, isFalse);
  });
}
