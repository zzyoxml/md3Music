import 'package:flutter/widgets.dart';

import '../../widgets/apple_lyrics/layout/lyric_aux_animation.dart';
import '../../widgets/apple_lyrics/layout/lyric_layout.dart';
import 'md3_lyric_blur.dart';

/// M3E 歌词的翻译副行：切行时按「副行动画」翻转或淡入，时长、曲线与 AM 一致。
///
/// 行高在切行时一次到位，因此收起中的副行不再占高度，只在原位画完离场动画。
class Md3AuxLine extends StatefulWidget {
  const Md3AuxLine({
    super.key,
    required this.visible,
    required this.anim,
    required this.gap,
    required this.child,
  });

  final bool visible;
  final LyricAuxAnim anim;

  /// 与主行之间的间隙，不参与翻转。
  final double gap;
  final Widget child;

  @override
  State<Md3AuxLine> createState() => _Md3AuxLineState();
}

class _Md3AuxLineState extends State<Md3AuxLine>
    with SingleTickerProviderStateMixin {
  /// 与 AM 的副行切换基准时长一致。
  static const double _baseMs = 400;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.visible ? 1 : 0,
  )..addStatusListener((_) => _syncBlur());
  Md3LyricBlurState? _blur;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _blur = context.findAncestorStateOfType<Md3LyricBlurState>();
    _syncBlur();
  }

  @override
  void didUpdateWidget(Md3AuxLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    final double target = widget.visible ? 1 : 0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = target;
      return;
    }
    final double ms = switch (widget.anim) {
      LyricAuxAnim.flip => _baseMs,
      LyricAuxAnim.reveal => widget.visible
          ? auxRevealEnterDurationMs(_baseMs)
          : auxRevealExitDurationMs(_baseMs),
    };
    _controller.animateTo(
      target,
      duration: Duration(milliseconds: ms.round()),
    );
  }

  /// 动画期间不能用模糊缓存图，否则副行会停在旧画面。
  void _syncBlur() => _blur?.holdLive(_controller.isAnimating);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final double x = _controller.value;
        if (!widget.visible && x == 0) return const SizedBox.shrink();
        final double expand = x * x * (3 - 2 * x);
        final double angle = widget.anim == LyricAuxAnim.flip
            ? LyricLayout.sublineFlipAngle(expand, exiting: !widget.visible)
            : 0;
        return Align(
          alignment: Alignment.topCenter,
          widthFactor: 1,
          heightFactor: widget.visible ? 1 : 0,
          child: Padding(
            padding: EdgeInsets.only(top: widget.gap),
            child: Opacity(
              opacity: expand,
              // 进场绕底边翻出，离场绕顶边翻走
              child: Transform(
                alignment: widget.visible
                    ? Alignment.bottomCenter
                    : Alignment.topCenter,
                transform: LyricLayout.sublineFlipMatrix(
                  angle: angle,
                  anchor: Offset.zero,
                ),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}
