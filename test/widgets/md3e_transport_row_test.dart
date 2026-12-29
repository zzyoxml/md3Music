// MD3E 三按钮联合动画控件测试
//
// 覆盖：
// - 三个图标（prev / play / next）基本渲染
// - isPlaying 切换图标（play_arrow ↔ pause）
// - 点击触发回调
// - null 回调仍能渲染
// - 动画期间按钮被禁用（防止动画中重复触发）
// - 动画完成后才调用业务回调
// - 切歌动画完成后按钮身份正确（不再错位）：
//   settledToNext 后 _prevLeft 触发 onPrevious、_playLeft 触发 onPlayPause、_nextLeft 触发 onNext
//   settledToPrev 后 _prevLeft 触发 onPrevious、_playLeft 触发 onPlayPause、_nextLeft 触发 onNext
import 'dart:math' show max;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/md3e_transport_row.dart';

void main() {
  group('MD3ETransportRow 基础渲染', () {
    testWidgets('渲染三个按钮：skip_previous、play_arrow、skip_next', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () {},
                onPlayPause: () {},
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.skip_previous), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(find.byIcon(Icons.skip_next), findsOneWidget);
    });

    testWidgets('isPlaying=true 时显示 pause 图标，隐藏 play_arrow', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: true,
                onPlayPause: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.pause), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsNothing);
    });

    testWidgets('null 回调时按钮仍能渲染不崩溃', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(isPlaying: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expect(find.byIcon(Icons.skip_previous), findsOneWidget);
      expect(find.byIcon(Icons.skip_next), findsOneWidget);
    });
  });

  group('MD3ETransportRow 交互', () {
    testWidgets('点击 play 立即调用 onPlayPause 回调', (tester) async {
      bool playCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPlayPause: () => playCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.play_arrow));
      // play 是弹性回弹动画，需要 pumpAndSettle 让动画结束
      await tester.pumpAndSettle();
      expect(playCalled, isTrue);
    });

    testWidgets('点击 next 立即调用 onNext 回调（动画结束后）', (tester) async {
      bool nextCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onNext: () => nextCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.skip_next));
      await tester.pumpAndSettle();
      expect(nextCalled, isTrue);
    });

    testWidgets('点击 previous 立即调用 onPrevious 回调（动画结束后）', (tester) async {
      bool prevCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () => prevCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.skip_previous));
      await tester.pumpAndSettle();
      expect(prevCalled, isTrue);
    });
  });

  group('MD3ETransportRow 动画锁定', () {
    testWidgets('toNext 动画进行中尝试再次点击应被忽略', (tester) async {
      int nextCallCount = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onNext: () => nextCallCount++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 第一次点击 next：用 startGesture 精确控制指针，模拟按下后立即松开
      final TestGesture gesture1 = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.skip_next)),
      );
      await gesture1.up();
      // 此时动画已启动（_isAnimating == true），但仅推进 1 帧（< 1ms），
      // _controller.value 远未到 0.5，回调尚未触发
      await tester.pump();
      expect(nextCallCount, 0,
          reason: 'phase2 末段（_controller.value >= 0.5）才触发回调');

      // 第二次点击 next（动画进行中）应被锁定
      await tester.tap(find.byIcon(Icons.skip_next), warnIfMissed: false);
      await tester.pump();

      // 推进 50ms 验证第二次点击被锁定
      await tester.pump(const Duration(milliseconds: 50));
      // _controller.value ≈ 50/350 ≈ 0.14，< 0.5，回调仍未触发
      // 第二次点击被锁定，nextCallCount 仍为 0
      expect(nextCallCount, 0,
          reason: '动画进行中（_controller.value < 0.5），第二次点击被锁定');
      // 手动 pump 到 phase2 末段（_controller.value >= 0.5）
      // 总动画时长 350ms，phase2 末段约 175ms，再推进 150ms 达到 200ms
      await tester.pump(const Duration(milliseconds: 150));
      // _controller.value ≈ 200/350 ≈ 0.57，回调触发，nextCallCount = 1
      expect(nextCallCount, 1, reason: 'phase2 末段触发一次 onNext 回调');
      // pump 到动画结束
      await tester.pumpAndSettle();
      expect(nextCallCount, 1, reason: '总共只调用一次 onNext');
    });

    testWidgets('next 动画完成后 onNext 回调被调用', (tester) async {
      bool nextCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onNext: () => nextCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.skip_next));
      await tester.pumpAndSettle();
      expect(nextCalled, isTrue);
    });

    testWidgets('toPrev 动画完成后 onPrevious 回调被调用', (tester) async {
      bool prevCalled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () => prevCalled = true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.skip_previous));
      await tester.pumpAndSettle();
      expect(prevCalled, isTrue);
    });
  });

  group('MD3ETransportRow 切歌后按钮身份', () {
    // Stack 几何（默认 sideButtonSize=56, playButtonSize=72, spacing=8）：
    //   totalWidth = 56 + 8 + 72 + 8 + 56 = 200
    //   _prevLeft = 0   (中心 x=28)
    //   _playLeft = 64  (中心 x=100)
    //   _nextLeft = 144 (中心 x=172)
    //   Stack 中心 = 100
    //   _prevLeft 中心 x 偏移 = -72
    //   _playLeft 中心 x 偏移 = 0
    //   _nextLeft 中心 x 偏移 = +72
    Offset _slotOffset(int dx, Offset stackCenter) => stackCenter + Offset(dx.toDouble(), 0);

    testWidgets('toNext 完成后：_prevLeft 触发 onPrevious，_playLeft 触发 onPlayPause，_nextLeft 触发 onNext', (tester) async {
      int prev = 0, play = 0, next = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () => prev++,
                onPlayPause: () => play++,
                onNext: () => next++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 触发 toNext
      await tester.tap(find.byIcon(Icons.skip_next));
      await tester.pumpAndSettle();
      expect(next, 1, reason: '首次 onNext');

      final stackCenter = tester.getCenter(find.byType(MD3ETransportRow));

      // 点击 _prevLeft 位置（已被原 play 接管，应触发 onPrevious）
      await tester.tapAt(_slotOffset(-72, stackCenter));
      await tester.pumpAndSettle();
      expect(prev, 1, reason: 'settledToNext 后 _prevLeft 应触发 onPrevious');
      expect(play, 0);
      expect(next, 1);

      // 点击 _playLeft 位置（已被原 next 接管，应触发 onPlayPause）
      await tester.tapAt(_slotOffset(0, stackCenter));
      await tester.pumpAndSettle();
      expect(play, 1, reason: 'settledToNext 后 _playLeft 应触发 onPlayPause');
      expect(prev, 1);
      expect(next, 1);

      // 点击 _nextLeft 位置（新 next，应触发 onNext）
      await tester.tapAt(_slotOffset(72, stackCenter));
      await tester.pumpAndSettle();
      expect(next, 2, reason: 'settledToNext 后 _nextLeft 应触发 onNext');
    });

    testWidgets('toPrev 完成后：_prevLeft 触发 onPrevious，_playLeft 触发 onPlayPause，_nextLeft 触发 onNext', (tester) async {
      int prev = 0, play = 0, next = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () => prev++,
                onPlayPause: () => play++,
                onNext: () => next++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 触发 toPrev
      await tester.tap(find.byIcon(Icons.skip_previous));
      await tester.pumpAndSettle();
      expect(prev, 1, reason: '首次 onPrevious');

      final stackCenter = tester.getCenter(find.byType(MD3ETransportRow));

      // 点击 _prevLeft 位置（新 prev，应触发 onPrevious）
      await tester.tapAt(_slotOffset(-72, stackCenter));
      await tester.pumpAndSettle();
      expect(prev, 2, reason: 'settledToPrev 后 _prevLeft 应触发 onPrevious');
      expect(play, 0);
      expect(next, 0);

      // 点击 _playLeft 位置（已被原 prev 接管，应触发 onPlayPause）
      await tester.tapAt(_slotOffset(0, stackCenter));
      await tester.pumpAndSettle();
      expect(play, 1, reason: 'settledToPrev 后 _playLeft 应触发 onPlayPause');

      // 点击 _nextLeft 位置（已被原 play 接管，应触发 onNext）
      await tester.tapAt(_slotOffset(72, stackCenter));
      await tester.pumpAndSettle();
      expect(next, 1, reason: 'settledToPrev 后 _nextLeft 应触发 onNext');
    });
  });

  group('MD3ETransportRow 切歌后按压反馈', () {
    // 查找指定 left 值的 Positioned 内的 Material
    Material _materialAtLeft(WidgetTester tester, double left) {
      return tester.widget<Material>(
        find.descendant(
          of: find.byWidgetPredicate(
            (w) => w is Positioned && w.left == left,
          ),
          matching: find.byType(Material),
        ),
      );
    }

    testWidgets('settledToNext 后按下新 next slot（_nextLeft）有按压反馈（颜色变化）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到 settledToNext 状态
      await tester.tap(find.byIcon(Icons.skip_next));
      await tester.pumpAndSettle();

      final stackCenter = tester.getCenter(find.byType(MD3ETransportRow));
      final colorBefore = _materialAtLeft(tester, 144).color;

      // 按下 _nextLeft 位置
      final gesture = await tester.startGesture(
        stackCenter + const Offset(72, 0),
      );
      // pump 多帧：先让 onTapDown 触发 setState，再让 _pressController forward
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final colorDuring = _materialAtLeft(tester, 144).color;

      expect(colorDuring, isNot(equals(colorBefore)),
          reason: '按下时 _buildNewNextPositioned 的 Material color 应变化（按压反馈）');

      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('settledToPrev 后按下新 prev slot（_prevLeft）有按压反馈（颜色变化）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到 settledToPrev 状态
      await tester.tap(find.byIcon(Icons.skip_previous));
      await tester.pumpAndSettle();

      final stackCenter = tester.getCenter(find.byType(MD3ETransportRow));
      final colorBefore = _materialAtLeft(tester, 0).color;

      // 按下 _prevLeft 位置
      final gesture = await tester.startGesture(
        stackCenter + const Offset(-72, 0),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      final colorDuring = _materialAtLeft(tester, 0).color;

      expect(colorDuring, isNot(equals(colorBefore)),
          reason: '按下时 _buildNewPrevPositioned 的 Material color 应变化（按压反馈）');

      await gesture.up();
      await tester.pumpAndSettle();
    });
  });

  // 传输行按压方向回归测试
  //
  // 验证用户反馈修正：
  // 1. 按下中央 play/pause：中央按钮扩大（存在 scale > 1.0 的 Transform），
  //    相邻按钮被挤压（scale < 1.0）
  // 2. 按下侧键（next/prev）：保持旧的"按压下沉"反馈（无任何扩大）
  // 修复前的现状是中央按下去整体缩到 0.92，本组第一条必失败。
  group('MD3ETransportRow 按压方向', () {
    Widget harness() => MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: true,
                onPrevious: () {},
                onPlayPause: () {},
                onNext: () {},
              ),
            ),
          ),
        );

    // 收集行内所有 Transform.scale 的缩放值
    double maxScale(WidgetTester tester, Finder row) {
      return tester
          .widgetList<Transform>(
            find.descendant(of: row, matching: find.byType(Transform)),
          )
          .map((t) => t.transform.getMaxScaleOnAxis())
          .reduce(max);
    }

    testWidgets('按下 play/pause 时中央按钮扩大而非缩小', (tester) async {
      final row = find.byType(MD3ETransportRow);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      final gesture = await tester.startGesture(tester.getCenter(row));
      // 必须先空 pump 一次再推进时间：onTapDown 是由 TapGestureRecognizer 的
      // 100ms 按压截止定时器派发的，空 pump 让该定时器先落地，
      // 随后的 150ms 才推进 _pressController（缺这一步读到的是未起按压的 1.0）
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150)); // 按下反馈落定

      expect(
        maxScale(tester, row),
        greaterThan(1.0),
        reason: '中央播放键按下应扩大（向两边挤压），而不是缩小',
      );

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 500)); // playBounce 收敛
      await tester.pumpAndSettle();
    });

    testWidgets('按下侧键 next 保持按压下沉（不扩大）', (tester) async {
      final row = find.byType(MD3ETransportRow);
      await tester.pumpWidget(harness());
      await tester.pumpAndSettle();

      final center = tester.getCenter(row);
      // next slot 中心：_nextLeft(144) + sideButtonSize/2(28) = 172，
      // 相对 Stack 中心(100) 即 +72；取 +78 仍落在 next 的 144~200 区间内
      final gesture = await tester.startGesture(
        Offset(center.dx + 78, center.dy),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(
        maxScale(tester, row),
        lessThanOrEqualTo(1.0),
        reason: '侧键按下应保持旧的 0.92 下沉反馈，不应有任何扩大',
      );

      await gesture.up();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    });
  });

  group('MD3ETransportRow 播放键按压缩圆角（空间弹簧）', () {
    double radiusOf(WidgetTester tester, IconData icon) {
      final Material material = tester.widget<Material>(
        find
            .ancestor(
              of: find.byIcon(icon),
              matching: find.byWidgetPredicate(
                (w) => w is Material && w.shape is RoundedRectangleBorder,
              ),
            )
            .first,
      );
      final RoundedRectangleBorder shape =
          material.shape! as RoundedRectangleBorder;
      return (shape.borderRadius as BorderRadius).topLeft.x;
    }

    testWidgets('静止 50% 正圆；按下弹簧过渡到约 30%，松开回弹到 50%', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MD3ETransportRow(
                isPlaying: false,
                onPrevious: () {},
                onPlayPause: () {},
                onNext: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 静止：中央播放键 50%（72dp → 36dp 正圆），侧键仍是 8dp 圆角矩形。
      expect(radiusOf(tester, Icons.play_arrow), closeTo(36, 0.01));
      expect(radiusOf(tester, Icons.skip_previous), 8);
      expect(radiusOf(tester, Icons.skip_next), 8);

      final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.play_arrow)),
      );
      await tester.pump();
      // 按下后 220ms（空间弹簧已到 30% 附近，允许轻微过冲）。
      await tester.pump(const Duration(milliseconds: 220));
      final double pressed = radiusOf(tester, Icons.play_arrow);
      expect(pressed, closeTo(21.6, 1.2), reason: '按下应过渡到 30%（72×0.3=21.6）');
      expect(pressed, lessThan(36));
      // 侧键不受播放键按压圆角影响。
      expect(radiusOf(tester, Icons.skip_previous), 8);

      await gesture.up();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(radiusOf(tester, Icons.play_arrow), closeTo(36, 0.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets('减弱动态效果：按下直接落 30%，不跑弹簧过渡', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: MD3ETransportRow(
                  isPlaying: false,
                  onPlayPause: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.play_arrow)),
      );
      await tester.pump();
      expect(radiusOf(tester, Icons.play_arrow), closeTo(21.6, 0.01));
      await gesture.up();
      await tester.pump();
      expect(radiusOf(tester, Icons.play_arrow), closeTo(36, 0.01));
    });
  });
}
