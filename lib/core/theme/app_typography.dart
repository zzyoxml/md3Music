import 'package:material_ui/material_ui.dart';

/// P2-2「baseline + 例外」的编辑式排版落点。
///
/// 全局「强调排版」开关（`M3ETypography.emphasized`）保持原样，不扩档；
/// 只在少量需要「编辑式时刻」的位置改用更大/更重的档位。每个落点都写明
/// baseline（开关关闭时）与 emphasized（开关开启时）的取值，避免把例外
/// 悄悄变成新常态。
abstract final class M3ETypeLanding {
  /// 主操作文案：baseline `labelLarge`（14 / w600）上把 wght 轴抬到 700，
  /// emphasized 开启时主题 `labelLarge` 本就是 wght 600 / fontWeight w700，
  /// 这里统一落到 wght 700 让主操作在所有模式下都比正文更重一档。
  ///
  /// 只给少量「主操作」按钮用（悬浮工具栏主按钮、登录主按钮），不替换
  /// 全局按钮文字样式。
  static TextStyle primaryAction(TextStyle? labelLarge) {
    final TextStyle base =
        labelLarge ?? const TextStyle(fontSize: 14, height: 20 / 14);
    return base.copyWith(
      fontWeight: FontWeight.w700,
      fontVariations: const <FontVariation>[
        FontVariation('wght', 700),
      ],
    );
  }
}