import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:md3music/modules/share/share_card_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ShareCardExporter.safeFileName', () {
    test('保留中文并把各平台非法字符替换为下划线', () {
      expect(
        ShareCardExporter.safeFileName('晴天:周杰伦/叶惠美*?"<>|'),
        '晴天_周杰伦_叶惠美______.png',
      );
    });

    test('折叠空白、去掉末尾点与空格，空名回退 fallback', () {
      expect(
        ShareCardExporter.safeFileName('  歌名   艺术家 . . '),
        '歌名 艺术家.png',
      );
      expect(ShareCardExporter.safeFileName('   ...  '), 'share.png');
      expect(
        ShareCardExporter.safeFileName('', fallback: 'card', extension: 'jpg'),
        'card.jpg',
      );
    });

    test('超过 64 个字符截断后仍带扩展名', () {
      final name = ShareCardExporter.safeFileName('歌' * 80);
      expect(name.length, 64 + 4);
      expect(name.endsWith('.png'), isTrue);
    });
  });

  testWidgets('capturePng 把 RepaintBoundary 渲染为 PNG 字节', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: const SizedBox(
              width: 120,
              height: 80,
              child: ColoredBox(color: Color(0xFF3366CC)),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final future = ShareCardExporter.capturePng(key, pixelRatio: 2);
    await tester.pump();
    final bytes = await tester.runAsync(() => future);

    expect(bytes, isNotNull);
    expect(bytes!.length, greaterThan(8));
    // PNG magic number
    expect(
      bytes.sublist(0, 8),
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    );
  });

  testWidgets('capturePng 对未挂载的 key 抛 StateError', (tester) async {
    final key = GlobalKey();
    final future = ShareCardExporter.capturePng(key);
    final expectation = expectLater(future, throwsA(isA<StateError>()));
    await tester.pump();
    await expectation;
  });
}