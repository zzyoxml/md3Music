import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/custom_font_loader.dart';

void main() {
  const names = [
    CustomFontLoader.appUiFontFileName,
    CustomFontLoader.lyricFontFileName,
    CustomFontLoader.md3LyricFontFileName,
  ];

  test('各功能的字体前缀互不包含', () {
    final prefixes = names.map(CustomFontLoader.fontFilePrefix).toList();
    for (final a in prefixes) {
      for (final b in prefixes) {
        if (!identical(a, b)) expect(b.startsWith(a), isFalse);
      }
    }
  });

  test('清理旧字体时保留其他功能与刚选的字体', () async {
    final dir = await Directory.systemTemp.createTemp('font_loader_test');
    addTearDown(() => dir.delete(recursive: true));
    String path(String name) => '${dir.path}${Platform.pathSeparator}$name';
    for (final name in [
      'lyric_font_1.ttf',
      'lyric_font_2.ttf',
      'md3_lyric_font_1.ttf',
      'app_ui_font_1.otf',
      'user_custom_1.ttf',
    ]) {
      await File(path(name)).writeAsString('x');
    }

    await CustomFontLoader.removeOtherFontFiles(
      dir,
      keepPath: path('lyric_font_2.ttf'),
      prefix: CustomFontLoader.fontFilePrefix(
        CustomFontLoader.lyricFontFileName,
      ),
    );

    final left = dir
        .listSync()
        .map((e) => e.path.split(Platform.pathSeparator).last)
        .toSet();
    expect(left, {
      'lyric_font_2.ttf',
      'md3_lyric_font_1.ttf',
      'app_ui_font_1.otf',
      'user_custom_1.ttf',
    });
  });
}
