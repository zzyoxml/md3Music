import 'package:dpad/dpad.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../core/remote/tv_player_back_focus.dart';
import 'widgets/play_pause_morph_icon.dart';
import 'widgets/skip_morph_icon.dart';

/// AM（Apple Music 风格）播放器的传输控件：上一曲 / 播放暂停 / 下一曲。
///
/// 三个按钮同一种语言：纯色实心、无容器底色；中央按钮尺寸更大成为视觉锚点。
/// 动画实现：
/// - 中央播放/暂停：[PlayPauseMorphIcon] 双轨实心形变——三角左缘钉住塌成
///   左竖条（左轨），右竖条从垂直中心长高淡入（右轨）。进度由其内部
///   AnimationController 按 [AMTransportControls.isPlaying] 双向驱动，
///   本组件不再持有形变控制器。
/// - 上一曲/下一曲：[SkipMorphIcon] 按参考视频 60fps 逐帧实测数据驱动的实心
///   切歌动画：整组先向竖条收缩，三角回弹、竖条脱开弹出并压扁，再回位长高，
///   单次 633ms，静止与结束帧完全一致。
class AMTransportControls extends StatefulWidget {
  const AMTransportControls({
    super.key,
    required this.isPlaying,
    this.onPrevious,
    this.onPlayPause,
    this.onNext,
    this.skipIconSize = 38,
    this.playIconSize = 54,
    this.spacing = 12,
    this.playIconColor = Colors.white,
    this.skipIconColor = Colors.white,
    this.morphDuration = const Duration(milliseconds: 280),
    this.skipMorphDuration = kSkipMorphDuration,
    this.autofocusPlay = false,
  });

  /// 当前是否正在播放：true 显示暂停形态，false 显示播放形态。
  final bool isPlaying;

  final VoidCallback? onPrevious;
  final VoidCallback? onPlayPause;
  final VoidCallback? onNext;

  /// 左右两侧按钮图标尺寸。
  final double skipIconSize;

  /// 中央播放按钮图标尺寸。
  final double playIconSize;

  /// 按钮间距。
  final double spacing;

  final Color playIconColor;
  final Color skipIconColor;

  /// play↔pause 形变时长。
  final Duration morphDuration;

  /// 上一曲 / 下一曲切歌动画时长（参考视频 38 帧 @60fps ≈ 633ms）。
  final Duration skipMorphDuration;

  /// tv: 首帧把焦点交给中央播放键（一次性门控由调用方负责，同 MD3ETransportRow）。
  final bool autofocusPlay;

  @override
  State<AMTransportControls> createState() => _AMTransportControlsState();
}

class _AMTransportControlsState extends State<AMTransportControls>
    with TickerProviderStateMixin {
  /// prev / next 按压动画控制器：每次点击从 0 正向播到 1（结束帧 = 静止帧）。
  late final AnimationController _prevCtrl;
  late final AnimationController _nextCtrl;

  /// tv: 中央播放键的焦点节点——播放页返回键把焦点交回播放键
  /// （见 `tv_player_back_focus.dart` 的 `TvPlayerPlayFocusBridge`）。
  /// 非 TV 构建恒 null：不创建、不登记，`IconButton` 自建节点，触屏路径零变化。
  FocusNode? _tvPlayFocus;

  @override
  void initState() {
    super.initState();
    _prevCtrl = AnimationController(
      vsync: this,
      duration: widget.skipMorphDuration,
    );
    _nextCtrl = AnimationController(
      vsync: this,
      duration: widget.skipMorphDuration,
    );
  }

  @override
  void didUpdateWidget(AMTransportControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.skipMorphDuration != widget.skipMorphDuration) {
      _prevCtrl.duration = widget.skipMorphDuration;
      _nextCtrl.duration = widget.skipMorphDuration;
    }
  }

  /// tv: 取播放键节点并登记到移交桥（登记幂等）。
  FocusNode? get _tvPlayFocusNode {
    if (!kTvBuild) return null;
    final FocusNode node = _tvPlayFocus ??= FocusNode(
      debugLabel: 'am_transport_play',
    );
    TvPlayerPlayFocusBridge.instance.register(node);
    return node;
  }

  /// 上一首 / 下一首按压：触发一次切歌形变后立即执行业务回调。
  ///
  /// 回调为空（禁用态）时不播动画；系统开启「移除动画」时只保留按钮功能，
  /// 不播放纯装饰性的按压形变。
  void _handleSkip(AnimationController controller, VoidCallback? callback) {
    if (callback == null) return;
    final bool disableAnimations =
        MediaQuery.maybeOf(context)?.disableAnimations ?? false;
    if (!disableAnimations) {
      controller.forward(from: 0);
    }
    callback();
  }

  @override
  void dispose() {
    // tv: 播放键节点随本 State 销毁，先摘登记再释放。
    final FocusNode? tvPlayFocus = _tvPlayFocus;
    if (tvPlayFocus != null) {
      TvPlayerPlayFocusBridge.instance.unregister(tvPlayFocus);
      tvPlayFocus.dispose();
      _tvPlayFocus = null;
    }
    _prevCtrl.dispose();
    _nextCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 整簇自建重绘边界（修「Windows 鼠标点暂停整窗卡一下」）。
    //
    // 三颗按钮的按压水波画在各自 `IconButton` 内层 `Material` 的 ink 层上，
    // `markNeedsPaint` 会一路冒泡到**最近的重绘边界**；本簇外层没有边界时，
    // 一次点击的整段动画（约 200~600ms、满帧）会把最近边界内的整页重绘
    // ——AM 播放页里那是流光背景 + 歌词 + 写真，Windows 上表现为整窗掉帧。
    // 按空格不产生水波，所以同一条链路不卡，这正是历史反馈里的差异来源。
    // 在本簇自建边界后，水波与切歌形变都只重绘这三颗按钮的矩形。纯增量：
    // 无布局、无焦点、无动画时长变化，TV / 触屏构建同构。
    return RepaintBoundary(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '上一首',
            iconSize: widget.skipIconSize,
            onPressed: widget.onPrevious == null
                ? null
                : () => _handleSkip(_prevCtrl, widget.onPrevious),
            icon: SkipMorphIcon(
              direction: SkipMorphDirection.previous,
              animation: _prevCtrl,
              size: widget.skipIconSize,
              color: widget.skipIconColor,
            ),
          ),
          SizedBox(width: widget.spacing),
          // 中央按钮：实心双轨形变。PlayPauseMorphIcon 内部自驱动
          // （isPlaying 翻转时前进/倒放），无需外部控制器。
          // tv: 遥控构建下由 DpadFocusable 单停点接 OK，并承接首焦点锚点。
          if (kTvBuild)
            DpadFocusable(
              autofocus: widget.autofocusPlay,
              focusNode: _tvPlayFocusNode,
              debugLabel: 'tv/am-transport-play',
              onSelect: widget.onPlayPause,
              child: IconButton(
                tooltip: widget.isPlaying ? '暂停' : '播放',
                iconSize: widget.playIconSize,
                onPressed: widget.onPlayPause,
                style: IconButton.styleFrom(
                  foregroundColor: widget.playIconColor,
                ),
                icon: PlayPauseMorphIcon(
                  isPlaying: widget.isPlaying,
                  size: widget.playIconSize,
                  color: widget.playIconColor,
                  duration: widget.morphDuration,
                ),
              ),
            )
          else
            IconButton(
              tooltip: widget.isPlaying ? '暂停' : '播放',
              iconSize: widget.playIconSize,
              // tv: 播放键用本组件自持的节点（非 TV 构建传 null，IconButton 自建）。
              focusNode: _tvPlayFocusNode,
              onPressed: widget.onPlayPause,
              style: IconButton.styleFrom(
                foregroundColor: widget.playIconColor,
              ),
              icon: PlayPauseMorphIcon(
                isPlaying: widget.isPlaying,
                size: widget.playIconSize,
                color: widget.playIconColor,
                duration: widget.morphDuration,
              ),
            ),
          SizedBox(width: widget.spacing),
          IconButton(
            tooltip: '下一首',
            iconSize: widget.skipIconSize,
            onPressed: widget.onNext == null
                ? null
                : () => _handleSkip(_nextCtrl, widget.onNext),
            icon: SkipMorphIcon(
              direction: SkipMorphDirection.next,
              animation: _nextCtrl,
              size: widget.skipIconSize,
              color: widget.skipIconColor,
            ),
          ),
        ],
      ),
    );
  }
}
