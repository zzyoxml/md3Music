import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/layout/bottom_chrome_dimens.dart';
import '../../core/layout/glass_wide_row.dart';
import '../../core/layout/responsive_layout.dart';
import '../../core/services/desktop_lyric_service.dart';
import '../../core/services/media_notification_service.dart';
import '../../core/utils/app_haptics.dart';
import '../../data/models/song.dart';
import '../../providers/favorites_provider.dart';
import '../../providers/player_provider.dart';
import 'player_cover_morph_layer.dart';

/// 底栏「歌名 + 歌手」文字块（三方共用）。
class PlayerBarText extends StatelessWidget {
  const PlayerBarText({
    super.key,
    required this.song,
    required this.titleStyle,
    required this.subtitleStyle,
    this.crossAxisAlignment = CrossAxisAlignment.start,
    this.textAlign,
    this.miniLineAlign = Alignment.centerLeft,
  });

  final Song song;
  final TextStyle? titleStyle;
  final TextStyle? subtitleStyle;

  /// 块内两行的横向对齐（TV 迷你条 `start`、胶囊 `center`）。
  final CrossAxisAlignment crossAxisAlignment;

  /// 单行文字在自身盒内的对齐（TV 迷你条不传 = `start`，胶囊 `center`）。
  final TextAlign? textAlign;

  /// 本块作为**飞行起点**时上报给形变层的行对齐（见
  /// [PlayerCoverMorphBus.miniTextAlign]）。缺省贴左 = 常驻条口径；胶囊真身逐行
  /// 居中，须传 [Alignment.center]，否则飞行层从贴左起飞、交棒瞬间文字跳左。
  final Alignment miniLineAlign;

  @override
  Widget build(BuildContext context) {
    final column = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: crossAxisAlignment,
      children: [
        Text(
          song.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: titleStyle,
        ),
        Text(
          song.artist,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
          style: subtitleStyle,
        ),
      ],
    );
    // 探针包在文字块外层：上报本块的屏幕矩形作为形变起点（与两端同源）。
    return MiniPlayerTextSlot(
      title: song.displayName,
      subtitle: song.artist,
      titleStyle: titleStyle,
      subtitleStyle: subtitleStyle,
      lineAlign: miniLineAlign,
      child: column,
    );
  }
}

/// 底栏播放控制（播放/暂停 + 下一首），三方共用。
///
/// [showNext] 为 false 时只渲染播放/暂停——TV 顶栏迷你条的下一首入口移出
/// （完整播放页与通知栏均有等价入口，需求口径）。默认 true，既有调用点
/// 逐像素不变。
class PlayerBarTransport extends StatelessWidget {
  const PlayerBarTransport({super.key, required this.player, this.showNext = true});

  final PlayerProvider player;
  final bool showNext;

  @override
  Widget build(BuildContext context) {
    // 自建重绘边界（修「Windows 鼠标点暂停整窗卡一下」）：裸 `IconButton` 的
    // 水波画在按钮内层 `Material` 的 ink 层，`markNeedsPaint` 会冒泡到最近边界；
    // 迷你条/浮层外层没有边界时，一次点击会把整条底栏之外的内容一起重绘。
    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // a11y: 两颗都是裸 IconButton，没有 tooltip 时 TalkBack 只念「按钮」。
          // tooltip 是零成本拿到语义 label 的正路（IconButton 内部
          // Tooltip.semanticsTooltip 会进语义树，无需另包 Semantics）。
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: player.isPlaying ? '暂停' : '播放',
            icon: Icon(player.isPlaying ? Icons.pause : Icons.play_arrow),
            onPressed: () {
              AppHaptics.click(HapticCategory.transport);
              if (player.isPlaying) {
                player.pause();
              } else {
                player.resume();
              }
            },
          ),
          if (showNext)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: '下一首',
              icon: const Icon(Icons.skip_next),
              onPressed: () {
                AppHaptics.click(HapticCategory.transport);
                player.next();
              },
            ),
        ],
      ),
    );
  }
}

/// 底栏「桌面歌词」按钮。
class PlayerBarLyricButton extends StatelessWidget {
  const PlayerBarLyricButton({super.key});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final enabled = DesktopLyricService.instance.enabled;
    return IconButton(
      visualDensity: VisualDensity.compact,
      tooltip: enabled ? '关闭桌面歌词' : '开启桌面歌词',
      icon: Icon(
        enabled ? Icons.lyrics : Icons.lyrics_outlined,
        color: enabled ? colorScheme.primary : null,
      ),
      onPressed: () => toggleDesktopLyricFromBar(context),
    );
  }
}

/// 切换桌面歌词并同步通知栏状态。
Future<void> toggleDesktopLyricFromBar(BuildContext context) async {
  await DesktopLyricService.instance.toggle();
  if (!context.mounted) return;
  (context as Element).markNeedsBuild();
  // 同步通知栏"桌面歌词"按钮状态
  final player = context.read<PlayerProvider>();
  final song = player.currentSong;
  // 收藏状态需实时查询，避免暂停时显示为未收藏
  bool isFavorited = false;
  if (song != null) {
    try {
      isFavorited = context.read<FavoritesProvider>().isFavoriteSong(song);
    } catch (_) {}
  }
  await MediaNotificationService.updateNotification(
    // 用 displayName 剥离 .mp3 等后缀，避免标题显示文件名
    title: song?.displayName ?? '',
    artist: song?.artist ?? '',
    artUrl: song?.artworkUri,
    isPlaying: player.isPlaying,
    position: player.position,
    // 时长兜底：_duration 为空时用曲目元数据自带的总时长（见
    // PlayerProvider._pushNotification 的同口径注释）。
    duration: player.duration ?? song?.duration ?? Duration.zero,
    desktopLyricEnabled: DesktopLyricService.instance.enabled,
    isFavorited: isFavorited,
    // 与 PlayerProvider._pushNotification 同口径：Windows 侧发布到 SMTC，
    // 供第三方任务栏歌词工具做身份/匹配/时间轴外推。
    album: song?.album ?? '',
    albumArtist: song?.artist ?? '',
    playbackRate: player.speed,
    loopMode: player.loopMode.name,
    shuffleEnabled: player.shuffleEnabled,
  );
}

/// 底栏文字样式的唯一取值处（两形态本就同值：`bodyMedium` / `bodySmall(onSurfaceVariant)`）。
({TextStyle? title, TextStyle? subtitle}) playerBarTextStyles(
  BuildContext context,
) {
  final textTheme = Theme.of(context).textTheme;
  final colorScheme = Theme.of(context).colorScheme;
  return (
    title: textTheme.bodyMedium,
    subtitle: textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
  );
}

/// 悬浮胶囊**可见本体**的矩形（解析计算，量不到真实盒子时的兜底）。
///
/// - [leadingReserve]：横屏侧栏占去的左侧宽度；胶囊只在内容区里摆位。
/// - [maxTrackWidth] > 0：Pad 上轨道限宽，并按 [dockSide] 停靠。
/// - [collapse] = 1：收缩成 64 的圆盘，在轨道内按 [dockSide] 收拢。
/// - [wideRow] 生效且底栏在场（[navVisibleAtSettle]）：胶囊与 Dock 并排一行，
///   几何取 [resolveGlassWideRowGeometry]。
Rect resolveCapsuleBodyRect({
  required Size screenSize,
  required double safeBottom,
  double navBarHeight = 0.0,
  bool navVisibleAtSettle = false,
  double collapse = 0.0,
  SecondaryPlayerDockSide dockSide = SecondaryPlayerDockSide.center,
  double leadingReserve = 0.0,
  double maxTrackWidth = 0.0,
  GlassWideRowGeometry? wideRow,
}) {
  final double collapsed = collapse.clamp(0.0, 1.0);
  // —— 宽屏同排端点 ——
  if (wideRow != null && wideRow.active && navVisibleAtSettle) {
    final double width = lerpDouble(
      wideRow.capsuleWidth,
      BottomChromeDimens.discDiameter,
      collapsed,
    )!;
    // 圆盘在同排槽位内贴左缘（真身 `_dockBase` 在同排下不生效）。
    return Rect.fromLTWH(
      wideRow.clusterLeft,
      (screenSize.height -
              wideRow.bottomMargin -
              BottomChromeDimens.discDiameter)
          .clamp(0.0, screenSize.height),
      width,
      BottomChromeDimens.discDiameter,
    );
  }
  // 胶囊真身所在的内容区：横屏 rail 布局时从 rail+分隔线右缘起，竖屏即全屏。
  final double areaLeft = leadingReserve.clamp(0.0, screenSize.width);
  final double areaWidth =
      (screenSize.width - areaLeft).clamp(0.0, screenSize.width);
  // 轨道宽 = 内容区减去两侧 16 内缩；Pad 布局再限宽（与真身
  // `trackW = min(constraints.maxWidth, discTrackMaxWidth)` 同式，
  // maxTrackWidth <= 0 = 不限宽）。
  double trackW = (areaWidth - BottomChromeDimens.capsuleSideInset * 2).clamp(0.0, areaWidth);
  if (maxTrackWidth > 0) trackW = math.min(trackW, maxTrackWidth);
  final double width = lerpDouble(
    trackW,
    BottomChromeDimens.discDiameter,
    collapsed,
  )!;
  // 轨道盒按停靠位落在内容区内（真身 `Align` bottomLeft/Center/Right 的几何），
  // 收缩态在轨道内继续向停靠侧收拢（真身 `_dockBase` 的几何：展开态胶囊占满
  // 轨道，三个停靠位的左缘相同）。
  final double trackLeft;
  switch (dockSide) {
    case SecondaryPlayerDockSide.left:
      trackLeft = areaLeft + BottomChromeDimens.capsuleSideInset;
    case SecondaryPlayerDockSide.right:
      trackLeft = areaLeft + areaWidth - BottomChromeDimens.capsuleSideInset - trackW;
    case SecondaryPlayerDockSide.center:
      trackLeft = areaLeft + (areaWidth - trackW) / 2;
  }
  final double maxDx = (trackW - width).clamp(0.0, trackW);
  final double dockDx = switch (dockSide) {
    SecondaryPlayerDockSide.left => 0.0,
    SecondaryPlayerDockSide.center => maxDx / 2,
    SecondaryPlayerDockSide.right => maxDx,
  };
  final double bottomReserve = safeBottom + (navVisibleAtSettle ? navBarHeight : 0.0);
  // 底距下限与真身同源：Dock 不在场时真身**容器**落在 `safeBottom`，可见本体再
  // 由卡片内边距抬高 `kGlassCapsuleRestGap`（见 `resolveGlassCapsuleSlot`）。
  // 本函数算的是**可见本体**矩形，故这里要显式加上那 12dp。
  return Rect.fromLTWH(
    (trackLeft + dockDx).clamp(0.0, screenSize.width),
    (screenSize.height -
            bottomReserve -
            kGlassCapsuleRestGap -
            BottomChromeDimens.discDiameter)
        .clamp(0.0, screenSize.height),
    width,
    BottomChromeDimens.discDiameter,
  );
}
