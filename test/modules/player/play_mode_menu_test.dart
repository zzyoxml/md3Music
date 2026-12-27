import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/modules/player/play_mode_menu.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:material_ui/material_ui.dart';

class _FakePlayer extends Fake with ChangeNotifier implements PlayerProvider {
  @override
  PlayerPlayMode currentPlayMode = PlayerPlayMode.off;
  final List<PlayerPlayMode> picked = [];
  int cycles = 0;

  @override
  Future<void> selectPlayMode(PlayerPlayMode target) async =>
      picked.add(target);

  @override
  Future<void> cyclePlayMode() async => cycles++;
}

void main() {
  late _FakePlayer player;
  final button = find.byKey(const ValueKey('mode-button'));
  final list = find.text('随机播放');

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('kupod_musicdisk/haptics'),
          (_) async => true,
        );
  });

  Future<void> pump(
    WidgetTester tester, {
    Size size = const Size(400, 800),
    VoidCallback? onDrag,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    player = _FakePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GestureDetector(
            onVerticalDragUpdate: (_) => onDrag?.call(),
            child: Align(
              alignment: const Alignment(-0.9, 0.8),
              child: PlayModeMenu(
                player: player,
                builder: (_, _) => InkWell(
                  key: const ValueKey('mode-button'),
                  onTap: player.cyclePlayMode,
                  child: const SizedBox.square(dimension: 48),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<TestGesture> hold(WidgetTester tester) async {
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(list, findsOneWidget);
    return gesture;
  }

  testWidgets('短按照舊循環切換，不開清單', (tester) async {
    await pump(tester);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(player.cycles, 1);
    expect(list, findsNothing);
  });

  testWidgets('長按不放，滑到目標放開即選，且不帶動頁面拖曳', (tester) async {
    var drags = 0;
    await pump(tester, onDrag: () => drags++);
    final gesture = await hold(tester);
    expect(
      tester.getRect(find.text('不循环')).bottom,
      lessThan(tester.getRect(button).top),
      reason: '清單在手指上方展開',
    );
    await gesture.moveTo(tester.getCenter(find.text('单曲循环')));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(list));
    await tester.pump();
    expect(player.picked, isEmpty, reason: '放開前不切換');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.picked, [PlayerPlayMode.shuffle]);
    expect(player.cycles, 0);
    expect(drags, 0);
    expect(list, findsNothing);
  });

  testWidgets('原地放開時清單留著，可以再點選', (tester) async {
    await pump(tester);
    await (await hold(tester)).up();
    await tester.pumpAndSettle();
    expect(player.picked, isEmpty);
    await tester.tap(find.text('心动模式'));
    await tester.pumpAndSettle();
    expect(player.picked, [PlayerPlayMode.heartbeat]);
    expect(list, findsNothing);
  });

  testWidgets('電腦：滑鼠右鍵打開清單後點選', (tester) async {
    await pump(tester);
    await tester.tap(button, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(player.cycles, 0);
    await tester.tap(find.text('列表循环'));
    await tester.pumpAndSettle();
    expect(player.picked, [PlayerPlayMode.all]);
  });

  testWidgets('滑出清單放開不選，點外面關閉', (tester) async {
    await pump(tester);
    final gesture = await hold(tester);
    await gesture.moveTo(tester.getCenter(list));
    await gesture.moveTo(const Offset(390, 10));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.picked, isEmpty);
    await tester.tapAt(const Offset(390, 10));
    await tester.pumpAndSettle();
    expect(list, findsNothing);
  });

  testWidgets('橫向矮螢幕：清單蓋住按鈕時，原地放開不會誤選', (tester) async {
    await pump(tester, size: const Size(800, 320));
    final gesture = await hold(tester);
    await gesture.moveBy(const Offset(3, 3));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(player.picked, isEmpty);
    expect(list, findsOneWidget);
  });

  testWidgets('返回時先關清單；沒有清單就交還頁面', (tester) async {
    await pump(tester);
    expect(PlayModeMenu.closeIfOpen(), isFalse);
    await (await hold(tester)).up();
    expect(PlayModeMenu.closeIfOpen(), isTrue);
    await tester.pumpAndSettle();
    expect(list, findsNothing);
    expect(PlayModeMenu.closeIfOpen(), isFalse);
  });

  testWidgets('方向鍵從目前模式開始移動，確認鍵選取', (tester) async {
    await pump(tester);
    await (await hold(tester)).up();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(player.picked, [PlayerPlayMode.all]);
  });
}
