import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/app_toast.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows Toast 走 SnackBar 消息流并传递时长', () async {
    final received = <DesktopSnackMessage>[];
    final subscription = desktopSnackMessages.listen(received.add);
    addTearDown(subscription.cancel);

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    showToast('已保存');
    showToast('稍后重试', long: true);
    await Future<void>.delayed(Duration.zero);

    expect(received.map((m) => m.text), ['已保存', '稍后重试']);
    expect(received.map((m) => m.long), [false, true]);
  });
}
