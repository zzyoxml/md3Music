import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/remote/tv_player_back_focus.dart';

enum _TvEdgeSide { left, right, bottom }

/// TV 播放页边缘手势壳：焦点停在 chrome 最左 / 最右 / 最下时继续按对应方向键。
///
/// - 最左：第一次按 ← 显示「再按左键进入 Zen」胶囊（2.5s 自动收起），第二次进入 Zen；
/// - 最右：第一次按 → 显示「再按右键进入 MV」胶囊，第二次进入 MV；
/// - 最下：按 ↓ 立即进入播放列表页（复用封面流），显示 450ms 「↓ 播放列表」胶囊；
/// - Zen 中按 ← 退出 Zen（其余方向键在 Zen 内不再移动隐藏焦点）；
/// - 忽略 KeyRepeatEvent（平台连发）；
/// - 焦点移动即收起胶囊，左右胶囊互斥。
///
/// 判定「方向键没有移动焦点」的方式：播放页的箭片由 dpad 的
/// `TvKeyRepeatLayer` 消费，本壳在其下层先收到 KeyDownEvent，因此先放行并
/// 在下一帧比对 primaryFocus 是否仍为按下前的节点；没变说明已到边缘。
class TvPlayerEdgeGestures extends StatefulWidget {
  const TvPlayerEdgeGestures({
    super.key,
    required this.child,
    required this.zenMode,
    required this.onEnterZen,
    required this.onExitZen,
    required this.onEnterMv,
    required this.onOpenPlaylist,
  });

  final Widget child;
  final bool zenMode;
  final VoidCallback onEnterZen;
  final VoidCallback onExitZen;
  final VoidCallback onEnterMv;
  final VoidCallback onOpenPlaylist;

  static const Duration armLifetime = Duration(milliseconds: 2500);
  static const Duration bottomCapsuleLifetime = Duration(milliseconds: 450);

  @override
  State<TvPlayerEdgeGestures> createState() => _TvPlayerEdgeGesturesState();
}

class _TvPlayerEdgeGesturesState extends State<TvPlayerEdgeGestures> {
  _TvEdgeSide? _capsuleSide;
  String? _capsuleText;
  Timer? _capsuleTimer;
  FocusNode? _armedFocus;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant TvPlayerEdgeGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.zenMode && !oldWidget.zenMode) {
      _clearCapsule();
    }
  }

  @override
  void dispose() {
    _capsuleTimer?.cancel();
    FocusManager.instance.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _clearCapsule() {
    _capsuleTimer?.cancel();
    _capsuleTimer = null;
    _capsuleSide = null;
    _capsuleText = null;
    _armedFocus = null;
    if (mounted) setState(() {});
  }

  void _onFocusChanged() {
    if (_capsuleSide == null) return;
    final armed = _armedFocus;
    if (armed == null || FocusManager.instance.primaryFocus == armed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _capsuleSide == null) return;
      if (FocusManager.instance.primaryFocus != _armedFocus) {
        _clearCapsule();
      }
    });
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    // 只处理真实按下；KeyRepeatEvent（平台连发）直接忽略。
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final direction = Dpad.keySetOf(context).directionOf(event.logicalKey);
    if (direction == null) return KeyEventResult.ignored;

    if (widget.zenMode) {
      if (direction == TraversalDirection.left) {
        _clearCapsule();
        widget.onExitZen();
        return KeyEventResult.handled;
      }
      if (direction == TraversalDirection.right ||
          direction == TraversalDirection.up ||
          direction == TraversalDirection.down) {
        // Zen 内不移动已隐藏的焦点，避免退出时丢失触发前焦点。
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final before = FocusManager.instance.primaryFocus;
    if (before == null) return KeyEventResult.ignored;
    if (direction == TraversalDirection.down &&
        TvPlayerChromeScope.contains(before) &&
        TvPlayerBottomRowScope.contains(before)) {
      // 底部控制行已到最下：直接打开播放列表并阻止 dpad 继续向下遍历到歌词。
      _triggerBottom();
      return KeyEventResult.handled;
    }

    if (direction == TraversalDirection.left ||
        direction == TraversalDirection.right ||
        direction == TraversalDirection.down) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _maybeHandleBlocked(before, direction);
      });
      // 边缘处焦点不动时不会自动产生新帧；显式请求一帧确保回调执行。
      WidgetsBinding.instance.scheduleFrame();
    }
    return KeyEventResult.ignored;
  }

  void _maybeHandleBlocked(FocusNode before, TraversalDirection direction) {
    if (!mounted || widget.zenMode) return;
    if (FocusManager.instance.primaryFocus != before) return;
    if (!TvPlayerChromeScope.contains(before)) return;
    if (direction == TraversalDirection.left) {
      _armLeft();
    } else if (direction == TraversalDirection.right) {
      _armRight();
    } else if (direction == TraversalDirection.down) {
      _triggerBottom();
    }
  }

  void _showCapsule(_TvEdgeSide side, String text, Duration lifetime) {
    _capsuleTimer?.cancel();
    final focus = FocusManager.instance.primaryFocus;
    _capsuleSide = side;
    _capsuleText = text;
    _armedFocus = focus;
    // 边缘胶囊由下方 Stack 按方向自绘一份；不再写入 TvHintBarScope，
    // 否则底部居中 TvHintBar 会显示相同文案并叠在播放键上。
    setState(() {});
    _capsuleTimer = Timer(lifetime, () {
      if (mounted) _clearCapsule();
    });
  }

  void _armLeft() {
    if (_capsuleSide == _TvEdgeSide.left) {
      _clearCapsule();
      widget.onEnterZen();
      return;
    }
    _showCapsule(
      _TvEdgeSide.left,
      '再按左键进入 Zen',
      TvPlayerEdgeGestures.armLifetime,
    );
  }

  void _armRight() {
    if (_capsuleSide == _TvEdgeSide.right) {
      _clearCapsule();
      widget.onEnterMv();
      return;
    }
    _showCapsule(
      _TvEdgeSide.right,
      '再按右键进入 MV',
      TvPlayerEdgeGestures.armLifetime,
    );
  }

  void _triggerBottom() {
    _showCapsule(
      _TvEdgeSide.bottom,
      '播放列表',
      TvPlayerEdgeGestures.bottomCapsuleLifetime,
    );
    widget.onOpenPlaylist();
  }

  Alignment _alignmentFor(_TvEdgeSide side) => switch (side) {
        _TvEdgeSide.left => Alignment.centerLeft,
        _TvEdgeSide.right => Alignment.centerRight,
        _TvEdgeSide.bottom => Alignment.bottomCenter,
      };

  EdgeInsets _paddingFor(_TvEdgeSide side) => switch (side) {
        _TvEdgeSide.left => const EdgeInsets.only(left: 12),
        _TvEdgeSide.right => const EdgeInsets.only(right: 12),
        _TvEdgeSide.bottom => const EdgeInsets.only(bottom: 18),
      };

  IconData _iconFor(_TvEdgeSide side) => switch (side) {
        _TvEdgeSide.left => Icons.chevron_left,
        _TvEdgeSide.right => Icons.chevron_right,
        _TvEdgeSide.bottom => Icons.keyboard_arrow_down,
      };

  String _keyFor(_TvEdgeSide side) => switch (side) {
        _TvEdgeSide.left => 'tv-player-edge-capsule-left',
        _TvEdgeSide.right => 'tv-player-edge-capsule-right',
        _TvEdgeSide.bottom => 'tv-player-edge-capsule-bottom',
      };

  Widget _buildCapsule(BuildContext context, _TvEdgeSide side, String text) {
    final cs = Theme.of(context).colorScheme;
    return Positioned.fill(
      child: IgnorePointer(
        child: Align(
          alignment: _alignmentFor(side),
          child: Padding(
            padding: _paddingFor(side),
            child: Semantics(
              container: true,
              liveRegion: true,
              label: text,
              child: ExcludeSemantics(
                child: DecoratedBox(
                  key: ValueKey<String>(_keyFor(side)),
                  decoration: BoxDecoration(
                    color: cs.inverseSurface.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: cs.outline.withValues(alpha: 0.32),
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x40000000),
                        blurRadius: 18,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _iconFor(side),
                          size: 18,
                          color: cs.onInverseSurface,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          text,
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(
                            color: cs.onInverseSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final side = _capsuleSide;
    final text = _capsuleText;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKeyEvent,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (side != null && text != null) _buildCapsule(context, side, text),
        ],
      ),
    );
  }
}