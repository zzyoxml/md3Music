import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/gapless_skip_notice_controller.dart';

void main() {
  test('formats skipped silence to one decimal second', () {
    expect(formatGaplessSkipNotice(Duration.zero), '');
    expect(formatGaplessSkipNotice(const Duration(milliseconds: 49)), '');
    expect(
      formatGaplessSkipNotice(const Duration(milliseconds: 50)),
      '跳过 0.1 秒',
    );
    expect(
      formatGaplessSkipNotice(const Duration(milliseconds: 345)),
      '跳过 0.3 秒',
    );
    expect(
      formatGaplessSkipNotice(const Duration(milliseconds: 350)),
      '跳过 0.4 秒',
    );
    expect(
      formatGaplessSkipNotice(const Duration(milliseconds: 1234)),
      '跳过 1.2 秒',
    );
  });

  test('shows each notice for 3.2 seconds and restarts on a new skip', () {
    fakeAsync((async) {
      final controller = GaplessSkipNoticeController.instance;
      controller.hide();

      controller.show(const Duration(milliseconds: 300));
      final firstSerial = controller.value!.serial;
      async.elapse(const Duration(milliseconds: 1000));
      expect(controller.value, isNotNull);

      // Same value must still create a new notice and reset the timer.
      controller.show(const Duration(milliseconds: 300));
      expect(controller.value!.serial, greaterThan(firstSerial));
      async.elapse(const Duration(milliseconds: 3199));
      expect(controller.value, isNotNull);
      async.elapse(const Duration(milliseconds: 1));
      expect(controller.value, isNull);
      controller.hide();
    });
  });
}
