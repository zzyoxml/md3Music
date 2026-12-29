import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一个可选的桌面图标变体。
@immutable
class AppIconVariant {
  const AppIconVariant({
    required this.mode,
    required this.label,
    required this.shortLabel,
    required this.previewAsset,
    required this.source,
  });

  /// 稳定键：同时是 SharedPreferences 存值、原生 `app_icon` 通道入参、
  /// Android 侧 `MainActivity.ICON_ALIASES` 的键。改名会让老用户的选择
  /// 回退到默认图标，不要动。
  final String mode;

  /// 完整名称（设置行副标题、切换成功 toast 用）。
  final String label;

  /// 短名（用于空间受限的预览或辅助展示）。
  final String shortLabel;

  /// 预览图：assets/images/app_icon*.webp，512×512 圆角方块。
  final String previewAsset;

  /// 图标素材来源的 GitHub 用户名；列表统一展示为 `GitHub@用户名`。
  final String source;
}

/// Android 桌面图标切换（activity-alias 方案）。
///
/// 桌面图标由系统按 `<activity-alias>` 解析，运行时可变的只有「启用哪个
/// alias」，所以可选项是**编译期**的固定集合：[variants] 必须与
/// AndroidManifest.xml 的 alias 列表、`MainActivity.ICON_ALIASES` 一一对应，
/// 任一处新增图标都要三处同步。
class AppIconService {
  AppIconService._();

  static final AppIconService instance = AppIconService._();

  static const MethodChannel _channel = MethodChannel(
    'com.md3music.md3music/app_icon',
  );

  /// 默认图标模式（清单里唯一 `android:enabled="true"` 的 alias）。
  static const String defaultMode = 'modern';

  /// 全部可选图标，顺序即设置页列表的顺序。
  static const List<AppIconVariant> variants = <AppIconVariant>[
    AppIconVariant(
      mode: 'modern',
      label: '默认图标（渐变音符）',
      shortLabel: '默认',
      previewAsset: 'assets/images/app_icon.webp',
      source: 'zzyoxml',
    ),
    AppIconVariant(
      mode: 'legacy',
      label: '旧版图标（紫底音符）',
      shortLabel: '旧版',
      previewAsset: 'assets/images/app_icon_legacy.webp',
      source: 'zzyoxml',
    ),
    AppIconVariant(
      mode: 'minimal_red_note',
      label: '红底音符图标',
      shortLabel: '红底',
      previewAsset: 'assets/images/app_icon_minimal_red_note.webp',
      source: 'zzzhhe999',
    ),
    AppIconVariant(
      mode: 'ink_note',
      label: '深色图标（墨底音符）',
      shortLabel: '深色',
      previewAsset: 'assets/images/app_icon_ink_note.webp',
      source: 'liu66uil',
    ),
    AppIconVariant(
      mode: 'minimal_green_note',
      label: '奶油墨绿极简图标',
      shortLabel: '墨绿',
      previewAsset: 'assets/images/app_icon_minimal_green_note.webp',
      source: 'Yidileidewendu',
    ),
    AppIconVariant(
      mode: 'bars_m_dark',
      label: '竖条 M 图标（深色）',
      shortLabel: 'M 深色',
      previewAsset: 'assets/images/app_icon_bars_m_dark.png',
      source: 'vzaoui',
    ),
    AppIconVariant(
      mode: 'bars_m_light',
      label: '竖条 M 图标（浅色）',
      shortLabel: 'M 浅色',
      previewAsset: 'assets/images/app_icon_bars_m_light.png',
      source: 'vzaoui',
    ),
  ];

  /// 按模式查变体；未收录返回 null（不抛异常，调用方按降级处理）。
  static AppIconVariant? variantOf(String mode) {
    for (final variant in variants) {
      if (variant.mode == mode) return variant;
    }
    return null;
  }

  /// 模式是否被本版本支持（存值校验用，避免把未知字符串写进偏好）。
  static bool isKnownMode(String mode) => variantOf(mode) != null;

  /// 模式对应的展示名；未知模式原样返回，便于在出问题时看出实际存值。
  static String labelOf(String mode) => variantOf(mode)?.label ?? mode;

  /// 切换桌面图标。
  ///
  /// 返回 false 表示当前平台不支持（非 Android，正常只有 Windows 桌面端
  /// 会走到）。原生侧失败会抛 [PlatformException]，未注册通道时抛
  /// [MissingPluginException]，由调用方提示。
  Future<bool> apply(String mode) async {
    if (!Platform.isAndroid) return false;
    if (!isKnownMode(mode)) {
      throw ArgumentError.value(mode, 'mode', '不是已收录的桌面图标模式');
    }
    await _channel.invokeMethod<void>('setIcon', mode);
    return true;
  }
}
