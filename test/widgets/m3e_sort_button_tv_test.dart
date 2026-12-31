import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/build_flags.dart';
import 'package:md3music/widgets/m3e_sort_sheet.dart';

void main() {
  testWidgets('TV 工具栏样式：排序按钮有 40×40 圆角矩形底', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: M3ESortButton<String>(
              tooltip: '排序',
              tvToolbarStyle: true,
              options: const [
                (value: 'a', label: 'A'),
                (value: 'b', label: 'B'),
              ],
              current: 'a',
              onPicked: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final box = tester.widget<AnimatedContainer>(find.byType(AnimatedContainer));
    expect(tester.getSize(find.byType(AnimatedContainer)), const Size(40, 40));
    final decoration = box.decoration as BoxDecoration?;
    expect(decoration?.borderRadius, BorderRadius.circular(12));
  }, skip: !kTvBuild);
}