import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

/// M3E 歌词行的模糊（「歌词高斯模糊」与「歌词字体柔边」共用）。
///
/// 模糊每帧重算很贵，而流光背景会让整页持续重绘。因此只有 [sigma] 过渡期间实时
/// 模糊，稳定后把结果存成一张图复用；[signature] 变化（文字、颜色、字号……）时
/// 重新生成。[live] 为 true 时（逐字高亮中的当前行）始终实时绘制。
class Md3LyricBlur extends StatefulWidget {
  const Md3LyricBlur({
    super.key,
    required this.sigma,
    required this.signature,
    required this.child,
    this.live = false,
  });

  final double sigma;
  final Object signature;
  final bool live;
  final Widget child;

  @override
  State<Md3LyricBlur> createState() => Md3LyricBlurState();
}

class Md3LyricBlurState extends State<Md3LyricBlur>
    with SingleTickerProviderStateMixin {
  /// 与行内文字样式动画（200ms）同长，结束后再生成快照。
  static const Duration _duration = Duration(milliseconds: 220);

  final SnapshotController _snapshot = SnapshotController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: _duration,
    value: 1,
  )..addStatusListener((_) => _syncSnapshot());
  late double _from = widget.sigma;

  double get _sigma => ui.lerpDouble(
    _from,
    widget.sigma,
    Curves.easeOut.transform(_animation.value),
  )!;

  /// 当前是否以缓存图显示。
  @visibleForTesting
  bool get cachedForTest => _snapshot.allowSnapshotting;

  @override
  void initState() {
    super.initState();
    _syncSnapshot();
  }

  @override
  void didUpdateWidget(Md3LyricBlur oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sigma != widget.sigma) {
      final double t = Curves.easeOut.transform(_animation.value);
      _from = ui.lerpDouble(_from, oldWidget.sigma, t)!;
      _animation.forward(from: 0);
    } else if (oldWidget.signature != widget.signature) {
      _from = _sigma;
      _animation.forward(from: 0);
    }
    _syncSnapshot();
  }

  bool _held = false;

  /// 行内仍有动画时保持实时绘制，结束后再生成快照。
  void holdLive(bool value) {
    if (_held == value) return;
    _held = value;
    _syncSnapshot();
  }

  void _syncSnapshot() {
    _snapshot.allowSnapshotting =
        !_held &&
        !widget.live && _animation.isCompleted && widget.sigma > 0;
  }

  @override
  void dispose() {
    _animation.dispose();
    _snapshot.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 四周留白，避免模糊边缘被快照裁掉；负边距抵消，不影响行内布局
    return LayoutBuilder(
      builder: (context, constraints) {
        final double ratio = MediaQuery.devicePixelRatioOf(context);
        final Size size = constraints.biggest;
        // 快照的宽高是整数像素：尺寸不取整就会被轻微拉伸，实时画面换成快照的
        // 那一帧文字会晃一下。多出的不足一像素补在右下，不影响行内布局。
        final Size padded = Size(
          ((size.width + _bleed * 2) * ratio).ceil() / ratio,
          ((size.height + _bleed * 2) * ratio).ceil() / ratio,
        );
        return _buildLayer(
          padded,
          Padding(
            padding: EdgeInsets.fromLTRB(
              _bleed,
              _bleed,
              padded.width - size.width - _bleed,
              padded.height - size.height - _bleed,
            ),
            child: widget.child,
          ),
        );
      },
    );
  }

  Widget _buildLayer(Size size, Widget child) {
    return AnimatedBuilder(
      animation: _animation,
      child: child,
      builder: (context, child) {
        final double sigma = _sigma;
        return CustomSingleChildLayout(
          delegate: _BleedDelegate(_bleed, size),
          child: SnapshotWidget(
            controller: _snapshot,
            mode: SnapshotMode.permissive,
            autoresize: true,
            child: ImageFiltered(
              enabled: sigma > 0.01,
              imageFilter: ui.ImageFilter.blur(
                sigmaX: sigma,
                sigmaY: sigma,
                tileMode: TileMode.decal,
              ),
              child: child,
            ),
          ),
        );
      },
    );
  }

  static const double _bleed = 24;
}

class _BleedDelegate extends SingleChildLayoutDelegate {
  const _BleedDelegate(this.bleed, this.size);

  final double bleed;

  /// 含留白的总尺寸。
  final Size size;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints.tight(size);

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      Offset(-bleed, -bleed);

  @override
  bool shouldRelayout(_BleedDelegate oldDelegate) =>
      oldDelegate.bleed != bleed || oldDelegate.size != size;
}
