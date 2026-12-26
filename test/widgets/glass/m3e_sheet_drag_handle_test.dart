import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/glass/glass_mode.dart';
import 'package:kupod_musicdisk/widgets/glass/glass_sheet.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:material_ui/material_ui.dart';

/// 把手只由 M3EBottomSheet 畫一次：外層 modal 若也畫，彈窗上方會多出
/// 一條浮空把手與 48dp 的透明空帶。
void main() {
  setUp(() => kLiquidGlassEnabled.value = false);

  testWidgets('M3E 彈窗的把手不會重複，外層沒有多餘空帶', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showGlassM3EModalSheet<void>(
              context: context,
              showDragHandle: true,
              builder: (_) => const SizedBox(height: 120, child: Text('內容')),
            ),
            child: const Text('開啟'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    final outer = tester.widget<BottomSheet>(find.byType(BottomSheet));
    expect(outer.showDragHandle, isFalse);
    expect(
      tester.widget<M3EBottomSheet>(find.byType(M3EBottomSheet)).showDragHandle,
      isTrue,
    );
    expect(
      tester.getTopLeft(find.byType(M3EBottomSheet)).dy,
      tester.getTopLeft(find.byType(BottomSheet)).dy,
    );
  });
}
