import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../core/utils/app_toast.dart';
import '../../data/repositories/settings_repository.dart';
import '../../providers/player_provider.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import '../../widgets/player_top_bar_actions.dart';
import '../../widgets/theme_transition_scope.dart';

/// 定时下限（分钟）：钟点制换算出的到点时长不足 1 分钟时按此收口。
/// （常量随表盘自实现一并移除，从 sleep_timer_dial.dart 迁来。）
const int kSleepTimerMinMinutes = 1;

/// 顶栏尾部胶囊的配色。
///
/// 标准版跟随主题容器色；AM 版是深色蒙版上的半透明白底。睡眠定时与一起听同处
/// 顶栏尾部，合并成一颗胶囊后共用这一组色（见 [TopBarTrailingCapsule]）。
class SleepTimerPillStyle {
  const SleepTimerPillStyle({
    required this.backgroundColor,
    required this.foregroundColor,
  });

  final Color backgroundColor;
  final Color foregroundColor;

  /// 标准（MD3E）：primaryContainer / onPrimaryContainer。
  static SleepTimerPillStyle standardOf(BuildContext context) =>
      SleepTimerPillStyle(
        backgroundColor: Theme.of(context).colorScheme.primaryContainer,
        foregroundColor: Theme.of(context).colorScheme.onPrimaryContainer,
      );

  /// AM：白色 15% 底 + 纯白前景。
  ///
  /// **已知对比度欠账（本轮按决定不动配色）**：压在浅色封面或自定义壁纸上约 2.3:1，
  /// 不足图标 3:1 / 文字 4.5:1。保留是因为 AM 顶栏本来就是深色蒙版上的玻璃质感；
  /// 真要修应在文字下再压一层暗底托，单纯提 alpha 会把透底感一起丢掉。
  static SleepTimerPillStyle amOf(BuildContext context) => SleepTimerPillStyle(
    backgroundColor: amForegroundOf(context).withValues(alpha: 0.15),
    foregroundColor: amForegroundOf(context),
  );
}

/// 睡眠定时剩余时间格式化：>=1h 显示 `XhYYm`，否则 `mm:ss`。
String formatSleepTimerRemaining(Duration d) {
  if (d.inHours >= 1) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    return '${h}h${m.toString().padLeft(2, '0')}m';
  }
  final m = d.inMinutes;
  final s = d.inSeconds.remainder(60);
  return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
}

/// 「开始计时」的 toast 文案：按小时/分钟组合成人话。
String _sleepTimerStartMessage(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  if (h == 0) return '将在 $m 分钟后自动暂停';
  if (m == 0) return '将在 $h 小时后自动暂停';
  return '将在 $h 小时 $m 分钟后自动暂停';
}

/// 设定关闭时长（时长制）：material_ui 原生 [showTimePicker] 的钟面 UI，
/// 24 小时制下表盘一圈 0–23 直接解释为「小时」，分钟位即分钟——选中的
/// 钟点换算成 Duration 后走既有倒计时链路（provider 零改动）。选完即提交
/// （与旧表盘点中央一致），弹层随之关闭；取消则不动。文案汉化由应用级
/// localizationsDelegates + locale(zh) 保证（见 app.dart）。
Future<void> _pickDurationAndStart(
  BuildContext sheetCtx,
  PlayerProvider player,
) async {
  final picked = await showTimePicker(
    context: sheetCtx,
    initialTime: const TimeOfDay(hour: 0, minute: 30),
    cancelText: '取消',
    confirmText: '确定',
    builder: (context, child) => MediaQuery(
      // 24 小时制：表盘一圈 0–23，解释为时长的小时位（无 AM/PM 环）
      data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
      child: child!,
    ),
  );
  if (picked == null || !sheetCtx.mounted) return;
  var duration = Duration(hours: picked.hour, minutes: picked.minute);
  // 00:00 是钟面空态：收口到 1 分钟下限；23:59 自然封顶 24h 内。
  if (duration.inMinutes < kSleepTimerMinMinutes) {
    duration = const Duration(minutes: kSleepTimerMinMinutes);
  }
  player.setSleepTimer(duration);
  showToast(_sleepTimerStartMessage(duration), long: true);
  if (sheetCtx.mounted) Navigator.pop(sheetCtx);
}

/// 顶栏尾部的「定时关闭」项。
///
/// 顶栏尾部统一由 [TopBarTrailingCapsule] 渲染（竖屏与一起听、⋯ 合成一颗胶囊，
/// 点开展开后自动收回）；本函数只把定时状态翻成那一项的数据：
///
/// - [SleepTimerMode.off] → null（未启用时**整项不占位**，不留凭空多出的间距把
///   更多菜单推歪）；
/// - [SleepTimerMode.endOfTrack]（到点等待态，无倒计时）→ 静态文案「播完本曲」；
/// - [SleepTimerMode.countdown] → 逐秒剩余时间；notifier 尚未落地时为 null，
///   同样收起（下一帧即显示真实倒计时）。
///
/// 调用方必须把它放进 `ListenableBuilder(listenable: playerProvider)` 内层再套
/// `ValueListenableBuilder(sleepTimerRemainingNotifier)`：顶栏本身不整体重建，
/// 只有这里订阅模式与剩余时间的变化。
TopBarTrailingSegment? sleepTimerTopBarSegment({
  required Duration? remaining,
  required SleepTimerMode mode,
  required VoidCallback onTap,
}) {
  final label = switch (mode) {
    SleepTimerMode.off => null,
    SleepTimerMode.endOfTrack => '播完本曲',
    SleepTimerMode.countdown => remaining == null
        ? null
        : formatSleepTimerRemaining(remaining),
  };
  if (label == null) return null;
  return TopBarTrailingSegment(
    icon: Icons.timer_outlined,
    label: label,
    semanticsLabel: '定时关闭',
    onTap: onTap,
  );
}

/// 弹出「定时关闭」面板：设定关闭时长（material_ui 原生钟面，24 小时制
/// 解释为时长）+
///「定时结束后播完当前歌曲」+「结束后减少待机耗电」+「关闭定时」。
///
/// 旧的表盘拖拽与分钟手动输入已移除（自实现不再维护）。
void showSleepTimerSheet({
  required BuildContext context,
  required PlayerProvider player,
}) {
  final rootContext = context;
  // 冷启动回读：该偏好持久化在 SettingsRepository，而 Provider 内存字段随
  // 进程生成默认 false。弹层是唯一改动入口且切换时同步内存字段，但进程重启
  // 后内存字段可能落后于持久化值，打开弹层时异步回读一次对齐；回读落地前
  // 用户已抢先切换的，以内存值为准，不用持久化旧值覆盖（比较回读前的快照）。
  final killBackgroundAtOpen = player.killBackgroundOnTimerEnd;
  unawaited(
    SettingsRepository().getSleepTimerKillBackground().then((persisted) {
      if (persisted != killBackgroundAtOpen &&
          player.killBackgroundOnTimerEnd == killBackgroundAtOpen) {
        player.setKillBackgroundOnTimerEnd(persisted);
      }
    }),
  );
  showGlassM3EModalSheet(
    context: rootContext,
    isScrollControlled: true,
    showDragHandle: true,
    // 与播放页其它弹层一致：实色背景（全局 M3E 主题默认 0.97 alpha 会透出底图）。
    // 本函数只在播放页顶栏药丸与「更多」菜单里调用，改动不会波及其它页面。
    backgroundColor: Theme.of(rootContext).colorScheme.surfaceContainerLow,
    builder: (sheetCtx) {
      return SafeArea(
        child: ListenableBuilder(
          listenable: player,
          builder: (context, _) {
            final stopAfterCurrentTrack = player.stopAfterTimerEnds;
            final killBackground = player.killBackgroundOnTimerEnd;
            final textTheme = Theme.of(rootContext).textTheme;
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              // 内容虽短，小屏/横屏仍可能超高：isScrollControlled 弹层不限高，
              // 显式给上界让 SingleChildScrollView 滚动而非溢出。
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(rootContext).height * 0.9,
                ),
                child: SingleChildScrollView(
                  child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '定时关闭',
                      textAlign: TextAlign.center,
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                        // 设定关闭时长：material_ui 原生钟面时间选择器（24 小时制
                        // 解释为时长），换算成 Duration 后走既有倒计时链路。
                        // tv: 遥控器经 DpadFocusable.onSelect 触发。
                        kTvBuild
                            ? DpadFocusable(
                                onSelect: () =>
                                    _pickDurationAndStart(sheetCtx, player),
                                child: const _DurationEntryTile(),
                              )
                            : _DurationEntryTile(
                                onTap: () =>
                                    _pickDurationAndStart(sheetCtx, player),
                              ),
                        // 「定时结束后播完当前歌曲」开关：开启后定时到点不打断
                        // 播放，等当前正在播的这首自然播完再暂停；偏好到点后保留。
                        AppSwitchTile(
                          secondary: const Icon(Icons.music_note_outlined),
                          title: const Text('定时结束后播完当前歌曲'),
                          value: stopAfterCurrentTrack,
                          onChanged: (next) {
                            player.setStopAfterCurrentTrack(next);
                            showToast(
                              next
                                  ? '定时结束后将播完当前歌曲再暂停'
                                  : '已取消「定时结束后播完当前歌曲」',
                              long: true,
                            );
                          },
                        ),
                        // 「结束后减少待机耗电」开关：开启后定时到点（含
                        // 「播完当前歌曲」收尾）在停播落盘后继续停本地服务并
                        // 结束任务，不驻留后台；切换即持久化并同步 Provider。
                        AppSwitchTile(
                          secondary: const Icon(Icons.battery_saver_outlined),
                          title: const Text('结束后减少待机耗电'),
                          subtitle: const Text('倒计时结束后停止后台服务并退出应用'),
                          value: killBackground,
                          onChanged: (next) {
                            player.setKillBackgroundOnTimerEnd(next);
                            SettingsRepository().setSleepTimerKillBackground(
                              next,
                            );
                            showToast(
                              next
                                  ? '定时结束后将停止后台服务并退出应用'
                                  : '已取消「结束后减少待机耗电」',
                              long: true,
                            );
                          },
                        ),
                        ListTile(
                          leading: const Icon(Icons.cancel_outlined),
                          title: const Text('关闭定时'),
                          onTap: () {
                            player.setSleepTimer(null);
                            Navigator.pop(sheetCtx);
                          },
                        ),
                      ],
                      ),
                    ),
                  ),
                );
              },
        ),
      );
    },
  );
}

/// 「设定关闭时长」入口行：material_ui 原生钟面时间选择器的入口
///（24 小时制解释为时长）。
///
/// 独立成 widget 是为了让 TV 分支用 [DpadFocusable] 包住（onSelect 触发，
/// 见 dpad 约定「动作经 onSelect 接线」），触屏分支直接给 [ListTile.onTap]。
class _DurationEntryTile extends StatelessWidget {
  const _DurationEntryTile({this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.hourglass_empty),
      title: const Text('设定关闭时长'),
      subtitle: const Text('选择播放时长，到点自动暂停'),
      onTap: onTap,
    );
  }
}
