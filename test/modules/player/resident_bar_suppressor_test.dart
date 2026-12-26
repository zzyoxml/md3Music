import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/layout/covered_navigation.dart';
import 'package:kupod_musicdisk/modules/player/secondary_mini_player.dart';

/// 设置类页面不放播放器：[ResidentBarSuppressor] 挂载期间，所在 tab 被标记。
void main() {
  Widget page(int n, {String tab = 'a'}) => ShellTabScope(
    tabId: tab,
    child: Column(
      children: [
        for (var i = 0; i < n; i++)
          const ResidentBarSuppressor(child: SizedBox.shrink()),
      ],
    ),
  );

  testWidgets('按 tab 标记；多个同类页面全部离开才解除', (tester) async {
    await tester.pumpWidget(page(2));
    expect(ResidentBarSuppressor.suppresses('a'), isTrue);
    expect(ResidentBarSuppressor.suppresses('b'), isFalse);
    await tester.pumpWidget(page(1));
    expect(ResidentBarSuppressor.suppresses('a'), isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(ResidentBarSuppressor.suppresses('a'), isFalse);
  });
}
