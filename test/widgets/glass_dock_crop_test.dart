import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/glass/glass_dock_crop.dart';

/// 被测子树的固定尺寸，便于断言「布局占位」与「可见绘制窗」分离。
const double _natural = 91;

Widget _host({
  required double slotHeight,
  double bottomRoom = 28,
  double topRoom = 12,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: GlassDockCrop(
          slotHeight: slotHeight,
          naturalHeight: _natural,
          width: 360,
          bottomRoom: bottomRoom,
          topRoom: topRoom,
          child: const SizedBox(
            width: 360,
            height: _natural,
            child: ColoredBox(
              color: Color(0xFF00FF00),
              child: SizedBox.expand(),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 可见绘制窗（Stack 的紧约束盒）。
Finder _visibleWindow() => find
    .descendant(
      of: find.byType(GlassDockCrop),
      matching: find.byType(Stack),
    )
    .first;

void main() {
  testWidgets('布局占位 = slotHeight（不撑高，避免挤压上方工具栏）', (tester) async {
    await tester.pumpWidget(_host(slotHeight: 70));
    final Size size = tester.getSize(find.byType(GlassDockCrop));
    expect(size.height, 70, reason: 'GlassDockCrop 自身必须只占槽位高');
    expect(size.width, 360);
  });

  testWidgets('可见绘制窗 = 上余量 + 槽位 + 下余量（投影不被切）', (tester) async {
    await tester.pumpWidget(_host(slotHeight: 70, bottomRoom: 28, topRoom: 12));
    final Size win = tester.getSize(_visibleWindow());
    expect(win.height, 12 + 70 + 28,
        reason: '可见窗必须容纳上余量 + 槽位 + 下余量');
  });

  testWidgets('可见窗上移了 topRoom：上缘越过槽位顶、下缘低于槽位底', (tester) async {
    await tester.pumpWidget(_host(slotHeight: 70, topRoom: 12, bottomRoom: 28));
    final Rect crop = tester.getRect(find.byType(GlassDockCrop));
    final Rect win = tester.getRect(_visibleWindow());
    expect(win.top, crop.top - 12, reason: '窗口上缘应上移 topRoom');
    expect(win.bottom, greaterThan(crop.bottom), reason: '窗口下缘应低于槽位底');
  });

  testWidgets('Dock 本体仍贴槽位顶（静态位置不变）', (tester) async {
    await tester.pumpWidget(_host(slotHeight: 70, topRoom: 12));
    final Rect crop = tester.getRect(find.byType(GlassDockCrop));
    // Dock 子树是 ColoredBox 那层，经 Stack 的 top 偏移后应回到槽位顶。
    final Rect body = tester.getRect(
      find.descendant(
        of: find.byType(GlassDockCrop),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(body.top, crop.top,
        reason: 'translate 与 Stack 偏移必须互相抵消，Dock 顶仍对齐槽位顶');
  });

  testWidgets('bottomRoom/topRoom 为 0 时退化回严格槽位裁剪（无回归）', (tester) async {
    await tester.pumpWidget(_host(slotHeight: 70, bottomRoom: 0, topRoom: 0));
    final Size win = tester.getSize(_visibleWindow());
    expect(win.height, 70, reason: '余量为 0 时可见窗等于槽位高');
  });
}
