// test/widgets/m3e_shape_clip_test.dart
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';

import 'package:md3music/widgets/m3e_shape_clip.dart';

Widget _host({required Widget child}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Center(
        child: SizedBox(width: 56, height: 56, child: child),
      ),
    );

void main() {
  testWidgets('用指定 Shapes 轮廓裁剪，且不是圆角矩形', (tester) async {
    await tester.pumpWidget(_host(
      child: m3eShapeClip(
        Shapes.c4SidedCookie,
        child: const SizedBox.expand(),
      ),
    ));

    final clip = tester.widget<ClipPath>(find.byType(ClipPath));
    expect(clip.clipper, isA<M3EClipper>());
    expect((clip.clipper! as M3EClipper).shape, Shapes.c4SidedCookie);

    // cookie 的四个角是凹进去的：轮廓包围盒仍是 56×56，但面积明显小于矩形。
    final path = clip.clipper!.getClip(const Size(56, 56));
    final rect = Rect.fromLTWH(0, 0, 56, 56);
    expect(path.getBounds().width, closeTo(56, 0.5));
    expect(path.contains(const Offset(1, 1)), isFalse);
    expect(path.contains(const Offset(28, 28)), isTrue);
    expect(path.contains(rect.center), isTrue);
  });

  testWidgets('轮廓外的点击不命中子控件', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(
      child: m3eShapeClip(
        Shapes.sunny,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: const SizedBox.expand(),
        ),
      ),
    ));

    // 正方形左上角落在 sunny 的瓣间凹口里，点不到。
    await tester.tapAt(tester.getTopLeft(find.byType(ClipPath)) +
        const Offset(1, 1));
    expect(taps, 0, reason: '形状外必须点不到；否则等于没裁');

    await tester.tapAt(tester.getCenter(find.byType(ClipPath)));
    expect(taps, 1);
  });
}
