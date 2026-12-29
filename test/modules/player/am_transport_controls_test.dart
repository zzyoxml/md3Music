// AM 传输控件测试：中央播放/暂停 + 两侧实心切歌动画。
//
// 回归点：
// 1) 中央用 PlayPauseMorphIcon 双轨实心形变（默认 280ms）；
// 2) 上一曲/下一曲用 SkipMorphIcon 实心切歌动画（参考视频逐帧复刻，
//    默认单次 633ms），方向分别为 previous / next；
// 3) 点击各回调一次并触发对应形变；禁用态不播动画；减少动效时只保留回调；
// 4) 父级重建（切歌/播放状态变化）不重置正在进行的切歌动画。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/modules/player/am_transport_controls.dart';
import 'package:md3music/modules/player/widgets/skip_morph_icon.dart';
import 'package:md3music/modules/player/widgets/play_pause_morph_icon.dart';

void main() {
  Widget host({
    required bool isPlaying,
    VoidCallback? onPrevious,
    VoidCallback? onPlayPause,
    VoidCallback? onNext,
    bool disableAnimations = false,
    double skipIconSize = 38,
  }) {
    return MaterialApp(
      builder: (BuildContext context, Widget? child) {
        if (!disableAnimations) return child!;
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        );
      },
      home: Scaffold(
        body: Center(
          child: AMTransportControls(
            isPlaying: isPlaying,
            onPrevious: onPrevious ?? () {},
            onPlayPause: onPlayPause ?? () {},
            onNext: onNext ?? () {},
            skipIconSize: skipIconSize,
          ),
        ),
      ),
    );
  }

  SkipMorphIcon skipIcon(WidgetTester tester, SkipMorphDirection direction) {
    return tester.widget<SkipMorphIcon>(
      find.byWidgetPredicate(
        (Widget w) => w is SkipMorphIcon && w.direction == direction,
      ),
    );
  }

  testWidgets('默认形变时长：中央 280ms、切歌 633ms', (tester) async {
    await tester.pumpWidget(host(isPlaying: false));
    await tester.pump();

    final AMTransportControls controls = tester.widget<AMTransportControls>(
      find.byType(AMTransportControls),
    );
    expect(controls.morphDuration, const Duration(milliseconds: 280));
    expect(controls.skipMorphDuration, kSkipMorphDuration);
    expect(controls.skipMorphDuration, const Duration(milliseconds: 633));
  });

  testWidgets('中央用 PlayPauseMorphIcon 实心形变（白色、54、跟随 isPlaying）',
      (tester) async {
    await tester.pumpWidget(host(isPlaying: true));
    await tester.pump();

    final PlayPauseMorphIcon icon = tester.widget<PlayPauseMorphIcon>(
      find.byType(PlayPauseMorphIcon),
    );
    expect(icon.isPlaying, isTrue);
    expect(icon.color, Colors.white);
    expect(icon.size, 54);
  });

  testWidgets('上一曲/下一曲用 SkipMorphIcon 实心动画且方向正确', (tester) async {
    await tester.pumpWidget(host(isPlaying: false, skipIconSize: 30));
    await tester.pump();

    expect(find.byType(SkipMorphIcon), findsNWidgets(2));
    final SkipMorphIcon prev = skipIcon(tester, SkipMorphDirection.previous);
    final SkipMorphIcon next = skipIcon(tester, SkipMorphDirection.next);
    expect(prev.size, 30);
    expect(next.size, 30);
    expect(prev.color, Colors.white);
    expect(next.color, Colors.white);
    expect(find.byType(PlayPauseMorphIcon), findsOneWidget);
  });

  testWidgets('中央按钮没有实心圆底色', (tester) async {
    await tester.pumpWidget(host(isPlaying: false));
    await tester.pumpAndSettle();

    final List<IconButton> buttons = tester
        .widgetList<IconButton>(find.byType(IconButton))
        .toList();
    final IconButton middle = buttons.elementAt(1);
    expect(
      middle.style?.backgroundColor?.resolve(<WidgetState>{}),
      isNull,
      reason: '播放/暂停不使用 IconButton.filled 的白色圆底',
    );
  });

  testWidgets('点击中央按钮回调 onPlayPause 一次', (tester) async {
    int calls = 0;
    await tester.pumpWidget(
      host(isPlaying: true, onPlayPause: () => calls++),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(IconButton).at(1));
    await tester.pumpAndSettle();

    expect(calls, 1);
  });

  testWidgets('点击下一首/上一首各回调一次，并驱动各自切歌形变', (tester) async {
    int prevCalls = 0;
    int nextCalls = 0;
    await tester.pumpWidget(
      host(
        isPlaying: false,
        onPrevious: () => prevCalls++,
        onNext: () => nextCalls++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(IconButton).at(2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(nextCalls, 1);
    expect(prevCalls, 0);
    final double nextMid = skipIcon(
      tester,
      SkipMorphDirection.next,
    ).animation.value;
    expect(nextMid, greaterThan(0.0));
    expect(nextMid, lessThan(1.0));
    expect(skipIcon(tester, SkipMorphDirection.previous).animation.value, 0.0);

    await tester.pumpAndSettle();
    expect(skipIcon(tester, SkipMorphDirection.next).animation.value, 1.0);

    await tester.tap(find.byType(IconButton).at(0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(prevCalls, 1);
    final double prevMid = skipIcon(
      tester,
      SkipMorphDirection.previous,
    ).animation.value;
    expect(prevMid, greaterThan(0.0));
    expect(prevMid, lessThan(1.0));

    await tester.pumpAndSettle();
    expect(skipIcon(tester, SkipMorphDirection.previous).animation.value, 1.0);
  });

  testWidgets('回调为空时按钮禁用且不播放切歌动画', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AMTransportControls(
              isPlaying: false,
              onPrevious: null,
              onPlayPause: () {},
              onNext: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final List<IconButton> buttons = tester
        .widgetList<IconButton>(find.byType(IconButton))
        .toList();
    expect(buttons[0].onPressed, isNull);
    expect(buttons[2].onPressed, isNull);

    await tester.tap(find.byType(IconButton).at(2), warnIfMissed: false);
    await tester.tap(find.byType(IconButton).at(0), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 150));

    expect(skipIcon(tester, SkipMorphDirection.next).animation.value, 0.0);
    expect(skipIcon(tester, SkipMorphDirection.previous).animation.value, 0.0);
  });

  testWidgets('系统开启减少动效时只保留回调，不播放切歌形变', (tester) async {
    int nextCalls = 0;
    await tester.pumpWidget(
      host(
        isPlaying: false,
        onNext: () => nextCalls++,
        disableAnimations: true,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(IconButton).at(2));
    await tester.pump(const Duration(milliseconds: 150));

    expect(nextCalls, 1);
    expect(skipIcon(tester, SkipMorphDirection.next).animation.value, 0.0);
  });

  testWidgets('父级重建（切歌/播放状态变化）不重置正在进行的切歌动画',
      (tester) async {
    int nextCalls = 0;
    await tester.pumpWidget(
      host(isPlaying: false, onNext: () => nextCalls++),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(IconButton).at(2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final double before = skipIcon(
      tester,
      SkipMorphDirection.next,
    ).animation.value;
    expect(before, greaterThan(0.0));

    // 切歌后父级以新的 isPlaying 重建，动画控制器仍在原 State 里。
    await tester.pumpWidget(host(isPlaying: true, onNext: () => nextCalls++));
    await tester.pump(const Duration(milliseconds: 120));
    final double after = skipIcon(
      tester,
      SkipMorphDirection.next,
    ).animation.value;
    expect(after, greaterThan(before));
    expect(nextCalls, 1);

    await tester.pumpAndSettle();
    expect(skipIcon(tester, SkipMorphDirection.next).animation.value, 1.0);
  });

  testWidgets('保留上一首/下一首可读名称', (tester) async {
    await tester.pumpWidget(host(isPlaying: true));
    await tester.pumpAndSettle();

    expect(find.byTooltip('上一首'), findsOneWidget);
    expect(find.byTooltip('下一首'), findsOneWidget);
    expect(find.byTooltip('暂停'), findsOneWidget);
  });
}
