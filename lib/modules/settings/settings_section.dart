// 设置页可折叠分组（自绘 header，不读写 PageStorage）。
//
// 为什么不用 ExpansionTile：设置页列表带 PageStorageKey，ExpansionTile 的
// 展开态会与页内 SelectableText 的滚动偏移串台（docs/agents/troubleshooting.md
// §4.15 的真实事故：整块变成「此处内容加载出错」）。自绘 header + 局部
// setState 不写 PageStorage，天然安全（与 audio_offload_page_body.dart:59 同款）。
//
// 索引生成器安全前提：本组件是项目内类，gen_settings_search_index.dart 的
// _followWidgetClass 会跟进 build。因此折叠区的设置项内容必须通过 [builder]
// 闭包传入 —— 生成器跟进类定义时只看到 builder(context) 调用，不会展开
// 调用处的内容。切勿把设置项内联在本 build 方法体内。
import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/motion_constants.dart';
import '../../core/utils/app_haptics.dart';
import 'settings_navigation.dart';

class SettingsCollapsibleSection extends StatefulWidget {
  const SettingsCollapsibleSection({
    super.key,
    required this.title,
    required this.childCount,
    required this.builder,
    this.defaultExpanded = false,
  });

  /// 标题，如「更多设置」/「高级设置」
  final String title;

  /// 括号里显示的条目数
  final int childCount;

  /// 展开后的内容构建器。设置项必须在此闭包内，不能内联本组件 build。
  final Widget Function(ColorScheme colorScheme) builder;

  final bool defaultExpanded;

  @override
  State<SettingsCollapsibleSection> createState() =>
      _SettingsCollapsibleSectionState();
}

class _SettingsCollapsibleSectionState
    extends State<SettingsCollapsibleSection> {
  late bool _expanded = widget.defaultExpanded;

  void _toggle() {
    AppHaptics.lightImpact(HapticCategory.control);
    setState(() => _expanded = !_expanded);
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: kSettingsRevealAllSections,
      builder: (context, revealAll, _) {
        final colorScheme = Theme.of(context).colorScheme;
        // 搜索/关联卡片跳转时强制展开；用户手点 header 则按本地 _expanded。
        final expanded = _expanded || revealAll;
        // 折叠箭头旋转走交互弹簧（P2-3）：kSpatialFast（800 / 0.6）350ms，
        // 展开/收起是「按下即反馈」的小控件位移；减弱动态效果时直接落终态。
        final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
        // 自绘 header，不用 ListTile：索引生成器 _followWidgetClass 会跟进本类
        // build 并收录 ListTile（即便标题是动态表达式也会产生 warning）。
        final header = Semantics(
          button: true,
          expanded: expanded,
          child: InkWell(
            onTap: () {
              // 用户手动操作时复位 revealAll，让本组件的记忆态接管。
              if (revealAll) kSettingsRevealAllSections.value = false;
              _toggle();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: reduceMotion
                        ? Duration.zero
                        : M3ExpressiveMotion.kSpatialFastDuration,
                    curve: M3ExpressiveMotion.kSpatialFastCurve,
                    child: Icon(
                      Icons.expand_more,
                      color: colorScheme.primary,
                      size: 20,
                    ),
                  ),
                  const Gap(AppSpacing.sm),
                  Expanded(
                    child: Text(
                      '${widget.title} (${widget.childCount})',
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: colorScheme.primary,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        final child = expanded
            ? Padding(
                padding: const EdgeInsets.only(left: AppSpacing.lg),
                child: widget.builder(colorScheme),
              )
            : const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            kTvBuild
                ? DpadFocusable(onSelect: () {
                    if (revealAll) {
                      kSettingsRevealAllSections.value = false;
                    }
                    _toggle();
                  }, child: header)
                : header,
            child,
          ],
        );
      },
    );
  }
}
