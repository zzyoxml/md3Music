import 'dart:async';

import 'package:dpad/dpad.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/remote/tv_focus_highlight.dart';
import '../../core/remote/tv_hint_bar.dart';
import '../../core/remote/tv_player_back_focus.dart';

/// TV 播放页参考骨架（am_atv）：封面 + 歌词主舞台、顶部 chrome、底部浮现控制条。
///
/// 只负责排版与 Chrome 显隐（焦点离开 [TvPlayerChromeScope] 静置 8 秒后淡出，
/// 回 chrome 立即恢复）；不持有业务 Provider，歌词 / 进度条 / 传输簇 / 各功能按钮
/// 都由调用方按 MD / AM 皮肤注入。
class TvPlayerStage extends StatefulWidget {
  const TvPlayerStage({
    super.key,
    required this.colorScheme,
    required this.topBar,
    required this.coverColumn,
    required this.lyrics,
    required this.seekBar,
    required this.leftControls,
    required this.transport,
    required this.rightControls,
    this.zenMode = false,
    this.useAmStyle = false,
  });

  final ColorScheme colorScheme;
  final Widget topBar;
  final Widget coverColumn;
  final Widget lyrics;
  final Widget seekBar;
  final Widget leftControls;
  final Widget transport;
  final Widget rightControls;
  final bool zenMode;

  /// AM 风格：舞台保持透明、底部 chrome 渐变用黑色系（不铺封面）。
  final bool useAmStyle;

  static const Duration autoHideDelay = Duration(seconds: 8);
  static const Duration fadeDuration = Duration(milliseconds: 220);

  @override
  State<TvPlayerStage> createState() => _TvPlayerStageState();
}

class _TvPlayerStageState extends State<TvPlayerStage> {
  bool _chromeVisible = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncChromeForFocus(startTimer: true);
    });
  }

  @override
  void didUpdateWidget(covariant TvPlayerStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zenMode != widget.zenMode) {
      if (widget.zenMode) {
        _cancelHideTimer();
        if (_chromeVisible) setState(() => _chromeVisible = false);
      } else {
        if (!_chromeVisible) setState(() => _chromeVisible = true);
        _syncChromeForFocus();
      }
    }
  }

  @override
  void dispose() {
    _cancelHideTimer();
    FocusManager.instance.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _cancelHideTimer() {
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  bool _isFocusInChrome(FocusNode? node) {
    if (node == null) return false;
    if (TvPlayerChromeScope.contains(node)) return true;
    // 歌词行 / 队列覆盖层等不属于 chrome；焦点丢到路由 scope 时也按「离开」处理。
    return false;
  }

  void _onFocusChanged() => _syncChromeForFocus();

  void _syncChromeForFocus({bool startTimer = false}) {
    if (!mounted) return;
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return;
    if (_isFocusInChrome(primary)) {
      _cancelHideTimer();
      if (!_chromeVisible) {
        setState(() => _chromeVisible = true);
      }
      return;
    }
    if (widget.zenMode) {
      _cancelHideTimer();
      if (_chromeVisible) setState(() => _chromeVisible = false);
      return;
    }
    if (_hideTimer != null) return;
    // 首帧 autofocus 尚未落到播放键时也可能短暂处于 chrome 外；等首帧结束再起算。
    if (!startTimer && !_chromeVisible) return;
    _hideTimer = Timer(TvPlayerStage.autoHideDelay, () {
      _hideTimer = null;
      if (!mounted) return;
      final current = FocusManager.instance.primaryFocus;
      if (_isFocusInChrome(current)) return;
      if (_chromeVisible) {
        setState(() => _chromeVisible = false);
      }
      TvHintBarScope.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.colorScheme;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final compact = height < 430;
        final dockReserve = compact ? 112.0 : 136.0;
        final topReserve = compact ? 46.0 : 54.0;
        final leftColWidth = (width * 0.30).clamp(196.0, 300.0).toDouble();
        return Stack(
          fit: StackFit.expand,
          children: [
            // ── ① 顶栏 chrome：返回 + 音质 + 条件药丸（睡眠 / 一起听） ──
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                ignoring: !_chromeVisible,
                child: AnimatedOpacity(
                  duration: TvPlayerStage.fadeDuration,
                  opacity: _chromeVisible ? 1 : 0,
                  child: TvPlayerChromeScope(child: widget.topBar),
                ),
              ),
            ),
            // ── ② 主舞台：左列封面 / 歌名，右列歌词（43%→93.5%） ──
            Positioned(
              top: topReserve,
              left: 0,
              right: 0,
              bottom: dockReserve,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(width: width * 0.0417),
                  SizedBox(width: leftColWidth, child: widget.coverColumn),
                  SizedBox(width: width * 0.06),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: width * 0.065),
                      child: widget.lyrics,
                    ),
                  ),
                ],
              ),
            ),
            // ── ③ 底部浮现控制条 chrome：进度尺 + 三组按钮 ──
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                ignoring: !_chromeVisible,
                child: AnimatedOpacity(
                  duration: TvPlayerStage.fadeDuration,
                  opacity: _chromeVisible ? 1 : 0,
                  child: TvPlayerChromeScope(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            (widget.useAmStyle ? Colors.black : cs.surface)
                                .withValues(alpha: 0.0),
                            (widget.useAmStyle ? Colors.black : cs.surface)
                                .withValues(alpha: 0.78),
                          ],
                        ),
                      ),
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          28,
                          12,
                          28,
                          12 + bottomInset,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            widget.seekBar,
                            const SizedBox(height: 8),
                            TvPlayerBottomRowScope(
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.centerLeft,
                                      child: widget.leftControls,
                                    ),
                                  ),
                                  widget.transport,
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.centerRight,
                                      child: widget.rightControls,
                                    ),
                                  ),
                                ],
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
          ],
        );
      },
    );
  }
}

/// 播放页胶囊按钮（D-pad 单停点）：图标 + 文案，可带选中态 / 提示条。
class TvPlayerPill extends StatelessWidget {
  const TvPlayerPill({
    super.key,
    required this.icon,
    required this.label,
    this.selected = false,
    this.onSelect,
    this.onLongSelect,
    this.onMenu,
    this.autofocus = false,
    this.debugLabel,
    this.hint,
    this.focusNode,
    this.enabled = true,
    this.amStyle = false,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;

  /// 菜单键动作（如播放模式直选）；null 时不拦截菜单键。
  final VoidCallback? onMenu;
  final bool autofocus;
  final String? debugLabel;
  final String? hint;
  final FocusNode? focusNode;
  final bool enabled;

  /// AM 皮肤：深色蒙版上的半透明白底 + 白字。
  final bool amStyle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      child: DpadFocusable(
        autofocus: autofocus,
        enabled: enabled,
        debugLabel: debugLabel,
        focusNode: focusNode,
        onSelect: onSelect,
        onLongSelect: onLongSelect,
        onFocusChange: (focused) {
          if (focused && hint != null) TvHintBarScope.show(hint!);
          if (!focused) TvHintBarScope.clear();
        },
        builder: (context, state, child) {
          final active = selected;
          final bg = amStyle
              ? (active
                  ? Colors.white.withValues(alpha: 0.95)
                  : Colors.white.withValues(alpha: 0.15))
              : (active
                  ? cs.primary
                  : cs.surfaceContainerHighest.withValues(alpha: 0.78));
          final fg = amStyle
              ? (active ? Colors.black : Colors.white)
              : (active ? cs.onPrimary : cs.onSurface);
          return AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: state.focused
                    ? (amStyle ? Colors.white : cs.primary)
                    : Colors.transparent,
                width: 2,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: tt.labelMedium?.copyWith(
                    color: fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          );
        },
        child: const SizedBox.shrink(),
      ),
    );
    // 内部 AnimatedContainer 已按胶囊形状自绘焦点描边，外层全局框让位。
    final ring = TvOwnFocusRing(child: body);
    return onMenu != null ? TvPlayerMenuShortcut(onMenu: onMenu!, child: ring) : ring;
  }
}

/// 圆形图标按钮（D-pad 单停点），用于播放 / 收藏 / 模式等无文字按钮。
class TvPlayerRoundButton extends StatelessWidget {
  const TvPlayerRoundButton({
    super.key,
    required this.icon,
    required this.semanticLabel,
    this.selected = false,
    this.size = 44,
    this.iconSize = 22,
    this.onSelect,
    this.onLongSelect,
    this.onMenu,
    this.autofocus = false,
    this.debugLabel,
    this.hint,
    this.enabled = true,
    this.amStyle = false,
  });

  final IconData icon;
  final String semanticLabel;
  final bool selected;
  final double size;
  final double iconSize;
  final VoidCallback? onSelect;
  final VoidCallback? onLongSelect;
  final VoidCallback? onMenu;
  final bool autofocus;
  final String? debugLabel;
  final String? hint;
  final bool enabled;

  /// AM 皮肤：深色蒙版上的半透明白圆 + 白图标。
  final bool amStyle;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final body = Semantics(
      container: true,
      button: true,
      label: semanticLabel,
      child: ExcludeSemantics(
        child: DpadFocusable(
          autofocus: autofocus,
          enabled: enabled,
          debugLabel: debugLabel,
          onSelect: onSelect,
          onLongSelect: onLongSelect,
          onFocusChange: (focused) {
            if (focused && hint != null) TvHintBarScope.show(hint!);
            if (!focused) TvHintBarScope.clear();
          },
          builder: (context, state, child) => AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: amStyle
                  ? (selected
                      ? Colors.white.withValues(alpha: 0.95)
                      : Colors.white.withValues(alpha: 0.15))
                  : (selected
                      ? cs.primary
                      : cs.surfaceContainerHighest.withValues(alpha: 0.78)),
              shape: BoxShape.circle,
              border: Border.all(
                color: state.focused
                    ? (amStyle ? Colors.white : cs.primary)
                    : Colors.transparent,
                width: 2,
              ),
            ),
            child: Icon(
              icon,
              size: iconSize,
              color: amStyle
                  ? (selected ? Colors.black : Colors.white)
                  : (selected ? cs.onPrimary : cs.onSurface),
            ),
          ),
          child: const SizedBox.shrink(),
        ),
      ),
    );
    // 内部圆形按钮已自绘焦点描边，外层全局框让位。
    final ring = TvOwnFocusRing(child: body);
    return onMenu != null ? TvPlayerMenuShortcut(onMenu: onMenu!, child: ring) : ring;
  }
}

/// 菜单键小包装（不引入额外 Focus 停点）。
class TvPlayerMenuShortcut extends StatelessWidget {
  const TvPlayerMenuShortcut({
    super.key,
    required this.onMenu,
    required this.child,
  });

  final VoidCallback onMenu;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 仅 TV 分支调用；避免在通用组件里 import build_flags 造成循环依赖。
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.contextMenu): onMenu,
      },
      child: child,
    );
  }
}