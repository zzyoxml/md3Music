import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/navigation/back_coordinator.dart';
import 'package:md3music/core/navigation/back_intent.dart';

import '../../support/back_gesture.dart';

class _FakeStateTarget implements StateBackPredictable {
  bool canPredict = true;
  final List<double> starts = [];
  final List<double> updates = [];
  int cancels = 0;
  int commits = 0;

  @override
  bool get canPredictStateBack => canPredict;

  @override
  void handleStartStateBackGesture({double progress = 0.0}) =>
      starts.add(progress);

  @override
  void handleUpdateStateBackGestureProgress({required double progress}) =>
      updates.add(progress);

  @override
  void handleCancelStateBackGesture() => cancels++;

  @override
  void handleCommitStateBackGesture() => commits++;
}

void main() {
  testWidgets('协调器可直接驱动页面内状态目标的跟手进度与提交', (tester) async {
    final target = _FakeStateTarget();
    final coordinator = BackCoordinator(
      platformOverride: TargetPlatform.android,
      isEnabled: () => true,
      resolver: () => StatePredictiveBackIntent(target: target),
    )..attach();
    addTearDown(coordinator.dispose);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));

    final sim = BackGestureSimulator();
    await sim.start(progress: 0.0);
    await tester.pump();
    expect(coordinator.activeStateTarget, same(target));
    expect(target.starts, [0.0]);

    await sim.update(progress: 0.4);
    await tester.pump();
    expect(target.updates, [0.4]);

    await sim.cancel();
    await tester.pump();
    expect(coordinator.activeStateTarget, isNull);
    expect(target.cancels, 1);

    await sim.start(progress: 0.1);
    await sim.update(progress: 0.8);
    await sim.commit();
    await tester.pump();
    expect(coordinator.activeStateTarget, isNull);
    expect(target.commits, 1);
    expect(target.updates.last, 0.8);
  });

  testWidgets('状态目标不可预测时不接管并回退普通返回', (tester) async {
    final target = _FakeStateTarget()..canPredict = false;
    final coordinator = BackCoordinator(
      platformOverride: TargetPlatform.android,
      isEnabled: () => true,
      resolver: () => StatePredictiveBackIntent(target: target),
    )..attach();
    addTearDown(coordinator.dispose);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));

    final sim = BackGestureSimulator();
    await sim.start(progress: 0.0);
    await tester.pump();
    expect(coordinator.activeStateTarget, isNull);
    expect(target.starts, isEmpty);
  });
}