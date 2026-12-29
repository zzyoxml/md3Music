import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/m3e_heart_pop.dart';

Widget _host({required int popTick, bool reduceMotion = false}) {
  final Widget child = Scaffold(
    body: Center(
      child: M3EHeartPop(
        icon: Icons.favorite,
        color: Colors.red,
        popTick: popTick,
      ),
    ),
  );
  return MaterialApp(
    home: reduceMotion
        ? MediaQuery(data: const MediaQueryData(disableAnimations: true), child: child)
        : child,
  );
}

void main() {
  testWidgets('点按 pop：1.0 → 约 1.32 → 1.0，总时长 390ms', (tester) async {
    await tester.pumpWidget(_host(popTick: 0));
    await tester.pumpAndSettle();

    double scaleNow() => tester
        .widget<ScaleTransition>(
          find.descendant(
            of: find.byType(M3EHeartPop),
            matching: find.byType(ScaleTransition),
          ),
        )
        .scale
        .value;

    expect(scaleNow(), 1.0);

    // 同一 popTick 重建不触发 pop。
    await tester.pumpWidget(_host(popTick: 0));
    await tester.pump(const Duration(milliseconds: 60));
    expect(scaleNow(), 1.0);

    // 触发 pop：逐 10ms 采样，记录峰值与终值。
    await tester.pumpWidget(_host(popTick: 1));
    await tester.pump();
    double peak = scaleNow();
    for (int i = 1; i <= 39; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      final double s = scaleNow();
      if (s > peak) peak = s;
    }
    expect(peak, closeTo(1.32, 0.02), reason: '峰值应约为 1.32×（空间弹簧过冲）');
    expect(scaleNow(), closeTo(1.0, 0.002), reason: '390ms 收束回 1.0');
    expect(tester.takeException(), isNull);
  });

  testWidgets('减弱动态效果时点按不播放 pop', (tester) async {
    await tester.pumpWidget(_host(popTick: 0, reduceMotion: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(popTick: 1, reduceMotion: true));
    await tester.pump();
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      final ScaleTransition st = tester.widget<ScaleTransition>(
        find.descendant(
          of: find.byType(M3EHeartPop),
          matching: find.byType(ScaleTransition),
        ),
      );
      expect(st.scale.value, 1.0);
    }
  });
}