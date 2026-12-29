// 桌面图标包一致性：Dart 侧目录必须与原生 alias 表、清单、预览资产一一对应。
//
// 任一处漏改都会让用户点了图标没反应（通道报未知模式）或设置页显示空白格，
// 这里把三处同步关系钉在测试里。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/services/app_icon_service.dart';

void main() {
  final root = Directory.current.path.replaceAll(r'\', '/');

  test('图标目录非空、mode 唯一、含默认图标', () {
    expect(AppIconService.variants, isNotEmpty);
    final modes = AppIconService.variants.map((v) => v.mode).toList();
    expect(modes.toSet().length, modes.length, reason: 'mode 不能重复');
    expect(modes, contains(AppIconService.defaultMode));
    expect(AppIconService.variantOf(AppIconService.defaultMode), isNotNull);
  });

  test('未知 mode 不抛异常，查不到时原样显示', () {
    expect(AppIconService.isKnownMode('not_a_mode'), isFalse);
    expect(AppIconService.variantOf('not_a_mode'), isNull);
    expect(AppIconService.labelOf('not_a_mode'), 'not_a_mode');
  });

  test('每个变体都有名称、GitHub 来源与仓库内可用的预览资产', () {
    for (final variant in AppIconService.variants) {
      expect(variant.label.trim(), isNotEmpty);
      expect(variant.shortLabel.trim(), isNotEmpty);
      expect(variant.source.trim(), isNotEmpty);
      expect(variant.source, isNot(startsWith('GitHub@')));
      final file = File('$root/${variant.previewAsset}');
      expect(
        file.existsSync(),
        isTrue,
        reason: '缺少预览图 ${variant.previewAsset}（pubspec 已含 assets/images/）',
      );
    }
  });

  test('每个变体在 AndroidManifest 里都有对应 launcher alias', () {
    final manifest = File(
      '$root/android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    for (final variant in AppIconService.variants) {
      final alias = 'Launcher${_pascal(variant.mode)}Icon';
      expect(
        manifest.contains('android:name=".$alias"'),
        isTrue,
        reason: '清单缺少 .$alias（mode=${variant.mode}）',
      );
    }
  });

  test('非默认变体都有 anydpi-v26 自适应图标（否则桌面永远是位图）', () {
    final manifest = File(
      '$root/android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    for (final variant in AppIconService.variants) {
      // modern 走 @mipmap/ic_launcher 位图，是历史遗留，不在此列。
      if (variant.mode == AppIconService.defaultMode) continue;
      final alias = 'Launcher${_pascal(variant.mode)}Icon';
      final aliasTag = RegExp(
        r'<activity-alias\b[^>]*android:name="\.' + alias + r'"[^>]*>',
      ).firstMatch(manifest)?.group(0);
      final iconResource = aliasTag == null
          ? null
          : RegExp(
              r'android:icon="@drawable/([^"]+)"',
            ).firstMatch(aliasTag)?.group(1);
      expect(
        iconResource,
        isNotNull,
        reason: '清单的 .$alias 未引用 @drawable 图标',
      );
      if (iconResource == null) continue;
      final xml = File(
        '$root/android/app/src/main/res/drawable-anydpi-v26/$iconResource.xml',
      );
      expect(
        xml.existsSync(),
        isTrue,
        reason: '缺少 $iconResource 的 drawable-anydpi-v26 自适应图标',
      );
      final content = xml.readAsStringSync();
      expect(content.contains('<monochrome'), isTrue);
    }
  });
}

/// mode → alias 类名：`ink_note` → `LauncherInkNoteIcon`。
String _pascal(String mode) {
  return mode
      .split('_')
      .where((part) => part.isNotEmpty)
      .map((part) => part[0].toUpperCase() + part.substring(1))
      .join();
}
