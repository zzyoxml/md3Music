import 'dart:io';
import '../../../core/a11y/a11y_slider.dart';

import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';

import '../../../core/build_flags.dart';
import '../../../core/remote/remote_slider.dart';
import '../../../core/services/custom_font_loader.dart';
import '../../../core/utils/app_toast.dart';
import '../../glass/glass_sheet.dart';
import 'lyric_preferences.dart';
import '../../lyric_color_setting_tile.dart';

/// 歌词字号/行间距/字体调节面板。
///
/// 可嵌入设置页或作为 BottomSheet 弹出。
/// 用 AnimatedBuilder 监听 [LyricPreferences]，滑动滑块或切换字体时实时刷新歌词。
///
/// 字号范围 12~30px，行间距系数范围 1.0~2.0。
/// 行高公式：`actualLineHeight = (fontSize / defaultFontSize) * lineSpacing`。
///
/// 字体来源（system / bundled / custom）独立于全局 ThemeProvider，
/// 仅作用于歌词渲染路径。custom 模式通过 SAF 选择 TTF/OTF 文件，
/// 用 FontLoader 注册为 [LyricPreferences.lyricCustomFontFamily]。
class LyricPreferencesPanel extends StatelessWidget {
  const LyricPreferencesPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = LyricPreferences.instance;
    return AnimatedBuilder(
      animation: prefs,
      builder: (context, _) {
        return Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 标题栏
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '歌词显示',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  TextButton(
                    onPressed: () => prefs.reset(),
                    child: const Text('重置'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // 字号滑块
              Text('字号：${prefs.fontSize.round()} px'),
              // tv: TV 构建换 RemoteSlider——M3ESlider 自带 Focus 会吞四方向键
              // （上下左右全部调值），D-pad 落上去焦点无法移出；触屏原样。
              kTvBuild
                  ? RemoteSlider(
                      min: LyricPreferences.minFontSizeForCurrentPlatform,
                      max: LyricPreferences.maxFontSizeForCurrentPlatform,
                      value: prefs.fontSize,
                      onChanged: prefs.setFontSize,
                    )
                  : A11ySlider(
                    semanticLabel: '歌词字号',
                      min: LyricPreferences.minFontSizeForCurrentPlatform,
                      max: LyricPreferences.maxFontSizeForCurrentPlatform,
                      value: prefs.fontSize,
                      onChanged: prefs.setFontSize,
                    ),
              const SizedBox(height: 8),
              // 整体字号偏移（P2-8）：只缩放副行 / 间奏点等派生字号，主行不变
              Text('整体字号偏移：${_textSizeOffsetLabel(prefs.textSizeOffset)}'),
              // tv: 同上（P-C 滑杆替换）
              kTvBuild
                  ? RemoteSlider(
                      min: LyricPreferences.minTextSizeOffset,
                      max: LyricPreferences.maxTextSizeOffset,
                      value: prefs.textSizeOffset,
                      onChanged: prefs.setTextSizeOffset,
                    )
                  : M3ESlider(
                      min: LyricPreferences.minTextSizeOffset,
                      max: LyricPreferences.maxTextSizeOffset,
                      value: prefs.textSizeOffset,
                      onChanged: prefs.setTextSizeOffset,
                    ),
              const SizedBox(height: 8),
              // 字重滑块
              Text('字重：${_fontWeightLabel(prefs.fontWeightValue)}'),
              // tv: 同上（P-C 滑杆替换）
              kTvBuild
                  ? RemoteSlider(
                      min: LyricPreferences.minFontWeightForCurrentPlatform.toDouble(),
                      max: LyricPreferences.maxFontWeightForCurrentPlatform.toDouble(),
                      divisions: ((LyricPreferences.maxFontWeightForCurrentPlatform -
                              LyricPreferences.minFontWeightForCurrentPlatform) ~/
                          100),
                      value: prefs.fontWeightValue.toDouble(),
                      onChanged: (v) => prefs.setFontWeight(v.round()),
                    )
                  : A11ySlider(
                    semanticLabel: '歌词字重',
                      min: LyricPreferences.minFontWeightForCurrentPlatform.toDouble(),
                      max: LyricPreferences.maxFontWeightForCurrentPlatform.toDouble(),
                      divisions: ((LyricPreferences.maxFontWeightForCurrentPlatform -
                              LyricPreferences.minFontWeightForCurrentPlatform) ~/
                          100),
                      value: prefs.fontWeightValue.toDouble(),
                      onChanged: (v) => prefs.setFontWeight(v.round()),
                    ),
              const SizedBox(height: 8),
              // 行间距滑块
              Text('行间距：${prefs.lineSpacing.toStringAsFixed(1)} ×'),
              // tv: 同上（P-C 滑杆替换）
              kTvBuild
                  ? RemoteSlider(
                      min: LyricPreferences.minLineSpacingForCurrentPlatform,
                      max: LyricPreferences.maxLineSpacingForCurrentPlatform,
                      divisions: ((LyricPreferences.maxLineSpacingForCurrentPlatform -
                                  LyricPreferences.minLineSpacingForCurrentPlatform) *
                              10)
                          .round(),
                      value: prefs.lineSpacing,
                      onChanged: prefs.setLineSpacing,
                    )
                  : A11ySlider(
                    semanticLabel: '歌词行间距',
                      min: LyricPreferences.minLineSpacingForCurrentPlatform,
                      max: LyricPreferences.maxLineSpacingForCurrentPlatform,
                      divisions: ((LyricPreferences.maxLineSpacingForCurrentPlatform -
                                  LyricPreferences.minLineSpacingForCurrentPlatform) *
                              10)
                          .round(),
                      value: prefs.lineSpacing,
                      onChanged: prefs.setLineSpacing,
                    ),
              const SizedBox(height: 8),
              // 实际行高预览
              Text(
                '实际行高倍数：${prefs.lineHeightMultiplier.toStringAsFixed(2)} ×',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const Divider(height: 24),
              // 字体选择入口
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.text_fields),
                title: const Text('歌词字体'),
                subtitle: Text(_getFontSourceLabel(prefs.fontSource)),
                trailing: const Icon(Icons.chevron_right, size: 18),
                onTap: () => _showFontSourceSheet(context, prefs),
              ),
              LyricColorSettingTile(
                color: prefs.customTextColor,
                onChanged: prefs.setCustomTextColor,
              ),
            ],
          ),
        );
      },
    );
  }

  /// 整体字号偏移 → 中文标签（含正负号与缩放比）。
  String _textSizeOffsetLabel(double offset) {
    final int rounded = offset.round();
    if (rounded == 0) return '0（关闭）';
    final double scale = LyricPreferences.instance.textSizeScale;
    final String sign = rounded > 0 ? '+' : '';
    return '$sign$rounded px（×${scale.toStringAsFixed(2)}）';
  }

  /// 字重数值 → 中文标签。
  String _fontWeightLabel(int value) {
    switch (value) {
      case 300:
        return '细体';
      case 400:
        return '常规';
      case 500:
        return '中等';
      case 600:
        return '半粗';
      case 700:
        return '粗体';
      case 800:
        return '特粗';
      case 900:
        return '黑体';
      default:
        return '$value';
    }
  }

  /// 字体来源中文标签。
  String _getFontSourceLabel(LyricFontSource source) {
    switch (source) {
      case LyricFontSource.system:
      case LyricFontSource.bundled: // 已废弃（内置 SimHei 已移除），等同 system
        // Windows 的 system 档走便携包内置 KuPodMusicDiskSans 字体（见 LyricLayout.fontFamily）。
        return Platform.isWindows ? '默认（内置 KuPodMusicDiskSans）' : '系统默认（手机字体优先）';
      case LyricFontSource.custom:
        return '自定义字体';
    }
  }

  /// 弹出歌词字体来源选择面板（与全局字体选择解耦）。
  void _showFontSourceSheet(BuildContext context, LyricPreferences prefs) {
    showGlassM3EModalSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final current = prefs.fontSource;
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '歌词字体来源',
                    style: Theme.of(ctx).textTheme.titleMedium,
                  ),
                ),
              ),
              ListTile(
                leading: Icon(
                  current == LyricFontSource.system
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: Theme.of(ctx).colorScheme.primary,
                ),
                title: Text(Platform.isWindows ? '默认（内置 KuPodMusicDiskSans）' : '系统默认'),
                subtitle: Text(
                  Platform.isWindows
                      ? '使用应用内置的 KuPodMusicDiskSans 字体（推荐）'
                      : '使用手机系统字体（推荐）',
                ),
                onTap: () async {
                  await prefs.setFontSource(LyricFontSource.system);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
              ListTile(
                leading: Icon(
                  current == LyricFontSource.custom
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: Theme.of(ctx).colorScheme.primary,
                ),
                title: const Text('自定义字体'),
                subtitle: Text(
                  prefs.customFontPath == null
                      ? '点击从设备选择 .ttf / .otf 文件'
                      : '已加载：${prefs.customFontPath}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onTap: () async {
                  // 立即关闭面板，避免文件选择器与 BottomSheet 重叠
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _pickAndApplyCustomFont(context, prefs);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
  }

  /// 调用原生 SAF 文件选择器让用户选择字体文件，成功后保存并应用到歌词。
  Future<void> _pickAndApplyCustomFont(
    BuildContext context,
    LyricPreferences prefs,
  ) async {
    final path = await CustomFontLoader.pickFontFile(
      fileName: CustomFontLoader.lyricFontFileName,
    );
    if (path == null) {
      // 用户取消
      if (!context.mounted) return;
      showToast('未选择字体文件', long: true);
      return;
    }
    // 先保存路径并加载字体（_tryLoadCustomFont 内部会注册 FontLoader）
    await prefs.setCustomFontPath(path);
    // 再切换来源为 custom（即使加载失败也切换，UI 自然降级为默认字体）
    await prefs.setFontSource(LyricFontSource.custom);
    if (!context.mounted) return;
    // 判据必须是 customFontLoaded：Windows 的 system 档 effectiveFontFamily 也非
    // null（内置 KuPodMusicDiskSans 字体），用它判断会把「回落到默认字体」误报成「自定义已生效」。
    final loaded = prefs.customFontLoaded;
    showToast(
      loaded ? '已应用自定义字体到歌词' : '字体加载失败，已降级为$_defaultFontName',
      long: true,
    );
  }

  /// 「系统默认」档实际使用的字体名（用于降级提示）。
  String get _defaultFontName =>
      Platform.isWindows ? '内置 KuPodMusicDiskSans 字体' : '系统字体';
}
