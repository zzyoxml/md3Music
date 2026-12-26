import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/utils/landscape_immersive.dart';

void main() {
  Future<List<Object?>> modesFor(
    WidgetTester tester, {
    required Size size,
    required bool isPad,
  }) async {
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final modes = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method.startsWith('SystemChrome.setEnabledSystemUI')) {
        modes.add(call.arguments);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    applyImmersiveForOrientation(isPad: isPad);
    await tester.pump();
    return modes;
  }

  const immersive = 'SystemUiMode.immersiveSticky';
  const edgeToEdge = 'SystemUiMode.edgeToEdge';

  testWidgets('平板横竖屏都保留状态栏', (tester) async {
    for (final size in const [Size(2560, 1600), Size(1600, 2560)]) {
      final modes = await modesFor(tester, size: size, isPad: true);
      expect(modes, isNot(contains(immersive)));
      expect(modes.last, edgeToEdge);
      expect(playerLandscapeImmersiveNeeded(isPad: true), isFalse);
    }
  });

  testWidgets('手机横屏仍隐藏状态栏，关闭开关后保留', (tester) async {
    addTearDown(() => kLandscapeImmersiveEnabled = true);
    const size = Size(2400, 1080);
    expect(await modesFor(tester, size: size, isPad: false), [immersive]);
    kLandscapeImmersiveEnabled = false;
    expect((await modesFor(tester, size: size, isPad: false)).last, edgeToEdge);
  });
}
