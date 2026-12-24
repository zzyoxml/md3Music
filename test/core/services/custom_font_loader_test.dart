import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/custom_font_loader.dart';

void main() {
  group('自定义字体落盘文件名', () {
    const names = [
      CustomFontLoader.appUiFontFileName,
      CustomFontLoader.lyricFontFileName,
      CustomFontLoader.md3LyricFontFileName,
      CustomFontLoader.lyricsShareFontFileName,
    ];

    String prefixOf(String fileName) =>
        fileName.replaceFirst(RegExp(r'\.(ttf|otf)$', caseSensitive: false), '');

    test('全局界面、AM 歌词、MD3 歌词、分享卡片使用不同文件名', () {
      expect(names.toSet().length, names.length);
    });

    test('各文件名去掉扩展名后的前缀互不为前缀，清理旧字体时不会误删', () {
      final prefixes = names.map(prefixOf).toList();
      for (var i = 0; i < prefixes.length; i++) {
        for (var j = 0; j < prefixes.length; j++) {
          if (i == j) continue;
          expect(
            prefixes[j].startsWith(prefixes[i]),
            isFalse,
            reason: '${prefixes[j]} 不应以 ${prefixes[i]} 开头',
          );
        }
      }
    });
  });
}
