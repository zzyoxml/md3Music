import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/desktop_lyric_service.dart';

void main() {
  group('desktop lyric secondary text', () {
    test('单行模式不发送第二行', () {
      expect(
        desktopLyricSecondaryText(
          doubleLine: false,
          currentTranslation: '当前句翻译',
          nextLine: '下一句原文',
        ),
        '',
      );
    });

    test('有当前句翻译时优先显示翻译', () {
      expect(
        desktopLyricSecondaryText(
          doubleLine: true,
          currentTranslation: '此刻只想见你',
          nextLine: '下一句原文',
        ),
        '此刻只想见你',
      );
    });

    test('翻译为空或仅空白时回退下一句原文', () {
      expect(
        desktopLyricSecondaryText(
          doubleLine: true,
          currentTranslation: '',
          nextLine: '下一句原文',
        ),
        '下一句原文',
      );
      expect(
        desktopLyricSecondaryText(
          doubleLine: true,
          currentTranslation: '   ',
          nextLine: '下一句原文',
        ),
        '下一句原文',
      );
    });

    test('没有翻译也没有下一句时第二行为空', () {
      expect(
        desktopLyricSecondaryText(
          doubleLine: true,
          currentTranslation: '',
          nextLine: '',
        ),
        '',
      );
    });
  });
}
