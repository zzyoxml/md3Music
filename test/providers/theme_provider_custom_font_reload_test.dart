import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/custom_font_loader.dart';
import 'package:md3music/core/services/windows_default_font.dart';
import 'package:md3music/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 自定义字体同路径重载必须调用真实 ThemeProvider 与 FontLoader。
/// Windows 会覆盖同一个 user_custom 文件，因此路径相等不能成为短路条件。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late ThemeProvider theme;
  late List<int> fontBytes;

  Future<String> installFont(String name) async {
    final file = File('${tempDir.path}${Platform.pathSeparator}$name.ttf');
    await file.writeAsBytes(fontBytes, flush: true);
    return file.path;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    fontBytes = File('test/fixtures/fonts/Roboto.ttf').readAsBytesSync();
    tempDir = Directory.systemTemp.createTempSync('custom-font-reload-');
    theme = ThemeProvider();
    await theme.windowsSettingsReady;
    await theme.setFontSource(FontSource.custom);
  });

  tearDown(() async {
    theme.dispose();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('相同路径连续设置两次会重新注册并通知两次', () async {
    final path = await installFont('user_custom');
    var notifications = 0;
    theme.addListener(() => notifications++);

    await theme.setCustomFontPath(path);
    final firstFamily = theme.effectiveFontFamily;
    expect(firstFamily, startsWith(CustomFontLoader.customFontFamily));
    expect(theme.customFontPath, path);
    expect(notifications, 1);

    await theme.setCustomFontPath(path);
    expect(theme.effectiveFontFamily, isNot(firstFamily));
    expect(theme.effectiveFontFamily, startsWith(CustomFontLoader.customFontFamily));
    expect(notifications, 2, reason: '同路径覆盖字体内容后也必须重建界面');
  });

  test('连续换三个路径会注册三个新字体族', () async {
    final families = <String?>[];
    for (final name in ['a_1', 'b_2', 'c_3']) {
      await theme.setCustomFontPath(await installFont(name));
      families.add(theme.effectiveFontFamily);
    }

    expect(families.every((family) => family != null), isTrue);
    expect(families.toSet(), hasLength(3));
    expect(theme.customFontPath, endsWith('c_3.ttf'));
  });

  test('传 null 清空路径并回退平台默认字体', () async {
    await theme.setCustomFontPath(await installFont('user_custom'));
    expect(theme.effectiveFontFamily, startsWith(CustomFontLoader.customFontFamily));

    await theme.setCustomFontPath(null);
    expect(theme.customFontPath, isNull);
    expect(theme.effectiveFontFamily, WindowsDefaultFont.loadedFamily);
  });
}
