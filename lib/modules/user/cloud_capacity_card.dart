import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../core/glass/glass_mode.dart';
import '../../core/glass/glass_style.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/motion_constants.dart';
import '../../core/widgets/staggered_animations.dart';

/// 云盘容量卡片：左侧环形百分比图（已用/总额度），中间具体大小，
/// 右侧「播放全部」方形按钮。
///
/// 环形用 [TweenAnimationBuilder] 做一次性入场动画（收敛即停，非常驻 tick，
/// 符合 AGENTS 第 10 节限帧约定）。总额度未知（get_list 响应无配额字段，
/// 见 [_quotaBytes] 的候选键说明）时环形只画轨道、中心显示「已用」。
class CloudCapacityCard extends StatelessWidget {
  const CloudCapacityCard({
    super.key,
    required this.usedBytes,
    this.quotaBytes,
    this.songCount,
    this.onPlayAll,
  });

  final int usedBytes;

  /// 总额度（字节）；响应未返回时为 null，环形退化为纯轨道。
  final int? quotaBytes;

  /// 歌曲数（额度未知时作为辅助信息展示）。
  final int? songCount;

  /// 「播放全部」回调；为 null 时不渲染右侧按钮（列表为空 / 未加载完）。
  ///
  /// 云盘是「一次性整单起播」语义，不做播放/暂停切换，故本组件不感知播放态。
  final VoidCallback? onPlayAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hasQuota = quotaBytes != null && quotaBytes! > 0;
    final percent = hasQuota ? (usedBytes / quotaBytes!).clamp(0.0, 1.0) : null;
    final int? count = (songCount != null && songCount! > 0) ? songCount : null;
    final bool glass = kLiquidGlassSupported && kLiquidGlassEnabled.value;

    final Widget content = Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Row(
        children: [
          _CapacityRing(percent: percent, onGlass: glass),
          const Gap(AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                fadeIn(
                  Text('云盘容量', style: theme.textTheme.titleSmall),
                  delay: const Duration(milliseconds: 300),
                ),
                const Gap(AppSpacing.xs),
                fadeIn(
                  Text(
                    hasQuota
                        ? '${_formatSize(usedBytes)} / ${_formatSize(quotaBytes!)}'
                        : _formatSize(usedBytes),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  delay: const Duration(milliseconds: 350),
                ),
                // 第三行：剩余空间在左，歌曲数右对齐贴同一行。
                // 额度未知时就只剩歌曲数，不额外占一行。
                if (hasQuota || count != null) ...[
                  const Gap(AppSpacing.xxs),
                  fadeIn(
                    Row(
                      children: [
                        if (hasQuota)
                          Flexible(
                            child: Text(
                              '剩余 ${_formatSize((quotaBytes! - usedBytes).clamp(0, quotaBytes!))}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        if (hasQuota && count != null) const Gap(AppSpacing.sm),
                        if (count != null)
                          Text(
                            '共 $count 首',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    delay: const Duration(milliseconds: 400),
                  ),
                ],
              ],
            ),
          ),
          if (onPlayAll != null) ...[
            const Gap(AppSpacing.md),
            _PlayAllButton(onPressed: onPlayAll!, onGlass: glass),
          ],
        ],
      ),
    );

    return EntranceScaleFade(
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutBack,
      child: Padding(
        // 下端留出 AppSpacing.sm：玻璃态下它与下面的搜索胶囊是两个独立的玻璃
        // 面板，贴死会读成一块（真机反馈「两个挨得太近，中间没有空隙」）。
        // 非玻璃态同样生效 —— 实色卡片之间也需要这段呼吸。
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.sm,
        ),
        // 玻璃态：整张卡换成 prism 液态玻璃面板（与搜索页输入胶囊、
        // 本地音乐搜索框同款 `glassPillStyleOf`），底色不再画实色 ——
        // 实色 Material 压在玻璃宿主上是一块补丁，卡后面的内容也透不出来。
        child: glass
            ? prismThemed(
                context,
                prism.LiquidGlass(
                  style: glassPillStyleOf(context),
                  child: content,
                ),
              )
            : Material(
                color: cs.surfaceContainerLow,
                borderRadius: AppRadius.lgAll,
                clipBehavior: Clip.antiAlias,
                child: content,
              ),
      ),
    );
  }
}

/// 容量卡右侧的「播放全部」方形按钮。
///
/// 与私人 FM 主播放钮同一族：玻璃态走 prism 液态玻璃（与顶栏图标钮同款
/// `LiquidGlass` + `ElasticPress`），非玻璃态走 `M3EFilledButton` 实心 primary。
/// 两种形态都是**正方形**（m3e_core 的 `square` 档在 md 尺寸下是 16dp 圆角），
/// 边长相同，开关切换不跳变。
///
/// `minimumSize` 必须与 `fixedSize` 一起给：m3e_core 的 `minimumSize` 默认
/// 48×40，只给 `fixedSize` 会被 `BoxConstraints.constrain` 向上钳回去
/// （`m3e_button.dart` 的既有坑，见 `comment_sort_filter_bar.dart` 的同款注释）。
class _PlayAllButton extends StatelessWidget {
  const _PlayAllButton({required this.onPressed, required this.onGlass});

  /// 按钮边长：取顶栏图标钮（40）与 FM 主钮（64）之间，与卡片内边距协调。
  static const double side = 48;

  final VoidCallback onPressed;
  final bool onGlass;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (!onGlass) {
      return M3EFilledButton(
        onPressed: onPressed,
        tooltip: '播放全部',
        shape: M3EButtonShape.square,
        decoration: const M3EButtonDecoration(
          fixedSize: Size(side, side),
          minimumSize: Size(side, side),
          padding: EdgeInsets.zero,
          // 与 FM 主钮同源：实心 primary
        ),
        child: Icon(Icons.play_arrow, size: 26, color: cs.onPrimary),
      );
    }
    // 玻璃态：与顶栏 AppIconButton 同一套正圆手法，只是改用圆角方形 ——
    // prism 的 corners 分支按 `LiquidGlass` 面的圆角绘制，16dp 圆角即「方形」。
    return ValueListenableBuilder<GlassStyleOverrides>(
      valueListenable: kGlassStyleOverrides,
      builder: (context, _, _) {
        final Color iconColor = IconTheme.of(context).color ?? cs.onSurface;
        return Tooltip(
          message: '播放全部',
          child: prismThemed(
            context,
            prism.ElasticPress(
              maxGrowth: 8,
              maxPull: 4,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onPressed,
                child: SizedBox.square(
                  dimension: side,
                  child: prism.LiquidGlass(
                    style: glassPillStyleOf(context),
                    child: Center(
                      child: Icon(
                        Icons.play_arrow,
                        size: 26,
                        color: iconColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CapacityRing extends StatelessWidget {
  const _CapacityRing({required this.percent, required this.onGlass});

  /// 0~1；null 表示额度未知（不画进度弧）。
  final double? percent;
  final bool onGlass;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    const size = 68.0;
    const stroke = 7.5;
    // 轨道色：玻璃面板自身带底色，`surfaceContainerHighest` 压上去会是一圈
    // 突兀的实色环；改用前景色低透明度，随主题深浅自动适配。
    final Color track = onGlass
        ? cs.onSurface.withValues(alpha: 0.12)
        : cs.surfaceContainerHighest;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: percent ?? 0),
      duration: const Duration(milliseconds: 600),
      curve: M3ExpressiveMotion.expressiveEasing,
      builder: (context, sweep, _) {
        // 百分比写法是「37%」而不是「% 37」：符号跟在数字后面。
        final label = percent == null ? '已用' : '${(sweep * 100).round()}%';
        return SizedBox(
          width: size,
          height: size,
          child: CustomPaint(
            painter: _RingPainter(
              sweep: sweep,
              trackColor: track,
              progressColor: cs.primary,
              stroke: stroke,
            ),
            child: Center(
              child: Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                      // 入场动画期间数字宽度会变（0% → 37%），等宽数字可避免
                      // 中心文字左右抖动。仓库既有做法见 player_seek_bar。
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.sweep,
    required this.trackColor,
    required this.progressColor,
    required this.stroke,
  });

  /// 已绘制的比例（0~1，自顶部顺时针）。
  final double sweep;
  final Color trackColor;
  final Color progressColor;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final inset = stroke / 2;
    final arcRect = Rect.fromLTWH(
      inset,
      inset,
      size.width - stroke,
      size.height - stroke,
    );
    final track = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = trackColor;
    canvas.drawArc(arcRect, 0, 2 * math.pi, false, track);
    if (sweep > 0) {
      final progress = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = progressColor
        ..strokeCap = StrokeCap.round;
      // 顶部起点顺时针；极小值也保留一点可见弧长
      canvas.drawArc(
        arcRect,
        -math.pi / 2,
        2 * math.pi * sweep.clamp(0.015, 1.0),
        false,
        progress,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.sweep != sweep ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.progressColor != progressColor;
}

String _formatSize(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)}GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
  }
  return '${(bytes / 1024).toStringAsFixed(0)}KB';
}
