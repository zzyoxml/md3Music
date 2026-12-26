import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/widgets/m3e_container_transform.dart';

void main() {
  testWidgets('壁纸模式下容器转场背景透明', (tester) async {
    late Color result;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(scaffoldBackgroundColor: Colors.transparent),
      home: Builder(
        builder: (context) {
          result = wallpaperAwareTransitionColor(context, Colors.white);
          return const SizedBox();
        },
      ),
    ));

    expect(result, Colors.transparent);
  });

  testWidgets('未开启壁纸时容器转场沿用原背景色', (tester) async {
    const fallback = Colors.white;
    late Color result;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(scaffoldBackgroundColor: Colors.black),
      home: Builder(
        builder: (context) {
          result = wallpaperAwareTransitionColor(context, fallback);
          return const SizedBox();
        },
      ),
    ));

    expect(result, fallback);
  });

  testWidgets('普通 push 结束后内容保持可见（不因返回进度反向计算变白屏）', (
    tester,
  ) async {
    final sourceKey = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => GestureDetector(
                key: sourceKey,
                onTap: () => m3eOpenContainerTransform(
                  context: context,
                  sourceKey: sourceKey,
                  closedColor: Colors.white,
                  openColor: Colors.white,
                  closedRadius: BorderRadius.circular(20),
                  pageBuilder: (_) =>
                      const Scaffold(body: Center(child: Text('识曲页'))),
                ),
                child: const Text('打开识曲'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开识曲'));
    await tester.pumpAndSettle();

    expect(find.text('识曲页'), findsOneWidget);
    final fade = tester.widget<FadeTransition>(
      find.ancestor(
        of: find.text('识曲页'),
        matching: find.byType(FadeTransition),
      ).first,
    );
    expect(fade.opacity.value, closeTo(1.0, 0.001));
  });
}
