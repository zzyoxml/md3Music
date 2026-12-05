import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:material_ui/material_ui.dart';

import '../../core/layout/page_layout.dart';
import '../../core/services/app_icon_service.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_haptics.dart';
import '../../core/utils/app_toast.dart';
import '../../data/repositories/settings_repository.dart';
import '../../widgets/glass/glass_controls.dart';

/// 桌面图标设置页：Android launcher alias 图标包的选择界面。
///
/// 图标本身由系统按 `<activity-alias>` 解析，本页只做两件事：
/// 1. 把选择写进原生 `app_icon` 通道（切 alias，`DONT_KILL_APP`，不打断播放）；
/// 2. 落 SharedPreferences，供下次进页回读与「还原所有设置」时复位。
///
/// 为什么单独开页而不是弹层：图标变体有 6 个且都要带预览，弹层在矮屏
/// （车机/横屏）会被裁，网格预览也排不下。
class AppIconSettingsPage extends StatefulWidget {
  const AppIconSettingsPage({super.key});

  @override
  State<AppIconSettingsPage> createState() => _AppIconSettingsPageState();
}

class _AppIconSettingsPageState extends State<AppIconSettingsPage> {
  final SettingsRepository _repository = SettingsRepository();

  /// 当前生效模式；进页先读偏好，切换成功后即时更新。
  String _mode = AppIconService.defaultMode;

  /// 原生调用进行中：期间禁止再次点击，避免连续切 alias 打架。
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    // ignore: discarded_futures
    _loadCurrentMode();
  }

  Future<void> _loadCurrentMode() async {
    final mode = await _repository.getAppIconMode();
    if (!mounted) return;
    setState(() => _mode = mode);
  }

  Future<void> _apply(String mode) async {
    if (_applying || mode == _mode) return;
    AppHaptics.lightImpact(HapticCategory.control);
    setState(() => _applying = true);
    try {
      final supported = await AppIconService.instance.apply(mode);
      if (!mounted) return;
      if (!supported) {
        showToast('当前平台不支持切换桌面图标');
        return;
      }
      await _repository.setAppIconMode(mode);
      if (!mounted) return;
      setState(() => _mode = mode);
      showToast('桌面图标已切换为「${AppIconService.labelOf(mode)}」');
    } on PlatformException catch (error) {
      if (!mounted) return;
      showToast('切换桌面图标失败：${error.message ?? error.code}');
    } on MissingPluginException {
      if (!mounted) return;
      showToast('当前 Android 构建不支持切换桌面图标');
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      appBar: AppBar(
        leading: glassBackLeading(context),
        title: const Text('桌面图标'),
        centerTitle: true,
      ),
      body: ContentWidth(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          children: [
            _buildHintCard(
              colorScheme,
              icon: Icons.touch_app_outlined,
              text:
                  '点一下图标即可切换，立即生效且不会打断正在播放的音乐。\n'
                  '部分桌面（HyperOS / ColorOS）需要几秒刷新；若桌面没变，'
                  '把桌面上的旧图标删掉重新添加即可。',
            ),
            const SizedBox(height: AppSpacing.md),
            _buildIconGrid(colorScheme),
            const SizedBox(height: AppSpacing.lg),
            _buildHintCard(
              colorScheme,
              icon: Icons.auto_awesome_outlined,
              text:
                  'Android 13 起支持「主题图标」：旧版与新增的图标变体都带单色层，'
                  '开启后系统会按壁纸配色重绘；默认图标是位图，不参与主题着色。',
            ),
          ],
        ),
      ),
    );
  }

  /// 顶部/底部说明卡：小圆角容器 + 图标，与设置页其它说明块同一观感。
  Widget _buildHintCard(
    ColorScheme colorScheme, {
    required IconData icon,
    required String text,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: colorScheme.primary),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIconGrid(ColorScheme colorScheme) {
    return GridView.builder(
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: AppSpacing.md,
        mainAxisSpacing: AppSpacing.md,
        childAspectRatio: 0.84,
      ),
      itemCount: AppIconService.variants.length,
      itemBuilder: (context, index) {
        return _buildIconTile(colorScheme, AppIconService.variants[index]);
      },
    );
  }

  Widget _buildIconTile(ColorScheme colorScheme, AppIconVariant variant) {
    final theme = Theme.of(context);
    final selected = variant.mode == _mode;

    return Semantics(
      button: true,
      selected: selected,
      label: variant.label,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _applying ? null : () => _apply(variant.mode),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: selected
                          ? colorScheme.primary
                          : colorScheme.outlineVariant.withValues(alpha: 0.4),
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: Image.asset(
                      variant.previewAsset,
                      width: 58,
                      height: 58,
                      fit: BoxFit.cover,
                    ),
                  ),
                ),
                if (selected)
                  Positioned(
                    right: -2,
                    bottom: -2,
                    child: Container(
                      decoration: BoxDecoration(
                        color: colorScheme.surface,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.check_circle,
                        size: 20,
                        color: colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              variant.shortLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: selected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
