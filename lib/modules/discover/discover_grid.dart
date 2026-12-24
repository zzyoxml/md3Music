import 'dart:async';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerHoverEvent, kPrimaryMouseButton;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';

import '../../core/build_flags.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_haptics.dart';
import '../../widgets/glass/glass_controls.dart';
import '../../widgets/glass/glass_sheet.dart';
import 'discover_card_shape.dart';
import 'discover_grid_layout.dart';
import 'discover_sections.dart';
import 'discover_tile.dart';

/// 发现页模块网格（Launcher 化）。
///
/// 结构仍是 sliver：整行模块各自是 `SliverToBoxAdapter`，格子分带是一条
/// `SliverToBoxAdapter`（内部 Stack 定位）。Widget 描述可以预先构造，但 Element
/// 只在 sliver 进入视口/缓存区时挂载，懒加载语义不变。
///
/// 缓存沿用旧实现的思路：滚动只改 scrollOffset 时不重新构造 sliver，也不重建
/// 各模块业务子树；只有配置、宽度、编辑态或拖动候选变化时才失效。
///
/// 拖拽手势由页面外层的 `Listener` 统一转发原始指针事件（见 [handlePointerDown]），
/// 不依赖被拖模块自己的 GestureDetector：拖动中模块会在分带间移动、被占位替换，
/// 若用模块自己的手势，第一帧重建就会把手势识别器销毁、拖动当场中断。
class DiscoverSectionsSliver extends StatefulWidget {
  const DiscoverSectionsSliver({
    super.key,
    required this.config,
    required this.sectionBuilder,
    required this.onEdit,
    this.status,
    this.editing = false,
    this.onEditingDone,
    this.onManage,
    this.onConfigChanged,
    this.onHide,
    this.onDragActiveChanged,
    this.scrollController,
  });

  final DiscoverSectionConfig config;
  final Widget Function(DiscoverSection) sectionBuilder;
  final VoidCallback onEdit;
  final Widget? status;

  /// 是否处于编辑态。
  final bool editing;

  /// 编辑态下点「完成」的回调（null 时退回 [onEdit]）。
  final VoidCallback? onEditingDone;

  /// 打开发现页管理弹层（编辑态页尾入口）。
  final VoidCallback? onManage;

  /// 提交配置变更（排序、档位、隐藏、卡片 UI）。
  final ValueChanged<DiscoverSectionConfig>? onConfigChanged;

  /// 隐藏模块并需要撤销时优先走这里（页面负责撤销条）；null 时直接提交。
  final void Function(DiscoverSection section, DiscoverSectionConfig previous)? onHide;

  /// 拖动开始/结束（true = 正在拖动）——页面据此锁住滚动，避免拖拽带滚页面。
  final ValueChanged<bool>? onDragActiveChanged;

  /// 发现页主滚动控制器（拖动到边缘时自动滚动用）。
  final ScrollController? scrollController;

  @override
  State<DiscoverSectionsSliver> createState() => DiscoverSectionsSliverState();
}

class DiscoverSectionsSliverState extends State<DiscoverSectionsSliver>
    with TickerProviderStateMixin {
  // ---- 渲染缓存（性能优化：滚动不重建） ----
  DiscoverSectionConfig? _cachedConfig;
  DiscoverSectionConfig? _cachedCandidate;
  Widget Function(DiscoverSection)? _cachedSectionBuilder;
  VoidCallback? _cachedOnEdit;
  VoidCallback? _cachedOnEditingDone;
  VoidCallback? _cachedOnManage;
  ValueChanged<DiscoverSectionConfig>? _cachedOnConfigChanged;
  Widget? _cachedStatus;
  double? _cachedWidth;
  bool? _cachedEditing;
  DiscoverSection? _cachedDrag;
  bool? _cachedSettling;
  DiscoverSection? _cachedResizeSection;
  DiscoverSection? _cachedBounce;
  Widget? _cachedResult;

  /// 拖动期间缓存的模块内容 Widget：候选顺序变化时复用同一份 widget 实例，
  /// Flutter updateChild 遇到 identical widget 会直接短路，模块 builder 不会被
  /// 重复调用、业务子树不重建。
  final Map<DiscoverSection, Widget> _dragWidgetCache = {};

  // ---- 拖动会话 ----
  final Map<DiscoverSection, GlobalKey> _itemKeys = {};
  final Map<DiscoverSection, GlobalKey> _handleKeys = {};
  final Map<DiscoverSection, GlobalKey> _moreKeys = {};
  DiscoverSection? _dragSection;
  DiscoverSectionConfig? _candidate;
  bool _settling = false;
  Offset _dragPointer = Offset.zero;
  Offset _grabOffset = Offset.zero;
  Size _dragSize = Size.zero;
  Map<DiscoverSection, Rect> _dragStartRects = const {};
  double _dragStartScroll = 0;
  double _layoutCell = 0;
  OverlayEntry? _overlayEntry;
  OverlayState? _overlay;
  final ValueNotifier<Rect?> _floatingRect = ValueNotifier(null);
  String _lastSlotKey = '';

  // ---- 长宽比调整会话（按住右下角弧线把手，宽高跟手变化） ----
  DiscoverSection? _resizeSection;
  Offset _resizeStartPointer = Offset.zero;
  Rect _resizeStartRect = Rect.zero;
  DiscoverSectionSize _resizeStartSize = DiscoverSectionSize.wide;
  DiscoverSectionSize? _resizeCandidateSize;
  double _resizeCell = 0;

  // ---- 尺寸回弹（调整/切档位提交后的轻量弹簧，一次性播放） ----
  AnimationController? _resizeBounceController;
  Animation<double>? _resizeBounceAnimation;
  DiscoverSection? _resizeBounceSection;

  // ---- 指针会话（长按拾起） ----
  int? _activePointer;
  bool _activePointerIsMouse = false;
  DiscoverSection? _pendingSection;
  Offset _pointerDownPosition = Offset.zero;
  Timer? _pickupTimer;
  static const Duration _kLongPress = Duration(milliseconds: 350);
  static const double _kSlop = 12;

  // ---- 落位/回弹动画 ----
  /// 排序拖动松手后的落位动画。
  AnimationController? _settleController;
  Animation<Rect?>? _settleAnimation;

  /// 调整大小松手后的收敛动画。必须与拖动落位动画分开：两者共用控制器时，
  /// 先拖动过一次（控制器由 [_animateSettle] 创建、未挂 [_onResizeSettleStatus]）
  /// 再调整大小，收敛结束回调永远不会触发，浮起预览会永久停在 Overlay 里
  /// 无法退出，滚动时也会盖在其它卡片上。
  AnimationController? _resizeSettleController;
  Animation<Rect?>? _resizeSettleAnimation;

  // ---- 拖动边缘自动滚动 ----
  Ticker? _autoScrollTicker;
  Duration _lastTickElapsed = Duration.zero;

  GlobalKey _keyFor(DiscoverSection section) =>
      _itemKeys.putIfAbsent(section, () => GlobalKey());

  GlobalKey _handleKeyFor(DiscoverSection section) =>
      _handleKeys.putIfAbsent(section, () => GlobalKey());

  final Map<DiscoverSection, GlobalKey> _resizeHandleKeys = {};

  GlobalKey _resizeHandleKeyFor(DiscoverSection section) =>
      _resizeHandleKeys.putIfAbsent(section, () => GlobalKey());

  GlobalKey _moreKeyFor(DiscoverSection section) =>
      _moreKeys.putIfAbsent(section, () => GlobalKey());

  bool _isOn(GlobalKey? key, Offset globalPosition) {
    final box = key?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    return rect.contains(globalPosition);
  }

  @override
  void dispose() {
    _pickupTimer?.cancel();
    _removeOverlay();
    _autoScrollTicker?.dispose();
    _settleController?.dispose();
    _resizeSettleController?.dispose();
    _resizeBounceController?.dispose();
    _floatingRect.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant DiscoverSectionsSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 编辑态被外部关闭（例如返回键）时，丢弃进行中的拖动/调整尺寸会话。
    if (oldWidget.editing && !widget.editing) {
      _cancelPendingPointer();
      if (_dragSection != null) _abortDrag();
      if (_resizeSection != null) _cancelResizeSession();
    }
    // 档位或外形变化（管理面板选择/右下把手提交）→ 给该模块播一次回弹。
    if (widget.editing &&
        _dragSection == null &&
        _resizeSection == null &&
        _settling == false) {
      DiscoverSection? changed;
      for (final s in DiscoverSection.values) {
        if (oldWidget.config.sizeOf(s) != widget.config.sizeOf(s) ||
            oldWidget.config.displayShapeFor(s) != widget.config.displayShapeFor(s)) {
          changed = s;
          break;
        }
      }
      if (changed != null) {
        final target = changed;
        final alreadyBouncing = _resizeBounceSection == target &&
            (_resizeBounceController?.isAnimating ?? false);
        if (!alreadyBouncing) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _bounceResize(target);
          });
        }
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 指针入口（由页面 Listener 转发）
  // ---------------------------------------------------------------------------

  bool get _canDrag =>
      widget.editing && !kTvBuild && widget.onConfigChanged != null;

  /// 滚动锁定：排序拖动与外形把手会话共用同一个 onDragActiveChanged 通道。
  /// 开始/结束都发一次；页面侧在 `_dragging` 变化时即时锁/解锁根本动力。
  bool _dragLocked = false;

  void _setDragLock(bool locked) {
    if (_dragLocked == locked) return;
    _dragLocked = locked;
    widget.onDragActiveChanged?.call(locked);
  }

  /// 指针按下：在编辑态内命中模块则起长按计时；按在整行拖动条上则立即拾起排序；
  /// 按在模块右下角弧线把手上则进入「调整长宽比」会话。
  void handlePointerDown(PointerDownEvent event) {
    if (!_canDrag || _dragSection != null || _settling || _resizeSection != null) {
      return;
    }
    if (_activePointer != null) {
      // 上一次鼠标驱动在窗口外松开时收不到 PointerUp/Cancel：新的鼠标按下
      // 先收尾旧会话，避免整页从此点不动/卡在调整大小状态。
      if (event.kind == PointerDeviceKind.mouse && _activePointerIsMouse) {
        _finishActivePointerSession();
      } else {
        return;
      }
      if (!_canDrag || _dragSection != null || _settling || _resizeSection != null) {
        return;
      }
    }
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    // 长按/拖拽前先记下按下坐标：拾起时以它为手指起点，卡片不会瞬间偏移。
    _dragPointer = event.position;
    // 1) 右下角弧线把手（调长宽比）：优先于整卡长按。
    final resizeSection = _resizeSectionAt(event.position);
    if (resizeSection != null) {
      _activePointer = event.pointer;
      _activePointerIsMouse = event.kind == PointerDeviceKind.mouse;
      _beginResizeSession(resizeSection, event.position);
      return;
    }
    final section = _sectionAt(event.position);
    if (section == null) return;
    // 管理 ⋯ 按钮：点它不进长按/拖动，让按钮自己的 onTap 处理。
    if (_isOn(_moreKeys[section], event.position)) return;
    _activePointer = event.pointer;
    _activePointerIsMouse = event.kind == PointerDeviceKind.mouse;
    _pendingSection = section;
    _pointerDownPosition = event.position;
    if (_isOn(_handleKeys[section], event.position)) {
      // 整行「拖动排序」条：按下即拾起，滚动锁延到本次事件派发结束后再上。
      _startDrag(section, event.position, deferLock: true);
    } else {
      _pickupTimer = Timer(_kLongPress, () {
        _pickupTimer = null;
        final pending = _pendingSection;
        if (pending != null &&
            _dragSection == null &&
            _resizeSection == null &&
            mounted) {
          _startDrag(pending, _dragPointer);
        }
      });
    }
  }

  /// 指针移动：拖动中更新浮起卡片与候选顺序；未拾起则做滑动容差判定；
  /// 调整尺寸会话中更新跟手宽高与最近的档位候选。
  void handlePointerMove(PointerMoveEvent event) {
    if (event.pointer != _activePointer) return;
    if (event.kind == PointerDeviceKind.mouse && _activePointerIsMouse) {
      // 鼠标按键已全部松开却仍收到 move（抬起事件在窗口外丢失）：按松手收尾。
      if ((event.buttons & kPrimaryMouseButton) == 0) {
        _dragPointer = event.position;
        _finishActivePointerSession();
        return;
      }
    }
    _dragPointer = event.position;
    if (_resizeSection != null) {
      _updateResizeSession(event.position);
      return;
    }
    if (_dragSection != null) {
      _updateDrag(event.position);
      return;
    }
    if ((event.position - _pointerDownPosition).distance > _kSlop) {
      // 先滑动了：这是滚动/轻扫，不是长按拾起。
      _cancelPendingPointer(cancelDrag: false);
    }
  }

  /// 鼠标悬停（无按键）落在窗口内时，若仍有未收尾的鼠标会话说明抬起事件
  /// 在窗口外丢失，主动结束调整大小/拖动会话，保证浮起预览能退出。
  void handlePointerHover(PointerHoverEvent event) {
    if (_activePointer == null || !_activePointerIsMouse) return;
    if ((event.buttons & kPrimaryMouseButton) != 0) return;
    _finishActivePointerSession();
  }

  void handlePointerUp(PointerUpEvent event) {
    if (event.pointer != _activePointer) return;
    _dragPointer = event.position;
    _finishActivePointerSession();
  }

  void handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer != _activePointer) return;
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _pendingSection = null;
    _activePointer = null;
    _activePointerIsMouse = false;
    if (_resizeSection != null) {
      _cancelResizeSession();
      return;
    }
    if (_dragSection != null) {
      _endDrag(cancelled: true);
    }
  }

  /// 以正常松手收尾当前指针会话：调整大小按候选档位提交，拖动按落位提交。
  void _finishActivePointerSession() {
    if (_activePointer == null) return;
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _pendingSection = null;
    _activePointer = null;
    _activePointerIsMouse = false;
    if (_resizeSection != null) {
      _endResizeSession();
      return;
    }
    if (_dragSection != null) {
      _endDrag(cancelled: false);
    }
  }

  void _cancelPendingPointer({bool cancelDrag = true}) {
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _activePointer = null;
    _activePointerIsMouse = false;
    _pendingSection = null;
    if (cancelDrag && _dragSection != null) {
      _endDrag(cancelled: true);
    }
  }

  DiscoverSection? _sectionAt(Offset globalPosition) {
    for (final section in widget.config.visible) {
      final box = _itemKeys[section]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(globalPosition)) return section;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 长宽比调整会话（按住右下角弧线把手，宽高跟手变化，松手按档位吸附）
  // ---------------------------------------------------------------------------

  /// 可拖拽吸附的档位（不含整行：整行高度由内容决定，只能从管理面板选）。
  List<DiscoverSectionSize> _resizeTargets() => const [
        DiscoverSectionSize.compact,
        DiscoverSectionSize.wide,
        DiscoverSectionSize.tall,
        DiscoverSectionSize.large,
      ];

  Size _targetSizeOf(DiscoverSectionSize size, double cell) {
    const gap = DiscoverGridMetrics.gap;
    final big = cell * 2 + gap;
    return switch (size) {
      DiscoverSectionSize.compact => Size(cell, cell),
      DiscoverSectionSize.wide => Size(big, cell),
      DiscoverSectionSize.tall => Size(cell, big),
      DiscoverSectionSize.large => Size(big, big),
      DiscoverSectionSize.full => Size(double.infinity, cell),
    };
  }

  DiscoverSection? _resizeSectionAt(Offset globalPosition) {
    for (final entry in _resizeHandleKeys.entries) {
      if (_isOn(entry.value, globalPosition)) return entry.key;
    }
    return null;
  }

  void _beginResizeSession(DiscoverSection section, Offset pointerGlobal) {
    if (_resizeSection != null || _dragSection != null || _settling) return;
    _discardResizeSettle();
    final startSize = widget.config.sizeOf(section);
    if (startSize == DiscoverSectionSize.full) return;
    final rect = _globalRectOf(section);
    if (rect == null || _layoutCell <= 0) return;
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _resizeSection = section;
    _resizeStartPointer = pointerGlobal;
    _resizeStartRect = rect;
    _resizeStartSize = startSize;
    _resizeCandidateSize = startSize;
    _resizeCell = _layoutCell;
    // 浮起预览：Overlay 里跟手改宽高（槽位处显示占位）。
    _overlay = Overlay.of(context, rootOverlay: false);
    _floatingRect.value = _toOverlayLocal(rect);
    final entry = OverlayEntry(builder: (context) {
      return ValueListenableBuilder<Rect?>(
        valueListenable: _floatingRect,
        builder: (context, r, _) {
          if (r == null || _resizeSection == null) return const SizedBox.shrink();
          return Positioned(
            left: r.left,
            top: r.top,
            width: r.width,
            height: r.height,
            child: DiscoverFloatingCard(
              key: const ValueKey('discover-resize-preview'),
              section: section,
              size: widget.config.sizeOf(section),
              shape: widget.config.displayShapeFor(section),
              rotation: widget.config.displayRotationFor(section),
            ),
          );
        },
      );
    });
    _overlayEntry = entry;
    _overlay!.insert(entry);
    // 指针按下即锁滚动：延到本次事件派发结束后（替换手势识别器不能在派发中）。
    scheduleMicrotask(() {
      if (mounted && _resizeSection != null) _setDragLock(true);
    });
    AppHaptics.selectionClick(HapticCategory.control);
    if (mounted) setState(() {});
  }

  void _updateResizeSession(Offset pointerGlobal) {
    final section = _resizeSection;
    if (section == null) return;
    final dx = pointerGlobal.dx - _resizeStartPointer.dx;
    final dy = pointerGlobal.dy - _resizeStartPointer.dy;
    final cell = _resizeCell;
    const gap = DiscoverGridMetrics.gap;
    final minSide = cell * 0.62;
    final maxSide = cell * 2 + gap;
    final live = Size(
      (_resizeStartRect.width + dx).clamp(minSide, maxSide),
      (_resizeStartRect.height + dy).clamp(minSide, maxSide),
    );
    // 预览左上角固定（右下角跟手）；Overlay 坐标与全局坐标只差 Overlay 原点。
    _floatingRect.value = _toOverlayLocalOffset(_resizeStartRect.topLeft) & live;
    // 最近的可吸附目标（按「目标槽位与当前指针位置下矩形」的宽高距离）。
    DiscoverSectionSize best = _resizeCandidateSize ?? _resizeStartSize;
    var bestDistance = double.infinity;
    for (final candidate in _resizeTargets()) {
      if (!section.allowedSizes.contains(candidate)) continue;
      final target = _targetSizeOf(candidate, cell);
      final d = (live.width - target.width) * (live.width - target.width) +
          (live.height - target.height) * (live.height - target.height);
      if (d < bestDistance) {
        bestDistance = d;
        best = candidate;
      }
    }
    if (best != _resizeCandidateSize) {
      _resizeCandidateSize = best;
      final original = widget.config.sizeOf(section);
      _candidate = best == original ? null : widget.config.withSize(section, best);
      _dragWidgetCache.clear();
      AppHaptics.selectionClick(HapticCategory.control);
      if (mounted) setState(() {});
    }
  }

  void _endResizeSession() {
    final section = _resizeSection;
    if (section == null) return;
    final start = _resizeStartSize;
    final next = _resizeCandidateSize ?? start;
    final live = _floatingRect.value ?? _toOverlayLocal(_resizeStartRect);
    // 轻点（几乎没动）不改变大小；1×1 紧凑块没有右上 ⋯，点按把手等同点按整块，
    // 打开管理面板（面板里可改档位/外形/隐藏）。
    final tapped = (_dragPointer - _resizeStartPointer).distance <= _kSlop &&
        next == start;
    _resizeSection = null;
    _resizeCandidateSize = null;
    _candidate = null;
    _setDragLock(false);
    if (next != start) {
      widget.onConfigChanged?.call(widget.config.withSize(section, next));
      _announce('${section.label}已调整为${next.label}');
    }
    if (tapped && start == DiscoverSectionSize.compact) {
      _removeOverlay();
      _floatingRect.value = null;
      if (mounted) setState(() {});
      _showSectionMenu(section);
      return;
    }
    // 提交/取消后先让槽位按真实布局出现（帧后测量），再让浮起预览收敛过去。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final targetGlobal = _globalRectOf(section);
      final target =
          targetGlobal == null ? live : _toOverlayLocal(targetGlobal);
      _animateResizeSettle(live, target, section, next != start);
    });
    if (mounted) setState(() {});
  }

  /// 松手/取消后的收敛：浮起预览从当前尺寸过渡到目标槽位矩形，结束后移除预览，
  /// 并在有变化时给槽位播一次轻微回弹。
  void _animateResizeSettle(
    Rect from,
    Rect to,
    DiscoverSection section,
    bool changed,
  ) {
    _resizeSettleController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )
      ..addListener(() {
        final v = _resizeSettleAnimation?.value;
        if (v != null) _floatingRect.value = v;
      })
      ..addStatusListener(_onResizeSettleStatus);
    final controller = _resizeSettleController!;
    _resizeSettleAnimation = RectTween(begin: from, end: to).animate(
      CurvedAnimation(parent: controller, curve: Curves.easeOutBack),
    );
    _resizeSettleChanged = changed;
    _resizeSettleSection = section;
    controller
      ..reset()
      ..forward();
    if (mounted) setState(() {});
  }

  DiscoverSection? _resizeSettleSection;
  bool _resizeSettleChanged = false;

  void _onResizeSettleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    final section = _resizeSettleSection;
    final changed = _resizeSettleChanged;
    _resizeSettleSection = null;
    _resizeSettleChanged = false;
    _removeOverlay();
    _floatingRect.value = null;
    _resizeSettleAnimation = null;
    if (changed && section != null) _bounceResize(section);
    setState(() {});
  }

  /// 开始新的拖动/调整大小会话前，停掉尚未播完的调整大小收敛动画并移除
  /// 旧的浮起预览，避免旧 OverlayEntry 泄漏和两条动画同时写 [_floatingRect]。
  void _discardResizeSettle() {
    if (_resizeSettleSection == null &&
        !(_resizeSettleController?.isAnimating ?? false)) {
      return;
    }
    _resizeSettleController?.stop();
    _resizeSettleSection = null;
    _resizeSettleChanged = false;
    _resizeSettleAnimation = null;
    _removeOverlay();
    _floatingRect.value = null;
  }

  void _cancelResizeSession() {
    final section = _resizeSection;
    if (section == null) return;
    final live = _floatingRect.value;
    _resizeSection = null;
    _resizeCandidateSize = null;
    _candidate = null;
    _activePointer = null;
    _activePointerIsMouse = false;
    _setDragLock(false);
    _announce('已取消，${section.label}保持原大小');
    if (live != null) {
      final target = _toOverlayLocal(_resizeStartRect);
      _animateResizeSettle(live, target, section, false);
    } else {
      _removeOverlay();
      _floatingRect.value = null;
    }
    if (mounted) setState(() {});
  }

  /// TalkBack 步进动作：增大（+1）或缩小（-1）一档（在非整行档之间）。
  void _nudgeSize(DiscoverSection section, int delta) {
    if (!_canDrag || _dragSection != null || _settling || _resizeSection != null) {
      return;
    }
    if (!section.allowedSizes.contains(DiscoverSectionSize.large)) return;
    final targets = _resizeTargets();
    final current = widget.config.sizeOf(section);
    var index = targets.indexOf(current);
    if (index < 0) index = 1;
    final nextIndex = (index + delta).clamp(0, targets.length - 1);
    final next = targets[nextIndex];
    if (next == current) return;
    widget.onConfigChanged?.call(widget.config.withSize(section, next));
    _bounceResize(section);
    _announce('${section.label}已调整为${next.label}');
  }

  /// 调整大小刚提交：给该模块槽位播一次轻量弹簧回弹（轻微过冲后归 1）。
  /// 只包槽位内容，不影响布局矩形与命中；动画结束即停，无常驻 ticker。
  void _bounceResize(DiscoverSection section) {
    if (!mounted) return;
    final controller = _resizeBounceController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    if (!controller.isAnimating) controller.addStatusListener(_onResizeBounceStatus);
    controller.stop();
    _resizeBounceAnimation = CurvedAnimation(
      parent: controller,
      curve: Curves.easeOutBack,
    );
    _resizeBounceSection = section;
    controller
      ..reset()
      ..forward();
    if (mounted) setState(() {});
  }

  void _onResizeBounceStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    _resizeBounceSection = null;
    _resizeBounceAnimation = null;
    setState(() {});
  }

  // ---------------------------------------------------------------------------
  // 拖拽
  // ---------------------------------------------------------------------------

  Rect? _globalRectOf(DiscoverSection section) {
    final box = _itemKeys[section]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  Rect _toOverlayLocal(Rect globalRect) {
    final box = _overlay?.context.findRenderObject();
    if (box is! RenderBox || !box.attached) return globalRect;
    final topLeft = box.globalToLocal(globalRect.topLeft);
    return topLeft & globalRect.size;
  }

  Offset _toOverlayLocalOffset(Offset global) {
    final box = _overlay?.context.findRenderObject();
    if (box is! RenderBox || !box.attached) return global;
    return box.globalToLocal(global);
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
    _overlay = null;
  }

  void _startDrag(
    DiscoverSection section,
    Offset pointerGlobal, {
    bool deferLock = false,
  }) {
    if (_dragSection != null || _settling || _resizeSection != null) return;
    final rect = _globalRectOf(section);
    if (rect == null) return;
    _discardResizeSettle();
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _settleController?.stop();
    _settleController?.value = 0;

    final rects = <DiscoverSection, Rect>{};
    for (final s in widget.config.visible) {
      final r = _globalRectOf(s);
      if (r != null) rects[s] = r;
    }
    _dragStartRects = rects;
    _dragStartScroll = widget.scrollController?.hasClients == true
        ? widget.scrollController!.offset
        : 0;
    _dragSection = section;
    _candidate = widget.config;
    _dragPointer = pointerGlobal;
    _grabOffset = pointerGlobal - rect.topLeft;
    _dragSize = rect.size;
    _lastSlotKey = '';
    _dragWidgetCache.clear();

    _overlay = Overlay.of(context, rootOverlay: false);
    _floatingRect.value = _toOverlayLocal(rect);
    final entry = OverlayEntry(builder: (context) {
      return ValueListenableBuilder<Rect?>(
        valueListenable: _floatingRect,
        builder: (context, r, _) {
          if (r == null) return const SizedBox.shrink();
          final sec = _dragSection;
          if (sec == null) return const SizedBox.shrink();
          final size = widget.config.sizeOf(sec);
          return Positioned(
            left: r.left,
            top: r.top,
            width: r.width,
            height: r.height,
            child: DiscoverFloatingCard(
              key: const ValueKey('discover-floating-card'),
              section: sec,
              size: size,
              shape: widget.config.displayShapeFor(sec),
              rotation: widget.config.displayRotationFor(sec),
            ),
          );
        },
      );
    });
    _overlayEntry = entry;
    _overlay!.insert(entry);

    if (deferLock) {
      // 指针按下的原始事件仍在派发中：等它派发完再替换滚动识别器。
      scheduleMicrotask(() {
        if (mounted && _dragSection != null) _setDragLock(true);
      });
    } else {
      _setDragLock(true);
    }
    AppHaptics.mediumImpact(HapticCategory.gesture);
    _startAutoScroll();
    setState(() {});
  }

  void _updateDrag(Offset pointerGlobal) {
    final section = _dragSection;
    if (section == null || _settling) return;
    _dragPointer = pointerGlobal;
    final topLeftGlobal = pointerGlobal - _grabOffset;
    final topLeftOverlay = _toOverlayLocalOffset(topLeftGlobal);
    _floatingRect.value = topLeftOverlay & _dragSize;

    // 按拖动开始时的槽位几何判定目标（滚动后按滚动增量平移）。
    final scrollDelta = widget.scrollController?.hasClients == true
        ? widget.scrollController!.offset - _dragStartScroll
        : 0.0;
    DiscoverSection? hit;
    double bestDistance = double.infinity;
    DiscoverSection? nearest;
    for (final entry in _dragStartRects.entries) {
      final r = entry.value.translate(0, -scrollDelta);
      if (r.contains(pointerGlobal)) {
        hit = entry.key;
        break;
      }
      final d = _rectDistance(r, pointerGlobal);
      if (d < bestDistance) {
        bestDistance = d;
        nearest = entry.key;
      }
    }
    final target = hit ?? nearest;
    if (target == null || target == section) {
      if (_candidate != null && !_sameConfig(_candidate!, widget.config)) {
        _candidate = widget.config;
        setState(() {});
      }
      _lastSlotKey = '';
      return;
    }
    final visible = widget.config.visible;
    final from = visible.indexOf(section);
    final to = visible.indexOf(target);
    if (from < 0 || to < 0 || from == to) return;
    final next = widget.config.moveTo(from, to);
    if (_candidate == null || !_sameConfig(_candidate!, next)) {
      _candidate = next;
      setState(() {});
    }
    final key = '$to:${visible.length}';
    if (key != _lastSlotKey) {
      _lastSlotKey = key;
      AppHaptics.selectionClick(HapticCategory.control);
    }
  }

  void _endDrag({required bool cancelled}) {
    final section = _dragSection;
    if (section == null || _settling) return;
    _stopAutoScroll();
    final candidate = _candidate;
    final committed = !cancelled &&
        candidate != null &&
        !_sameConfig(candidate, widget.config);
    final current = _floatingRect.value ?? Rect.zero;
    if (committed) {
      widget.onConfigChanged?.call(candidate);
    }
    _settling = true;
    _candidate = committed ? candidate : widget.config;
    setState(() {});
    if (cancelled || !committed) {
      AppHaptics.lightImpact(HapticCategory.control);
    }
    final finalIndex = (committed ? candidate.visible : widget.config.visible)
            .indexOf(section) +
        1;
    _announce(cancelled
        ? '已取消，${section.label}回到原位'
        : committed
            ? '${section.label}已移动到第$finalIndex位'
            : '${section.label}保持原位');
    // 等提交后的布局生效，再测量占位槽位并做落位/回弹动画。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _dragSection != section) return;
      final targetGlobal = _globalRectOf(section);
      final target = targetGlobal == null
          ? _toOverlayLocal((current.topLeft + _grabOffset) & _dragSize)
          : _toOverlayLocal(targetGlobal);
      _animateSettle(current, target);
    });
  }

  void _abortDrag() {
    if (_dragSection == null) return;
    _stopAutoScroll();
    _settleController?.stop();
    _candidate = null;
    _settling = false;
    _dragSection = null;
    _dragWidgetCache.clear();
    _removeOverlay();
    _floatingRect.value = null;
    _setDragLock(false);
    if (mounted) setState(() {});
  }

  void _animateSettle(Rect from, Rect to) {
    _settleController ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(() {
        final v = _settleAnimation?.value;
        if (v != null) _floatingRect.value = v;
      });
    final controller = _settleController!;
    _settleAnimation = RectTween(begin: from, end: to).animate(
      CurvedAnimation(parent: controller, curve: Curves.easeOutCubic),
    );
    controller
      ..reset()
      ..forward().whenComplete(() {
        if (!mounted) return;
        _finishSettle();
      });
  }

  void _finishSettle() {
    _removeOverlay();
    _floatingRect.value = null;
    _settleAnimation = null;
    _dragWidgetCache.clear();
    _settling = false;
    _candidate = null;
    _dragSection = null;
    _setDragLock(false);
    if (mounted) setState(() {});
  }

  static double _rectDistance(Rect r, Offset p) {
    final dx = p.dx < r.left
        ? r.left - p.dx
        : (p.dx > r.right ? p.dx - r.right : 0.0);
    final dy = p.dy < r.top
        ? r.top - p.dy
        : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
    return dx + dy;
  }

  // ---- 拖动时靠近视口上下边缘自动滚动 ----
  void _startAutoScroll() {
    if (_autoScrollTicker != null) return;
    _lastTickElapsed = Duration.zero;
    _autoScrollTicker = createTicker(_onAutoScrollTick)..start();
  }

  void _stopAutoScroll() {
    _autoScrollTicker?.dispose();
    _autoScrollTicker = null;
  }

  void _onAutoScrollTick(Duration elapsed) {
    final controller = widget.scrollController;
    if (_dragSection == null || controller == null || !controller.hasClients) {
      return;
    }
    final dt = (elapsed - _lastTickElapsed).inMicroseconds / 1e6;
    _lastTickElapsed = elapsed;
    if (dt <= 0) return;
    final position = controller.position;
    final render = position.context.notificationContext?.findRenderObject();
    double velocity = 0;
    if (render is RenderBox && render.attached && render.hasSize) {
      final viewportTop = render.localToGlobal(Offset.zero).dy;
      final viewportBottom = viewportTop + render.size.height;
      const edge = 64.0;
      if (_dragPointer.dy < viewportTop + edge) {
        final depth = ((viewportTop + edge - _dragPointer.dy) / edge).clamp(0.0, 1.0);
        velocity = -_kAutoScrollMaxSpeed * depth;
      } else if (_dragPointer.dy > viewportBottom - edge) {
        final depth = ((_dragPointer.dy - (viewportBottom - edge)) / edge).clamp(0.0, 1.0);
        velocity = _kAutoScrollMaxSpeed * depth;
      }
    }
    if (velocity == 0) return;
    final next = (position.pixels + velocity * dt)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (next != position.pixels) {
      controller.jumpTo(next);
      _updateDrag(_dragPointer);
    }
  }

  static const double _kAutoScrollMaxSpeed = 800;

  void _announce(String message) {
    try {
      // 语义播报：拖动/取消/隐藏后的状态变化，TalkBack 可听。
      // ignore: deprecated_member_use
      SemanticsService.announce(message, Directionality.of(context));
    } catch (_) {
      // 测试环境或平台不支持播报时忽略。
    }
  }

  // ---------------------------------------------------------------------------
  // 配置修改（编辑态内即时生效）
  // ---------------------------------------------------------------------------

  void _commit(DiscoverSectionConfig next) {
    widget.onConfigChanged?.call(next);
  }

  void _hide(DiscoverSection section) {
    final previous = widget.config;
    final hide = widget.onHide;
    if (hide != null) {
      hide(section, previous);
    } else {
      _commit(previous.toggle(section));
    }
    _announce('已隐藏${section.label}');
  }

  Future<void> _showSectionMenu(DiscoverSection section) async {
    await showGlassM3EModalSheet<void>(
      context: context,
      builder: (ctx) => _SectionMenuSheet(
        section: section,
        config: widget.config,
        onChanged: _commit,
        onHide: () => _hide(section),
      ),
    );
  }

  /// 编辑态页尾「恢复默认」：按平台默认布局重置并落盘。
  void _resetToDefaults() {
    _commit(DiscoverSectionConfig.platformDefaults());
  }

  /// 编辑态页尾「添加组件」：列出被隐藏的模块，点按恢复显示。
  Future<void> _showAddModuleSheet() async {
    await showGlassM3EModalSheet<void>(
      context: context,
      builder: (ctx) => _AddModuleSheet(
        config: widget.config,
        onChanged: _commit,
      ),
    );
  }

  /// 长按模块进入编辑模式：先给一次手势类震动再进编辑态。
  ///
  /// 类别 gesture 有独立设置开关，全站总开关也由 AppHaptics 统一收口；
  /// 底部「编辑」按钮的点按入口不在这里，故不震（用户只要求长按反馈）。
  void _onEditLongPress() {
    AppHaptics.longPress(HapticCategory.gesture);
    widget.onEdit();
  }

  // ---------------------------------------------------------------------------
  // 构建
  // ---------------------------------------------------------------------------

  /// 各模块内容（由页面按档位分发：整行档完整内容，紧凑档轻量卡片）。
  ///
  /// 拖动期间返回首次构建的同一个 Widget 实例，候选顺序变化时不重新调用
  /// 页面 builder，避免模块业务子树随拖动重建。
  Widget _buildSectionFor(DiscoverSection section) {
    if (_dragSection != null || _settling || _resizeSection != null) {
      return _dragWidgetCache.putIfAbsent(section, () => widget.sectionBuilder(section));
    }
    return widget.sectionBuilder(section);
  }

  bool _sameConfig(DiscoverSectionConfig a, DiscoverSectionConfig b) {
    if (identical(a, b)) return true;
    // availableCardCount / hiddenCardSlots 都是 visible getter 的输入：
    // 冷启动时卡片数从 0 变 N，若不计入缓存键，网格会命中旧空布局，
    // 卡片要等进入编辑态使缓存失效后才显示。
    if (a.availableCardCount != b.availableCardCount) return false;
    if (a.hiddenCardSlots.length != b.hiddenCardSlots.length) return false;
    for (final s in a.hiddenCardSlots) {
      if (!b.hiddenCardSlots.contains(s)) return false;
    }
    if (a.cardUiSections.length != b.cardUiSections.length) return false;
    for (final s in a.cardUiSections) {
      if (!b.cardUiSections.contains(s)) return false;
    }
    if (a.order.length != b.order.length) return false;
    for (var i = 0; i < a.order.length; i++) {
      if (a.order[i] != b.order[i]) return false;
    }
    if (a.hidden.length != b.hidden.length) return false;
    for (final section in a.hidden) {
      if (!b.hidden.contains(section)) return false;
    }
    if (a.sizes.length != b.sizes.length) return false;
    for (final e in a.sizes.entries) {
      if (b.sizes[e.key] != e.value) return false;
    }
    if (a.shapes.length != b.shapes.length) return false;
    for (final e in a.shapes.entries) {
      if (b.shapes[e.key] != e.value) return false;
    }
    if (a.rotations.length != b.rotations.length) return false;
    for (final e in a.rotations.entries) {
      if (b.rotations[e.key] != e.value) return false;
    }
    return true;
  }

  /// 格子分带里的模块单元：编辑态是简化编辑块，运行态是真实内容卡片。
  ///
  /// 非整行档使用该模块的 MD3E 外形（[DiscoverCardShape]）：容器底色走
  /// [discoverCardDecoration]，内容走 [discoverCardClip]；`rounded` 时仍是
  /// 原来的圆角矩形。
  Widget _buildGridSlot({
    required DiscoverSection section,
    required DiscoverSectionSize size,
    required bool hidden,
    required DiscoverSectionConfig config,
  }) {
    final editing = widget.editing;
    final radius = discoverTileRadius(size);
    // 整行档（非 FM）外形已回落为圆角：渲染一律用 displayShapeFor。
    final shape = config.displayShapeFor(section);
    final rotation = config.displayRotationFor(section);
    Widget child;
    if (hidden) {
      child = DiscoverPlaceholder(radius: radius, shape: shape, rotation: rotation);
    } else if (editing) {
      child = DiscoverEditTile(
        section: section,
        size: size,
        shape: shape,
        rotation: rotation,
        handleKey: _resizeHandleKeyFor(section),
        moreKey: _moreKeyFor(section),
        onMore: () => _showSectionMenu(section),
        onNextSize: () => _nudgeSize(section, 1),
        onPreviousSize: () => _nudgeSize(section, -1),
      );
    } else {
      // 真实内容：容器用主题色角色（MD3E）+ 模块外形；内容按外形裁剪。
      final tile = DecoratedBox(
        decoration: discoverCardDecoration(
          shape: shape,
          radius: radius,
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          rotation: rotation,
        ),
        child: discoverCardClip(
          shape: shape,
          radius: radius,
          rotation: rotation,
          child: DiscoverSlotShape(
            shape: shape,
            rotation: rotation,
            child: _buildSectionFor(section),
          ),
        ),
      );
      child = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: _onEditLongPress,
        child: tile,
      );
    }
    // 拖动/调整大小中：槽位里是占位（浮起预览在 Overlay 里跟手）。
    final Widget? bounce = editing &&
            _resizeBounceSection == section &&
            _resizeBounceAnimation != null
        ? _ResizeBounceBubble(
            key: ValueKey('discover-resize-pop-${section.name}'),
            animation: _resizeBounceAnimation!,
            child: child,
          )
        : null;
    return KeyedSubtree(
      key: _keyFor(section),
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [bounce ?? child],
      ),
    );
  }

  /// 整行模块单元。
  Widget _buildFullSlot({
    required DiscoverSection section,
    required DiscoverSectionSize size,
    required bool hidden,
  }) {
    final editing = widget.editing;
    final content = _buildSectionFor(section);
    final radius = discoverTileRadius(size);
    if (hidden) {
      // 正在被拖动：保留占位与原高度，真实内容不可见/不命中（不销毁 State）。
      return KeyedSubtree(
        key: _keyFor(section),
        child: Stack(
          children: [
            Opacity(
              opacity: 0,
              child: IgnorePointer(
                child: ExcludeSemantics(child: content),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(child: DiscoverPlaceholder(radius: radius)),
            ),
          ],
        ),
      );
    }
    if (editing) {
      // 编辑态：整行模块收起为一条标题 + 管理/拖动手柄；真实内容 Offstage
      // 留在树里，退出编辑后播放/轮播状态不丢。
      return KeyedSubtree(
        key: _keyFor(section),
        child: Stack(
          children: [
            Offstage(
              offstage: true,
              child: ExcludeSemantics(child: IgnorePointer(child: content)),
            ),
            Container(
              height: 64,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(radius),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  Icon(section.icon,
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      section.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                  _FullManageButton(
                    key: _moreKeyFor(section),
                    section: section,
                    onTap: () => _showSectionMenu(section),
                  ),
                  DiscoverDragHandle(
                    key: _handleKeyFor(section),
                    section: section,
                  ),
                  const SizedBox(width: 4),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return KeyedSubtree(
      key: _keyFor(section),
      child: SizedBox(
        width: double.infinity,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: _onEditLongPress,
          child: content,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SliverLayoutBuilder(builder: (context, constraints) {
      final width = constraints.crossAxisExtent;
      final config = widget.config;
      final editing = widget.editing;
      final candidate = _candidate;
      final dragSection = _dragSection;
      final resizeSection = _resizeSection;
      final bounceSection = _resizeBounceSection;
      final cached = _cachedResult;
      if (cached != null &&
          _cachedWidth == width &&
          _cachedEditing == editing &&
          _cachedSectionBuilder == widget.sectionBuilder &&
          _cachedOnEdit == widget.onEdit &&
          _cachedOnEditingDone == widget.onEditingDone &&
          _cachedOnManage == widget.onManage &&
          _cachedOnConfigChanged == widget.onConfigChanged &&
          _cachedStatus == widget.status &&
          _cachedDrag == dragSection &&
          _cachedSettling == _settling &&
          _cachedResizeSection == resizeSection &&
          _cachedBounce == bounceSection &&
          _cachedConfig != null &&
          _cachedCandidate != null &&
          _sameConfig(_cachedConfig!, config) &&
          _sameConfig(_cachedCandidate!, candidate ?? config)) {
        return cached;
      }
      final activeConfig = candidate ?? config;
      final layout = computeDiscoverGridLayout(
        visible: activeConfig.visible,
        sizeOf: activeConfig.sizeOf,
        width: width,
      );
      _layoutCell = layout.cell;

      final rows = <Widget>[];
      if (widget.status != null && activeConfig.visible.isNotEmpty) {
        rows.add(SliverToBoxAdapter(child: widget.status));
      }
      const pad = DiscoverGridMetrics.horizontalPadding;
      var bandIndex = 0;
      for (final band in layout.bands) {
        // 编辑态的模块块是实心卡片，分带之间若直接相接会读作「贴在一起」。
        // 运行态保持原样（分带间 0 间距，由整行模块自身的高度/留白承担节奏）；
        // 只在编辑态相邻分带之间插入一段留白，间距与带内 cell 间距同源常量。
        if (editing && bandIndex > 0) {
          rows.add(const SliverToBoxAdapter(
            child: SizedBox(height: DiscoverGridMetrics.bandSpacing),
          ));
        }
        bandIndex++;
        if (band.isFull) {
          final section = band.fullSection!;
          final hidden = section == dragSection;
          rows.add(SliverToBoxAdapter(
            key: ValueKey('discover-band-full-${section.name}'),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: pad),
              child: KeyedSubtree(
                key: ValueKey('discover-slot-${section.name}'),
                child: _buildFullSlot(
                  section: section,
                  size: activeConfig.sizeOf(section),
                  hidden: hidden,
                ),
              ),
            ),
          ));
        } else {
          rows.add(SliverToBoxAdapter(
            key: ValueKey('discover-band-${band.items.first.section.name}'),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DiscoverGridMetrics.gridHorizontalPadding,
              ),
              child: SizedBox(
                height: band.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final item in band.items)
                      AnimatedPositioned(
                        key: ValueKey('discover-slot-${item.section.name}'),
                        duration: dragSection != null || _settling
                            ? const Duration(milliseconds: 220)
                            : Duration.zero,
                        curve: Curves.easeOutCubic,
                        left: item.rect.left,
                        top: item.rect.top,
                        width: item.rect.width,
                        height: item.rect.height,
                        child: _buildGridSlot(
                          section: item.section,
                          size: item.size,
                          hidden: item.section == dragSection ||
                              item.section == _resizeSection,
                          config: activeConfig,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ));
        }
      }

      rows.add(SliverToBoxAdapter(
        key: const ValueKey('discover-footer'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 80),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (editing)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    '长按模块拖动换位；按住右下角弧线拖动调整卡片长宽比；点右上角 ⋯ 改档位、外形或隐藏',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              Center(
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    // 旧底部管理弹层仅 TV 保留（遥控器不适合页面拖拽）；
                    // 手机端排序/显隐/档位/外形全部走编辑态 ⋯ 菜单，不再出现此按钮。
                    if (editing && kTvBuild && widget.onManage != null)
                      TvCardFocus(
                        onSelect: widget.onManage!,
                        debugLabel: 'discover-manage',
                        child: M3ETextButton(
                          key: const ValueKey('discover-manage'),
                          onPressed: widget.onManage,
                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.tune),
                            Gap(AppSpacing.sm),
                            Text('模块设置'),
                          ]),
                        ),
                      ),
                    if (editing)
                      TvCardFocus(
                        onSelect: _showAddModuleSheet,
                        debugLabel: 'discover-add',
                        child: M3ETextButton(
                          key: const ValueKey('discover-add-module'),
                          onPressed: _showAddModuleSheet,
                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.add_circle_outline),
                            Gap(AppSpacing.sm),
                            Text('添加组件'),
                          ]),
                        ),
                      ),
                    if (editing)
                      TvCardFocus(
                        onSelect: _resetToDefaults,
                        debugLabel: 'discover-reset-default',
                        child: M3ETextButton(
                          key: const ValueKey('discover-reset-default'),
                          onPressed: _resetToDefaults,
                          child: const Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.restore),
                            Gap(AppSpacing.sm),
                            Text('恢复默认'),
                          ]),
                        ),
                      ),
                    TvCardFocus(
                      onSelect: editing
                          ? (widget.onEditingDone ?? widget.onEdit)
                          : widget.onEdit,
                      debugLabel: 'discover-edit',
                      child: M3ETextButton(
                        key: const ValueKey('discover-edit'),
                        onPressed: editing
                            ? (widget.onEditingDone ?? widget.onEdit)
                            : widget.onEdit,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(editing ? Icons.check : Icons.edit_outlined),
                          const Gap(AppSpacing.sm),
                          Text(editing ? '完成' : '编辑'),
                        ]),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ));

      final result = SliverMainAxisGroup(slivers: rows);
      _cachedConfig = config;
      _cachedCandidate = candidate ?? config;
      _cachedWidth = width;
      _cachedEditing = editing;
      _cachedDrag = dragSection;
      _cachedSettling = _settling;
      _cachedResizeSection = resizeSection;
      _cachedBounce = bounceSection;
      _cachedSectionBuilder = widget.sectionBuilder;
      _cachedOnEdit = widget.onEdit;
      _cachedOnEditingDone = widget.onEditingDone;
      _cachedOnManage = widget.onManage;
      _cachedOnConfigChanged = widget.onConfigChanged;
      _cachedStatus = widget.status;
      _cachedResult = result;
      return result;
    });
  }
}

class _FullManageButton extends StatelessWidget {
  const _FullManageButton({super.key, required this.section, required this.onTap});

  final DiscoverSection section;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final label = '管理${section.label}';
    return Semantics(
      container: true,
      button: true,
      label: label,
      child: Tooltip(
        message: label,
        child: GestureDetector(
          key: ValueKey('discover-more-${section.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: cs.secondaryContainer,
                  shape: BoxShape.circle,
                ),
                child: Icon(Icons.more_horiz, size: 20, color: cs.onSecondaryContainer),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 调整长宽比/切档位提交后的槽位回弹：只缩放槽位内容（0.9 → 1.04 → 1 的
/// 轻过冲），不改布局矩形、不影响命中；由网格层的 AnimationController 驱动，
/// 结束即停。
class _ResizeBounceBubble extends StatelessWidget {
  const _ResizeBounceBubble({super.key, required this.child, required this.animation});

  final Widget child;
  final Animation<double>? animation;

  @override
  Widget build(BuildContext context) {
    final anim = animation;
    if (anim == null) return child;
    return AnimatedBuilder(
      animation: anim,
      child: child,
      builder: (context, child) {
        final v = anim.value;
        // 先把 0→1 的 easeOutBack 映射成 0.9→1.0 的轻微回弹（过冲 ≈1.04）。
        final scale = 0.90 + 0.10 * v;
        return Transform.scale(
          scale: scale,
          alignment: Alignment.center,
          child: child,
        );
      },
    );
  }
}

/// 单行横向滚动的外形选择条：每项「形状在上、文字在下」的大卡片。
///
/// 整行档位（非 FM）下整体禁用（变灰、不可点）——此时该模块外形已回落为圆角。
class _ShapeStrip extends StatelessWidget {
  const _ShapeStrip({
    required this.section,
    required this.current,
    required this.enabled,
    required this.onSelected,
    this.rotation = 0,
  });

  final DiscoverSection section;
  final DiscoverCardShape current;
  final bool enabled;
  final ValueChanged<DiscoverCardShape> onSelected;

  /// 当前外形的旋转角度：只作用于选中项的缩略图，直观看到旋转后的轮廓。
  final int rotation;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      ignoring: !enabled,
      child: Opacity(
        opacity: enabled ? 1 : 0.38,
        // Windows 桌面默认的 ScrollBehavior 不允许鼠标拖拽滚动；外形条在窄
        // 弹层里会横向溢出，这里显式放开鼠标/触控板按住左键左右拖动。
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(
            dragDevices: {
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.stylus,
              PointerDeviceKind.trackpad,
              PointerDeviceKind.invertedStylus,
            },
          ),
          child: SingleChildScrollView(
            key: ValueKey('discover-shape-strip-${section.name}'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < DiscoverCardShape.values.length; i++) ...[
                if (i > 0) const SizedBox(width: 8),
                _ShapeStripOption(
                  section: section,
                  shape: DiscoverCardShape.values[i],
                  selected: DiscoverCardShape.values[i] == current,
                  rotation: DiscoverCardShape.values[i] == current ? rotation : 0,
                  enabled: enabled,
                  onTap: () => onSelected(DiscoverCardShape.values[i]),
                ),
              ],
            ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ShapeStripOption extends StatelessWidget {
  const _ShapeStripOption({
    required this.section,
    required this.shape,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.rotation = 0,
  });

  final DiscoverSection section;
  final DiscoverCardShape shape;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;
  final int rotation;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = enabled ? shape.label : '${shape.label}，整行档位不可选';
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: label,
      child: GestureDetector(
        key: ValueKey('discover-shape-${section.name}-${shape.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 76,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: selected ? cs.secondaryContainer : Colors.transparent,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: selected ? cs.primary : cs.outlineVariant.withValues(alpha: 0.4),
                    width: selected ? 1.6 : 1,
                  ),
                ),
                alignment: Alignment.center,
                child: DiscoverShapeSwatch(
                  shape: shape,
                  size: 42,
                  selected: selected,
                  rotation: rotation,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                shape.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: tt.labelSmall?.copyWith(
                  color: selected ? cs.primary : cs.onSurfaceVariant,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「添加组件」面板：列出被用户隐藏的模块，点按恢复显示。
///
/// 与 [_SectionMenuSheet] 同口径：状态存在弹层自身，每次操作回调到网格层落盘，
/// 不依赖 Navigator.pop 返回值（玻璃弹层动画期间 pop 的返回值时机不可靠）。
class _AddModuleSheet extends StatefulWidget {
  const _AddModuleSheet({required this.config, required this.onChanged});

  final DiscoverSectionConfig config;
  final ValueChanged<DiscoverSectionConfig> onChanged;

  @override
  State<_AddModuleSheet> createState() => _AddModuleSheetState();
}

class _AddModuleSheetState extends State<_AddModuleSheet> {
  late DiscoverSectionConfig _config = widget.config;

  void _restore(DiscoverSection section) {
    final next = _config.restore(section);
    setState(() => _config = next);
    AppHaptics.lightImpact(HapticCategory.control);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final hidden = _config.hiddenComponents;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text('添加组件', style: Theme.of(context).textTheme.titleMedium),
            ),
            if (hidden.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: Text('暂无可添加的组件',
                      style: Theme.of(context)
                          .textTheme
                          .bodyMedium
                          ?.copyWith(color: cs.onSurfaceVariant)),
                ),
              )
            else
              for (final section in hidden)
                ListTile(
                  key: ValueKey('discover-add-item-${section.name}'),
                  leading: Icon(section.icon, color: cs.primary),
                  title: Text(section.label),
                  subtitle: const Text('已隐藏，点按添加回发现页'),
                  trailing: Icon(Icons.add, color: cs.primary),
                  onTap: () => _restore(section),
                ),
          ],
        ),
      ),
    );
  }
}

/// 模块管理面板：改尺寸档位、前后移动、卡片 UI 开关、隐藏。
///
/// 所有操作都可通过点击完成（TalkBack 无需拖拽）。每次操作立即回调到网格层
/// （不依赖 Navigator.pop 返回结果：M3E/玻璃弹层在动画期间 pop 的返回值时机
/// 不可靠，故用回调而不是返回值）。
class _SectionMenuSheet extends StatefulWidget {
  const _SectionMenuSheet({
    required this.section,
    required this.config,
    required this.onChanged,
    required this.onHide,
  });

  final DiscoverSection section;
  final DiscoverSectionConfig config;
  final ValueChanged<DiscoverSectionConfig> onChanged;
  final VoidCallback onHide;

  @override
  State<_SectionMenuSheet> createState() => _SectionMenuSheetState();
}

class _SectionMenuSheetState extends State<_SectionMenuSheet> {
  late DiscoverSectionConfig _config = widget.config;

  DiscoverSection get _section => widget.section;

  DiscoverSection? get _prevVisible {
    final vis = _config.visible;
    final i = vis.indexOf(_section);
    if (i <= 0) return null;
    return vis[i - 1];
  }

  DiscoverSection? get _nextVisible {
    final vis = _config.visible;
    final i = vis.indexOf(_section);
    if (i < 0 || i >= vis.length - 1) return null;
    return vis[i + 1];
  }

  void _apply(DiscoverSectionConfig next) {
    if (mounted) setState(() => _config = next);
    widget.onChanged(next);
  }

  void _moveToOrderIndex(DiscoverSection target) {
    final from = _config.order.indexOf(_section);
    final to = _config.order.indexOf(target);
    if (from < 0 || to < 0) return;
    _apply(_config.moveTo(from, to));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final currentSize = _config.sizeOf(_section);
    final cardOn = _config.cardUiFor(_section);
    final currentShape = _config.shapeOf(_section);
    final isFm = _section == DiscoverSection.personalFm;
    final shapeSelectable = _config.shapeSelectableFor(_section);
    final currentRotation = _config.rotationOf(_section);
    final canRotate = _config.canRotateShape(_section);
    final nextRotation = (currentRotation + 90) % 360;
    final shapeTitle = isFm
        ? '歌曲封面外形'
        : (shapeSelectable ? '外形' : '外形（整行固定圆角矩形）');
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
              child: Row(
                children: [
                  Icon(_section.icon, color: cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('管理${_section.label}', style: tt.titleMedium),
                  ),
                ],
              ),
            ),
            if (isFm)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                child: Text(
                  '固定整行，仅可上下移动位置或隐藏；外形作用于卡片内的歌曲封面',
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child:
                    Text('尺寸', style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final size in _section.allowedSizes)
                    ChoiceChip(
                      key: ValueKey('discover-size-${_section.name}-${size.name}'),
                      label: Text(size.label),
                      selected: size == currentSize,
                      onSelected: (_) => _apply(_config.withSize(_section, size)),
                    ),
                ],
              ),
              const SizedBox(height: 12),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      shapeTitle,
                      style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
                  if (!shapeSelectable)
                    Text(
                      '选小档后可改',
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    )
                  else
                    Tooltip(
                      message: '旋转外形，当前 $currentRotation°，点按转到 $nextRotation°',
                      child: Semantics(
                        container: true,
                        button: true,
                        enabled: canRotate,
                        label: '旋转${_section.label}外形，当前 $currentRotation°',
                        child: TextButton.icon(
                          key: ValueKey('discover-shape-rotate-${_section.name}'),
                          onPressed: canRotate
                              ? () => _apply(_config.withRotation(_section, nextRotation))
                              : null,
                          icon: const Icon(Icons.rotate_right, size: 18),
                          label: Text(
                            canRotate ? '旋转 $currentRotation°' : '旋转不可用',
                            style: tt.labelMedium,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (!shapeSelectable)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Text(
                  '整行档位固定为圆角矩形；切回小档后外形按钮恢复可用',
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              )
            else if (!canRotate)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                child: Text(
                  '圆角矩形旋转无变化；换成其它外形后可旋转',
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
              )
            else
              const SizedBox(height: 4),
            _ShapeStrip(
              section: _section,
              current: currentShape,
              rotation: currentRotation,
              enabled: shapeSelectable,
              onSelected: (shape) => _apply(_config.withShape(_section, shape)),
            ),
            const SizedBox(height: 12),
            if (_section.supportsCardUi)
              AppSwitchTile(
                key: ValueKey('discover-menu-card-ui-${_section.name}'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: const Text('卡片 UI'),
                subtitle: const Text('整行档使用轮播 / 大卡形态'),
                value: cardOn,
                onChanged: (v) => _apply(_config.withSectionCardUi(_section, v)),
              ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: const Icon(Icons.keyboard_arrow_up),
              title: const Text('向前移动'),
              enabled: _prevVisible != null,
              onTap: _prevVisible == null
                  ? null
                  : () => _moveToOrderIndex(_prevVisible!),
            ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              leading: const Icon(Icons.keyboard_arrow_down),
              title: const Text('向后移动'),
              enabled: _nextVisible != null,
              onTap: _nextVisible == null
                  ? null
                  : () => _moveToOrderIndex(_nextVisible!),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: M3ETextButton(
                    key: const ValueKey('discover-menu-hide'),
                    onPressed: () {
                      widget.onHide();
                      Navigator.of(context).maybePop();
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.visibility_off_outlined, color: cs.error),
                        const Gap(AppSpacing.sm),
                        Text('隐藏此模块', style: TextStyle(color: cs.error)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: M3EFilledButton(
                    key: const ValueKey('discover-menu-done'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('完成'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
