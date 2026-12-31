import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show
        Drag,
        DragEndDetails,
        DragStartDetails,
        DragUpdateDetails,
        PointerDeviceKind,
        PointerHoverEvent,
        VelocityTracker,
        kPrimaryMouseButton;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';

import '../../core/build_flags.dart';
import '../../core/services/device_memory_info.dart';
import '../../core/glass/glass_mode.dart';
import '../../core/layout/bottom_chrome_frost.dart';
import '../../core/remote/tv_card_focus.dart';
import '../../core/theme/app_dimens.dart';
import '../../core/theme/ios_motion.dart';
import '../../core/utils/app_haptics.dart';
import 'discover_grid_layout.dart';
import 'discover_grid_reorder.dart';
import 'discover_section_popover.dart';
import 'discover_sections.dart';
import 'discover_tile.dart';

/// 发现页模块网格（Launcher 化）。
///
/// 结构仍是 sliver：整行模块各自是 `SliverToBoxAdapter`，格子分带是一条
/// `SliverToBoxAdapter`（内部 Stack 定位）。Widget 描述可以预先构造，但 Element
/// 只在 sliver 进入视口/缓存区时挂载，懒加载语义不变。
///
/// 编辑态下各模块**仍是真实内容**，只是盖一层半透明覆盖层
/// （[DiscoverEditVeil]）、内容被屏蔽交互与语义；右上 ⋯ 打开锚点悬浮窗
/// （[DiscoverPopoverRoute]），右下圆角把手调整大小。拖动 / 调尺寸时，槽位里
/// 换成占位，同一份内容靠 GlobalKey 搬到浮起预览里（见 [_contentKeyFor]）。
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
    this.addButtonKey,
  });

  final DiscoverSectionConfig config;
  final Widget Function(DiscoverSection) sectionBuilder;
  final VoidCallback onEdit;
  final Widget? status;

  /// 是否处于编辑态。
  final bool editing;

  /// 编辑态下点「完成」的回调（null 时退回 [onEdit]）。
  final VoidCallback? onEditingDone;

  /// 打开 TV 专用的模块管理弹层（遥控器不适合页面拖拽）。
  final VoidCallback? onManage;

  /// 提交配置变更（排序、档位、隐藏、卡片 UI）。
  final ValueChanged<DiscoverSectionConfig>? onConfigChanged;

  /// 隐藏模块并需要撤销时优先走这里（页面负责撤销条）；null 时直接提交。
  final void Function(DiscoverSection section, DiscoverSectionConfig previous)? onHide;

  /// 拖动开始/结束（true = 正在拖动）——页面据此锁住滚动，避免拖拽带滚页面。
  final ValueChanged<bool>? onDragActiveChanged;

  /// 发现页主滚动控制器（拖动到边缘时自动滚动用）。
  final ScrollController? scrollController;

  /// 编辑态「添加」按钮的锚点 key（非 TV 时由页面底部 Vibrant 悬浮工具栏持有；
  /// 悬浮窗据此定位到该按钮上方）。null 时退回页尾按钮内置的 key。
  final GlobalKey? addButtonKey;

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
  bool? _cachedLazy;
  DiscoverSection? _cachedDrag;
  DiscoverSection? _cachedFloating;
  bool? _cachedSettling;
  DiscoverSection? _cachedResizeSection;
  DiscoverSection? _cachedBounce;
  Widget? _cachedResult;

  /// 拖动期间缓存的模块内容 Widget：候选顺序变化时复用同一份 widget 实例，
  /// Flutter updateChild 遇到 identical widget 会直接短路，模块 builder 不会被
  /// 重复调用、业务子树不重建。
  final Map<DiscoverSection, Widget> _dragWidgetCache = {};

  /// 缓存里那份内容构建时的档位：浮起预览据此决定要不要给内容保底布局
  /// （整行内容按整宽设计，缩小时只能裁剪；小卡片按活尺寸实时布局）。
  /// 不能用 `widget.config.sizeOf(section)`：「整行 → 小档」提交后的收敛期里
  /// 配置已是新档位，但预览里搬的还是提交前的整行内容。
  final Map<DiscoverSection, DiscoverSectionSize> _dragWidgetTiers = {};

  // ---- 拖动会话 ----
  final Map<DiscoverSection, GlobalKey> _itemKeys = {};
  final Map<DiscoverSection, GlobalKey> _moreKeys = {};
  DiscoverSection? _dragSection;
  DiscoverSectionConfig? _candidate;
  bool _settling = false;
  Offset _dragPointer = Offset.zero;
  Offset _grabOffset = Offset.zero;
  Size _dragSize = Size.zero;
  double _dragStartScroll = 0;
  DiscoverReorderTracker? _reorderTracker;
  double _layoutCell = 0;
  OverlayEntry? _overlayEntry;
  OverlayState? _overlay;
  final ValueNotifier<Rect?> _floatingRect = ValueNotifier(null);
  String _lastSlotKey = '';

  // ---- 长宽比调整会话（按住右下角圆角把手，宽高跟手变化） ----
  DiscoverSection? _resizeSection;
  Offset _resizeStartPointer = Offset.zero;
  Rect _resizeStartRect = Rect.zero;
  DiscoverSectionSize _resizeStartSize = DiscoverSectionSize.wide;
  DiscoverSectionSize? _resizeCandidateSize;
  double _resizeCell = 0;
  double _resizeStartScroll = 0;

  // ---- 尺寸回弹（调整/切档位提交后的轻量弹簧，一次性播放） ----
  AnimationController? _resizeBounceController;
  Animation<double>? _resizeBounceAnimation;
  DiscoverSection? _resizeBounceSection;

  /// 回弹的缩放行程：0.9 → 1.0（见 [_bounceResize]）。
  static final Animatable<double> _resizeBounceTween = Tween<double>(begin: 0.9, end: 1.0);

  // ---- 指针会话（长按拾起） ----
  int? _activePointer;
  bool _activePointerIsMouse = false;
  DiscoverSection? _pendingSection;
  Offset _pointerDownPosition = Offset.zero;
  Timer? _pickupTimer;
  static const Duration _kLongPress = Duration(milliseconds: 350);
  static const double _kSlop = 12;

  // ---- 第二根手指滚动（主指针拖动/调尺寸时并行驱动页面） ----
  int? _scrollPointer;
  Drag? _scrollDrag;
  VelocityTracker? _scrollVelocity;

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

  // ---- 锚点悬浮窗（模块 ⋯ / 页尾「添加」） ----
  DiscoverPopoverRoute<void>? _popoverRoute;
  DiscoverSection? _popoverSection;
  final GlobalKey _addButtonKey = GlobalKey();

  // ---- 拖动边缘自动滚动 ----
  Ticker? _autoScrollTicker;
  Duration _lastTickElapsed = Duration.zero;

  /// 模块内容身份：拖动 / 调尺寸期间，槽位与浮起预览之间靠同一个 GlobalKey
  /// 搬运这一份内容 —— State 不丢、不重复挂载（不重复请求、轮播不归零），
  /// 拾起瞬间外观也不变。
  final Map<DiscoverSection, GlobalKey> _contentKeys = {};

  GlobalKey _keyFor(DiscoverSection section) =>
      _itemKeys.putIfAbsent(section, () => GlobalKey());

  GlobalKey _contentKeyFor(DiscoverSection section) =>
      _contentKeys.putIfAbsent(section, () => GlobalKey());

  final Map<DiscoverSection, GlobalKey> _resizeHandleKeys = {};

  GlobalKey _resizeHandleKeyFor(DiscoverSection section) =>
      _resizeHandleKeys.putIfAbsent(section, () => GlobalKey());

  GlobalKey _moreKeyFor(DiscoverSection section) =>
      _moreKeys.putIfAbsent(section, () => GlobalKey());

  /// 此刻内容被搬到浮起预览里的模块（槽位内只放占位）。拖动落位、调尺寸
  /// 收敛两段动画期间都必须保持非空：槽位一旦重建这份内容，就会把 GlobalKey
  /// 从浮起预览那里抢回去。
  DiscoverSection? get _floatingSection =>
      _dragSection ?? _resizeSection ?? _resizeSettleSection;

  bool _isOn(GlobalKey? key, Offset globalPosition) {
    final rect = _rectOfKey(key);
    return rect != null && rect.contains(globalPosition);
  }

  /// 某个 GlobalKey 挂载点的全局矩形；未挂载 / 还没布局时为 null。
  Rect? _rectOfKey(GlobalKey? key) {
    final box = key?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  @override
  void dispose() {
    _pickupTimer?.cancel();
    _endSecondaryScroll(cancel: true);
    _detachScrollListener();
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
    // 档位或外形变化（悬浮窗选择 / TalkBack 步进）→ 给该模块播一次回弹。
    // **右下把手的尺寸提交不播回弹**：收敛动画落位后再 0.9→1 缩放一下会读成
    // 「松手又放大了一次」（2026-12 用户反馈）。把手提交时 `_resizeSettleSection`
    // 非空，用它把这条路径排除。
    if (widget.editing &&
        _dragSection == null &&
        _resizeSection == null &&
        _resizeSettleSection == null &&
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
    if (!locked) {
      _endSecondaryScroll(cancel: true);
      _detachScrollListener();
    }
    _dragLocked = locked;
    if (locked) _attachScrollListener();
    widget.onDragActiveChanged?.call(locked);
  }

  void _attachScrollListener() {
    final controller = widget.scrollController;
    if (controller == null) return;
    controller.removeListener(_onScrollChanged);
    controller.addListener(_onScrollChanged);
  }

  void _detachScrollListener() {
    widget.scrollController?.removeListener(_onScrollChanged);
  }

  void _onScrollChanged() {
    if (!_dragLocked) return;
    if (_dragSection != null && !_settling) {
      _updateDrag(_dragPointer);
    } else if (_resizeSection != null) {
      _updateResizeSession(_dragPointer);
    }
  }

  double _scrollDeltaSince(double start) {
    final controller = widget.scrollController;
    if (controller == null || !controller.hasClients) return 0;
    return controller.offset - start;
  }

  void _startSecondaryScroll(PointerDownEvent event) {
    final controller = widget.scrollController;
    if (controller == null ||
        !controller.hasClients ||
        _scrollPointer != null ||
        _scrollDrag != null) {
      return;
    }
    final position = controller.position;
    // 先 hold 掉可能还在收尾的旧滚动活动，再交给同一个 ScrollPosition
    // 的拖拽控制器；后续落点仍按拖动回调刷新。
    position.hold(() {});
    final drag = position.drag(
      DragStartDetails(
        globalPosition: event.position,
        localPosition: event.localPosition,
        sourceTimeStamp: event.timeStamp,
        kind: event.kind,
      ),
      () {
        if (_scrollPointer == event.pointer) {
          _scrollDrag = null;
        }
      },
    );
    _scrollPointer = event.pointer;
    _scrollDrag = drag;
    _scrollVelocity = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _updateSecondaryScroll(PointerMoveEvent event) {
    final drag = _scrollDrag;
    if (drag == null) return;
    _scrollVelocity?.addPosition(event.timeStamp, event.position);
    final dy = event.delta.dy;
    // DragUpdateDetails 要求 primaryDelta 与 delta 的纵轴一致且横轴为 0。
    drag.update(DragUpdateDetails(
      globalPosition: event.position,
      localPosition: event.localPosition,
      delta: Offset(0, dy),
      primaryDelta: dy,
      sourceTimeStamp: event.timeStamp,
      kind: event.kind,
    ));
  }

  void _endSecondaryScroll({required bool cancel}) {
    final pointer = _scrollPointer;
    if (pointer == null) return;
    final drag = _scrollDrag;
    final tracker = _scrollVelocity;
    _scrollPointer = null;
    _scrollDrag = null;
    _scrollVelocity = null;
    if (drag == null) return;
    if (cancel) {
      drag.cancel();
      return;
    }
    final velocity = tracker?.getVelocity().pixelsPerSecond.dy ?? 0;
    drag.end(DragEndDetails(primaryVelocity: velocity));
  }

  /// 指针按下：在编辑态内按住模块即起长按计时（超时拾起排序）；按在模块
  /// 右下角圆角把手上则直接进入「调整大小」会话。
  void handlePointerDown(PointerDownEvent event) {
    if (!_canDrag) return;
    // 主指针拖动/调尺寸（含收敛）期间，其余触点作为独立滚动手势，
    // 不能因为“已有主指针”被丢弃，也不能反过来打断主会话。
    if (_dragLocked &&
        event.pointer != _activePointer &&
        event.kind != PointerDeviceKind.mouse) {
      _startSecondaryScroll(event);
      return;
    }
    if (_dragSection != null || _settling || _resizeSection != null) {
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
    // 1) 右下角圆角把手（调大小）：优先于整卡长按。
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

  /// 指针移动：拖动中更新浮起卡片与候选顺序；未拾起则做滑动容差判定；
  /// 调整尺寸会话中更新跟手宽高与最近的档位候选。
  void handlePointerMove(PointerMoveEvent event) {
    if (event.pointer == _scrollPointer) {
      _updateSecondaryScroll(event);
      return;
    }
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
    if (event.pointer == _scrollPointer) {
      _endSecondaryScroll(cancel: false);
      return;
    }
    if (event.pointer != _activePointer) return;
    _dragPointer = event.position;
    _finishActivePointerSession();
  }

  void handlePointerCancel(PointerCancelEvent event) {
    if (event.pointer == _scrollPointer) {
      _endSecondaryScroll(cancel: true);
      return;
    }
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
    _endSecondaryScroll(cancel: true);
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
      final rect = _rectOfKey(_itemKeys[section]);
      if (rect != null && rect.contains(globalPosition)) return section;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 调整大小会话（按住右下角圆角把手，宽高跟手变化，松手按档位吸附）
  // ---------------------------------------------------------------------------

  /// 某档位的目标尺寸。整行档高度由内容决定：起手时就是整行的话以起手矩形
  /// 代表它（不拖时吸附回整行）；否则永远选不到。
  Size _targetSizeOf(DiscoverSectionSize size, double cell) {
    const gap = DiscoverGridMetrics.gap;
    final big = cell * 2 + gap;
    return switch (size) {
      DiscoverSectionSize.compact => Size(cell, cell),
      DiscoverSectionSize.wide => Size(big, cell),
      DiscoverSectionSize.tall => Size(cell, big),
      DiscoverSectionSize.large => Size(big, big),
      DiscoverSectionSize.full => _resizeStartSize == DiscoverSectionSize.full
          ? _resizeStartRect.size
          : const Size(double.infinity, double.infinity),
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
    final rect = _globalRectOf(section);
    if (rect == null || _layoutCell <= 0) return;
    _pickupTimer?.cancel();
    _pickupTimer = null;
    _resizeSection = section;
    _resizeStartPointer = pointerGlobal;
    _resizeStartRect = rect;
    _resizeStartScroll = _scrollDeltaSinceBase();
    _resizeStartSize = widget.config.sizeOf(section);
    _resizeCandidateSize = _resizeStartSize;
    _resizeCell = _layoutCell;
    // 浮起预览：Overlay 里跟手改宽高（槽位处显示占位）。
    _floatingKey = const ValueKey('discover-resize-preview');
    _floatingBaseSize = rect.size;
    _floatingRect.value = _toOverlayLocal(rect);
    _insertFloatingOverlay();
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
    // 上限不小于起手矩形：整行档起手时宽高都超过 2×2 边长，不能一上来就被夹短。
    final maxSide = math.max(
      cell * 2 + gap,
      math.max(_resizeStartRect.width, _resizeStartRect.height),
    );
    final live = Size(
      (_resizeStartRect.width + dx).clamp(minSide, maxSide),
      (_resizeStartRect.height + dy).clamp(minSide, maxSide),
    );
    // 预览左上角固定（右下角跟手）；Overlay 坐标与全局坐标只差 Overlay 原点。
    // 另一根手指滚动页面时，起手矩形同步平移，尺寸仍只由主指针位移决定。
    _floatingRect.value =
        _toOverlayLocalOffset(_resizeStartRectNow().topLeft) & live;
    // 最近的可吸附目标（按「目标槽位与当前指针位置下矩形」的宽高距离）。
    DiscoverSectionSize best = _resizeCandidateSize ?? _resizeStartSize;
    var bestDistance = double.infinity;
    for (final candidate in section.allowedSizes) {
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

  double _scrollDeltaSinceBase() {
    final controller = widget.scrollController;
    if (controller == null || !controller.hasClients) return 0;
    return controller.offset;
  }

  Rect _resizeStartRectNow() {
    final delta = _scrollDeltaSince(_resizeStartScroll);
    return _resizeStartRect.translate(0, -delta);
  }

  void _endResizeSession() {
    final section = _resizeSection;
    if (section == null) return;
    final start = _resizeStartSize;
    final next = _resizeCandidateSize ?? start;
    final live = _floatingRect.value ?? _toOverlayLocal(_resizeStartRectNow());
    // 轻点（几乎没动）不改变大小。
    final tapped = (_dragPointer - _resizeStartPointer).distance <= _kSlop;
    _resizeSection = null;
    _resizeCandidateSize = null;
    _candidate = null;
    _setDragLock(false);
    if (tapped) {
      _removeOverlay();
      _floatingRect.value = null;
      if (mounted) setState(() {});
      return;
    }
    final bool changed = next != start;
    if (changed) {
      widget.onConfigChanged?.call(widget.config.withSize(section, next));
      _announce('${section.label}已调整为${next.label}');
    }
    // 提交/取消后先让槽位按真实布局出现（帧后测量），再让浮起预览收敛过去；
    // 收敛结束前内容一直留在预览里（否则槽位会把它抢回去）。落位后不再播
    // 缩放回弹（见 didUpdateWidget 的说明）。
    _resizeSettleSection = section;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final targetGlobal = _globalRectOf(section);
      final target =
          targetGlobal == null ? live : _toOverlayLocal(targetGlobal);
      _animateResizeSettle(live, target, section);
    });
    if (mounted) setState(() {});
  }

  /// 松手/取消后的收敛：浮起预览从当前尺寸过渡到目标槽位矩形，结束后把内容
  /// 放回槽位、移除预览。
  void _animateResizeSettle(
    Rect from,
    Rect to,
    DiscoverSection section,
  ) {
    _resizeSettleController ??= AnimationController(
      vsync: this,
      duration: _kSpringDuration,
    )
      ..addListener(() {
        final v = _resizeSettleAnimation?.value;
        if (v != null) _floatingRect.value = v;
      })
      ..addStatusListener(_onResizeSettleStatus);
    final controller = _resizeSettleController!;
    _resizeSettleAnimation = RectTween(begin: from, end: to).animate(
      CurvedAnimation(parent: controller, curve: _kSnappyCurve),
    );
    _resizeSettleSection = section;
    controller
      ..reset()
      ..forward();
    if (mounted) setState(() {});
  }

  DiscoverSection? _resizeSettleSection;

  void _onResizeSettleStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    // 先解除「内容在预览里」的标记：下面这一帧槽位把内容接回去。
    _resizeSettleSection = null;
    _removeOverlay();
    _floatingRect.value = null;
    _resizeSettleAnimation = null;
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
      _animateResizeSettle(
        live,
        _toOverlayLocal(_resizeStartRectNow()),
        section,
      );
    } else {
      _removeOverlay();
      _floatingRect.value = null;
    }
    if (mounted) setState(() {});
  }

  /// TalkBack 步进动作：增大（+1）或缩小（-1）一档，在该模块允许的档位里走。
  void _nudgeSize(DiscoverSection section, int delta) {
    if (!_canDrag || _dragSection != null || _settling || _resizeSection != null) {
      return;
    }
    final targets = DiscoverSectionSize.values
        .where(section.allowedSizes.contains)
        .toList();
    if (targets.length < 2) return;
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
  /// 只缩放槽位内容，不影响布局矩形与命中；动画结束即停，无常驻 ticker。
  void _bounceResize(DiscoverSection section) {
    if (!mounted) return;
    final controller = _resizeBounceController ??= AnimationController(
      vsync: this,
      duration: _kSpringDuration,
    );
    if (!controller.isAnimating) controller.addStatusListener(_onResizeBounceStatus);
    controller.stop();
    // 把 0→1 的弹簧行程映射成 0.9→1.0 的回弹（snappy 过冲约 0.6%）。
    _resizeBounceAnimation = _resizeBounceTween.animate(
      CurvedAnimation(parent: controller, curve: _kSnappyCurve),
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

  Rect? _globalRectOf(DiscoverSection section) => _rectOfKey(_itemKeys[section]);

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

  /// 浮起预览的 key：排序拖动与调尺寸各用一个（测试与语义都靠它区分）。
  Key _floatingKey = const ValueKey('discover-floating-card');

  /// 把浮起预览挂进 Overlay。预览里放的是 [_floatingSection] 的那份真实内容
  /// （同一个 GlobalKey），矩形取 [_floatingRect]。
  void _insertFloatingOverlay() {
    _overlay = Overlay.of(context, rootOverlay: false);
    final entry = OverlayEntry(builder: (context) {
      return ValueListenableBuilder<Rect?>(
        valueListenable: _floatingRect,
        builder: (context, r, _) {
          final section = _floatingSection;
          if (r == null || section == null) return const SizedBox.shrink();
          return Positioned(
            left: r.left,
            top: r.top,
            width: r.width,
            height: r.height,
            child: _buildFloatingCard(section, r.size),
          );
        },
      );
    });
    _overlayEntry = entry;
    _overlay!.insert(entry);
  }

  /// 浮起预览里整行内容的布局下限（= 起手时的槽位尺寸）。
  Size _floatingBaseSize = Size.zero;

  /// 浮起预览：与编辑态槽位同一层壳 + 同一层蒙灰，只多一圈阴影，
  /// 拾起瞬间视觉上不跳变。
  ///
  /// **小卡片（非整行）按跟手的活尺寸实时布局**（2026-12 用户反馈）：这样拖动
  /// 改尺寸时内容里的文字与按钮随尺寸连续变化（无极），大→小不再被硬裁、小→大
  /// 也不再按内部阈值一档一档跳。整行内容（整行档 / 私人 FM）按整宽设计，只能
  /// 按起手尺寸 [_floatingBaseSize] 布局、超出预览矩形的部分由壳裁掉（缩小到几十
  /// 像素布局会溢出）。
  Widget _buildFloatingCard(DiscoverSection section, Size live) {
    final config = widget.config;
    final size = config.sizeOf(section);
    final radius = discoverTileRadius(size);
    final shape = config.displayShapeFor(section);
    final rotation = config.displayRotationFor(section);
    final Widget content = _buildSectionFor(section);
    // 要不要给内容保底布局，看**预览里搬的那份内容**是几档（见 _dragWidgetTiers），
    // 不看当前配置：整行→小档提交后的收敛期里配置已是小档，内容还是整行那份。
    final DiscoverSectionSize contentTier = _dragWidgetTiers[section] ?? size;
    final Widget stack = Stack(
      fit: StackFit.expand,
      children: [
        KeyedSubtree(key: _contentKeyFor(section), child: content),
        Positioned.fill(
          child: DiscoverEditVeil(key: ValueKey('discover-veil-${section.name}')),
        ),
      ],
    );
    final bool clampToBase = contentTier == DiscoverSectionSize.full;
    final Widget body;
    if (clampToBase) {
      final base = _floatingBaseSize;
      body = OverflowBox(
        alignment: Alignment.topLeft,
        minWidth: math.max(live.width, base.width),
        maxWidth: math.max(live.width, base.width),
        minHeight: math.max(live.height, base.height),
        maxHeight: math.max(live.height, base.height),
        child: stack,
      );
    } else {
      body = stack;
    }
    return DiscoverFloatingSurface(
      key: _floatingKey,
      radius: radius,
      shape: shape,
      rotation: rotation,
      child: size == DiscoverSectionSize.full
          ? body
          : DiscoverCardShell(
              shape: shape,
              radius: radius,
              rotation: rotation,
              tone: discoverCardToneFor(section),
              child: body,
            ),
    );
  }

  void _startDrag(DiscoverSection section, Offset pointerGlobal) {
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
    final visible = widget.config.visible;
    _reorderTracker = DiscoverReorderTracker(
      items: visible.where((s) => s != section).toList(),
      rects: rects,
      initialGap: visible.indexOf(section),
    );
    _dragStartScroll = _scrollDeltaSinceBase();
    _dragSection = section;
    _candidate = widget.config;
    _dragPointer = pointerGlobal;
    _grabOffset = pointerGlobal - rect.topLeft;
    _dragSize = rect.size;
    _lastSlotKey = '';
    _dragWidgetCache.clear();

    _floatingKey = const ValueKey('discover-floating-card');
    _floatingBaseSize = rect.size;
    _floatingRect.value = _toOverlayLocal(rect);
    _insertFloatingOverlay();

    _setDragLock(true);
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

    // 落点以稳定基准 + 浮起卡片中心求插入位；候选避让重排不参与命中坐标，
    // 否则目标槽位会被自己的让位动画带跑。
    final tracker = _reorderTracker;
    if (tracker == null) return;
    final scrollDelta = _scrollDeltaSince(_dragStartScroll);
    // 起手时未挂载、拖动中才滚入视口的模块，用当前实测矩形补登记到基准坐标系。
    for (final s in widget.config.visible) {
      if (s == section) continue;
      final r = _globalRectOf(s);
      if (r != null) {
        tracker.registerRect(s, r.translate(0, scrollDelta));
      }
    }
    tracker.update(
      cardCenter: topLeftGlobal + _dragSize.center(Offset.zero),
      scrollDelta: scrollDelta,
    );
    final gap = tracker.insertionIndex;
    final next =
        insertSectionAtVisibleGap(widget.config, section, gap);
    final changed =
        !_sameConfig(next, widget.config) &&
            (_candidate == null || !_sameConfig(_candidate!, next));
    if (changed) {
      _candidate = next;
      setState(() {});
    } else if (gap == widget.config.visible.indexOf(section) &&
        _candidate != null &&
        !_sameConfig(_candidate!, widget.config)) {
      _candidate = widget.config;
      setState(() {});
    }
    final key = '$gap:${widget.config.visible.length}';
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
    _reorderTracker = null;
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
      duration: _kSpringDuration,
    )..addListener(() {
        final v = _settleAnimation?.value;
        if (v != null) _floatingRect.value = v;
      });
    final controller = _settleController!;
    _settleAnimation = RectTween(begin: from, end: to).animate(
      CurvedAnimation(parent: controller, curve: _kSnappyCurve),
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
    _reorderTracker = null;
    _dragSection = null;
    _setDragLock(false);
    if (mounted) setState(() {});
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
    // 用户第二指正在主动滚页时，让边缘自动滚动退让，避免两股滚动叠加。
    if (_scrollPointer != null) return;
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

  bool get _glassOn => kLiquidGlassSupported && kLiquidGlassEnabled.value;

  /// 界面质感 = 模糊档（非玻璃但开了毛玻璃）：悬浮窗面板走与顶栏同款的毛玻璃。
  bool get _frostOn => !_glassOn && kBottomChromeBlurEnabled.value;

  /// 打开模块悬浮窗：整页模糊、只留该模块清晰，窗口从右上 ⋯ 处弹出。
  /// 经典档不做整页模糊（见 [DiscoverPopoverFrame]）。
  void _showSectionMenu(DiscoverSection section) {
    if (_popoverRoute != null || _dragSection != null || _resizeSection != null || _settling) {
      return;
    }
    _cancelPendingPointer();
    _popoverSection = section;
    final glass = _glassOn;
    final route = DiscoverPopoverRoute<void>(
      builder: (_) => DiscoverSectionPopoverBody(
        section: section,
        config: widget.config,
        onChanged: _commit,
        onHide: () => _hide(section),
      ),
      glass: glass,
      frost: _frostOn,
      prismTheme: glass ? prismThemeDataFrom(context) : null,
    );
    _popoverRoute = route;
    _refreshPopoverAnchor();
    Navigator.of(context, rootNavigator: true).push(route).whenComplete(() {
      _popoverRoute = null;
      _popoverSection = null;
    });
  }

  /// 编辑态页尾「添加」：同款悬浮窗列出被隐藏的模块，点按恢复显示。
  void _showAddModulePopover() {
    if (_popoverRoute != null) return;
    _cancelPendingPointer();
    final glass = _glassOn;
    final route = DiscoverPopoverRoute<void>(
      builder: (_) => DiscoverAddModulePopoverBody(
        config: widget.config,
        onChanged: _commit,
      ),
      glass: glass,
      frost: _frostOn,
      prismTheme: glass ? prismThemeDataFrom(context) : null,
    );
    _popoverRoute = route;
    _refreshPopoverAnchor();
    Navigator.of(context, rootNavigator: true).push(route).whenComplete(() {
      _popoverRoute = null;
    });
  }

  /// 回填悬浮窗锚点：模块改档位后布局重排，挖孔与窗口位置要跟着走
  /// （网格每次重建后在帧末调用，见 [build]）。
  /// 发现页滚动视口的真实底边（全局 Y）：已在迷你播放条 / 底栏上方。
  /// 悬浮窗挂在 rootNavigator，自带 `MediaQuery.padding.bottom` 不含底部播放条。
  double? _visibleContentBottom() {
    final controller = widget.scrollController;
    ScrollPosition? position;
    if (controller != null && controller.hasClients) {
      position = controller.position;
    } else {
      position = Scrollable.maybeOf(context)?.position;
    }
    final render = position?.context.notificationContext?.findRenderObject();
    if (render is RenderBox && render.attached && render.hasSize) {
      return render.localToGlobal(Offset.zero).dy + render.size.height;
    }
    return null;
  }

  void _refreshPopoverAnchor() {
    final route = _popoverRoute;
    if (route == null || !mounted) return;
    final section = _popoverSection;
    final visibleBottom = _visibleContentBottom();
    if (section != null) {
      final target = _globalRectOf(section);
      final button = _rectOfKey(_moreKeys[section]);
      if (target != null && button != null) {
        final next = DiscoverPopoverAnchor(
          target: target,
          button: button,
          visibleBottom: visibleBottom,
        );
        if (route.anchor.value != next) route.anchor.value = next;
      }
      return;
    }
    final add = _rectOfKey(widget.addButtonKey ?? _addButtonKey);
    if (add != null) {
      final next = DiscoverPopoverAnchor(
        target: add.inflate(8),
        button: add,
        above: true,
        visibleBottom: visibleBottom,
      );
      if (route.anchor.value != next) route.anchor.value = next;
    }
  }

  /// 编辑态页尾「恢复默认」：按平台默认布局重置并落盘。
  void _resetToDefaults() {
    _commit(DiscoverSectionConfig.platformDefaults());
  }

  /// 编辑态「添加」入口（页面底部 Vibrant 悬浮工具栏调用）：打开被隐藏模块的
  /// 锚点悬浮窗（锚点取 [DiscoverSectionsSliver.addButtonKey]）。
  void showAddModulePopover() => _showAddModulePopover();

  /// 编辑态「恢复默认」入口（页面底部 Vibrant 悬浮工具栏调用）。
  void resetToDefaults() => _resetToDefaults();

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
    if (_floatingSection != null) {
      return _dragWidgetCache.putIfAbsent(section, () {
        _dragWidgetTiers[section] = widget.config.sizeOf(section);
        return widget.sectionBuilder(section);
      });
    }
    return widget.sectionBuilder(section);
  }

  /// 槽位里的真实内容：带身份 key（见 [_contentKeyFor]）。
  ///
  /// 包裹层**恒在树里、只翻开关**：进出编辑态若在它上方增删祖先，GlobalKey
  /// 子树会在同一帧被重挂载，语义树那一刻的父子关系与渲染树对不上（框架断言）。
  /// 编辑态下屏蔽交互与语义 —— 能点、能被读屏的只剩覆盖层之上的 ⋯ 与圆角把手。
  Widget _contentHost(DiscoverSection section) {
    final bool editing = widget.editing;
    return IgnorePointer(
      ignoring: editing,
      child: ExcludeSemantics(
        excluding: editing,
        child: KeyedSubtree(
          key: _contentKeyFor(section),
          child: _buildSectionFor(section),
        ),
      ),
    );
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

  /// 编辑态叠在真实内容之上的角落控件：右上 ⋯（打开悬浮窗）、右下圆角把手
  /// （有多个档位可切时才有）。槽位太小（< 72dp）时放不下，直接不显示。
  Widget _editChrome(DiscoverSection section, DiscoverSectionSize size) {
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 72 || constraints.maxHeight < 72) {
        return const SizedBox.shrink();
      }
      final bool resizable = section.allowedSizes.length > 1;
      return Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          Positioned(
            top: 0,
            right: 0,
            child: _SectionMoreButton(
              key: _moreKeyFor(section),
              section: section,
              onTap: () => _showSectionMenu(section),
            ),
          ),
          if (resizable)
            Positioned(
              bottom: 0,
              right: 0,
              child: KeyedSubtree(
                key: ValueKey('discover-resize-handle-${section.name}'),
                child: DiscoverResizeCornerHandle(
                  key: _resizeHandleKeyFor(section),
                  section: section,
                  size: size,
                  onNext: () => _nudgeSize(section, 1),
                  onPrevious: () => _nudgeSize(section, -1),
                ),
              ),
            ),
        ],
      );
    });
  }

  /// 格子分带里的模块单元：真实内容卡片 + 编辑态覆盖层与角落控件。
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
    final GlobalKey slotKey = _keyFor(section);
    if (hidden) {
      // 拖动/调整大小中：槽位里是占位（内容在浮起预览里）。
      return KeyedSubtree(
        key: slotKey,
        child: DiscoverPlaceholder(radius: radius, shape: shape, rotation: rotation),
      );
    }
    // 卡片壳：底色 + 外形裁剪。覆盖层放在壳内，与内容共用同一副裁剪 ——
    // 异形的缺口处不会被蒙出一圈方角。长按识别器恒在树里（编辑态置空回调）：
    // 增删祖先会让带身份 key 的内容同帧重挂载。
    Widget buildTile(double opacity) => GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: editing ? null : _onEditLongPress,
          child: DiscoverCardShell(
            shape: shape,
            radius: radius,
            rotation: rotation,
            tone: discoverCardToneFor(section),
            child: Stack(
              fit: StackFit.expand,
              children: [
                _contentHost(section),
                if (opacity > 0)
                  Positioned.fill(
                    child: DiscoverEditVeil(
                      key: ValueKey('discover-veil-${section.name}'),
                      opacity: opacity,
                    ),
                  ),
              ],
            ),
          ),
        );
    return KeyedSubtree(
      key: slotKey,
      child: _EditFade(
        editing: editing,
        builder: (opacity) {
          final bool bouncing = editing &&
              _resizeBounceSection == section &&
              _resizeBounceAnimation != null;
          return Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              // 调整大小后的回弹：恒在树里的缩放层（不播时为 1），同理不增删祖先。
              ScaleTransition(
                key: ValueKey('discover-resize-pop-${section.name}'),
                scale: bouncing
                    ? _resizeBounceAnimation!
                    : const AlwaysStoppedAnimation<double>(1.0),
                child: buildTile(opacity),
              ),
              // 角落控件叠在覆盖层之上、裁剪之外（异形缺口处也不会被切掉）。
              if (opacity > 0)
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !editing,
                    child: Opacity(opacity: opacity, child: _editChrome(section, size)),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 整行模块单元。[hidden] 时内容在浮起预览里，槽位保持占位与原高度
  /// （[placeholderHeight]）。
  Widget _buildFullSlot({
    required DiscoverSection section,
    required DiscoverSectionSize size,
    required bool hidden,
    double? placeholderHeight,
  }) {
    final editing = widget.editing;
    final radius = discoverTileRadius(size);
    if (hidden) {
      return KeyedSubtree(
        key: _keyFor(section),
        child: SizedBox(
          width: double.infinity,
          height: placeholderHeight,
          child: DiscoverPlaceholder(radius: radius),
        ),
      );
    }
    final content = _contentHost(section);
    return KeyedSubtree(
      key: _keyFor(section),
      child: _EditFade(
        editing: editing,
        builder: (opacity) => Stack(
          children: [
            // 长按识别器恒在树里（编辑态置空回调），理由同格子槽位。
            SizedBox(
              width: double.infinity,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onLongPress: editing ? null : _onEditLongPress,
                child: content,
              ),
            ),
            if (opacity > 0)
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius),
                    child: DiscoverEditVeil(
                      key: ValueKey('discover-veil-${section.name}'),
                      opacity: opacity,
                    ),
                  ),
                ),
              ),
            if (opacity > 0)
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: !editing,
                  child: Opacity(opacity: opacity, child: _editChrome(section, size)),
                ),
              ),
          ],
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
      // 低内存设备（RAM < 2GB 档位）正常浏览态也走懒加载 SliverList，只挂载视口内模块；
      // 编辑态保留原 eager 结构，避免影响拖拽换位/调尺寸。TV 始终懒加载。
      final useLazySliver = kTvBuild || (isLowMemoryDevice && !editing);
      final candidate = _candidate;
      final dragSection = _dragSection;
      final resizeSection = _resizeSection;
      final bounceSection = _resizeBounceSection;
      final cached = _cachedResult;
      if (cached != null &&
          _cachedWidth == width &&
          _cachedEditing == editing &&
          _cachedLazy == useLazySliver &&
          _cachedSectionBuilder == widget.sectionBuilder &&
          _cachedOnEdit == widget.onEdit &&
          _cachedOnEditingDone == widget.onEditingDone &&
          _cachedOnManage == widget.onManage &&
          _cachedOnConfigChanged == widget.onConfigChanged &&
          _cachedStatus == widget.status &&
          _cachedDrag == dragSection &&
          _cachedFloating == _floatingSection &&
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
      // TV 下每个可见模块独占整行，避免每日推荐 / 新歌速递被 4 列带并排。
      final layout = kTvBuild
          ? computeTvDiscoverGridLayout(
              visible: activeConfig.visible,
              width: width,
            )
          : computeDiscoverGridLayout(
              visible: activeConfig.visible,
              sizeOf: activeConfig.sizeOf,
              width: width,
            );
      _layoutCell = layout.cell;
      final floating = _floatingSection;

      final rows = <Widget>[];
      // 懒加载列表项：TV 单列模式原本就靠 SliverList 避免一次性挂载全部货架
      // （SliverMainAxisGroup 会把视口外货架与页尾「编辑」都挂上，dpad 几何搜索会
      // 看到离屏焦点，按下键时直接从当前货架跳到页尾并滚到页面底部）；低内存设备
      // 非 TV 正常浏览态复用同一路径，启动首屏只挂载视口内模块，其余滚到再挂载。
      final lazyItems = <Widget>[];
      if (widget.status != null && activeConfig.visible.isNotEmpty) {
        if (useLazySliver) {
          lazyItems.add(KeyedSubtree(
            key: const ValueKey('discover-status'),
            child: widget.status!,
          ));
        } else {
          rows.add(SliverToBoxAdapter(child: widget.status));
        }
      }
      const pad = DiscoverGridMetrics.horizontalPadding;
      var bandIndex = 0;
      for (final band in layout.bands) {
        // 编辑态的覆盖层会连成一片，分带之间若直接相接会读作「贴在一起」。
        // 运行态保持原样（分带间 0 间距，由整行模块自身的高度/留白承担节奏）；
        // 只在编辑态相邻分带之间插入一段留白，间距与带内 cell 间距同源常量。
        if (editing && bandIndex > 0) {
          if (useLazySliver) {
            lazyItems.add(const KeyedSubtree(
              key: ValueKey('discover-band-gap'),
              child: SizedBox(height: DiscoverGridMetrics.bandSpacing),
            ));
          } else {
            rows.add(const SliverToBoxAdapter(
              child: SizedBox(height: DiscoverGridMetrics.bandSpacing),
            ));
          }
        }
        bandIndex++;
        if (band.isFull) {
          final section = band.fullSection!;
          final hidden = section == floating;
          final bandChild = Padding(
            padding: const EdgeInsets.symmetric(horizontal: pad),
            child: KeyedSubtree(
              key: ValueKey('discover-slot-${section.name}'),
              child: _buildFullSlot(
                section: section,
                size: kTvBuild
                    ? DiscoverSectionSize.full
                    : activeConfig.sizeOf(section),
                hidden: hidden,
                placeholderHeight: section == _dragSection
                    ? _dragSize.height
                    : _resizeStartRect.height,
              ),
            ),
          );
          if (useLazySliver) {
            lazyItems.add(KeyedSubtree(
              key: ValueKey('discover-band-full-${section.name}'),
              child: bandChild,
            ));
          } else {
            rows.add(SliverToBoxAdapter(
              key: ValueKey('discover-band-full-${section.name}'),
              child: bandChild,
            ));
          }
        } else {
          final bandChild = Padding(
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
                      // 邻居让位带手势动量收尾，用 iOS smooth；无过冲、可被下一次换位打断。
                      duration: dragSection != null || _settling
                          ? _kSpringDuration
                          : Duration.zero,
                      curve: _kSmoothCurve,
                      left: item.rect.left,
                      top: item.rect.top,
                      width: item.rect.width,
                      height: item.rect.height,
                      child: _buildGridSlot(
                        section: item.section,
                        size: item.size,
                        hidden: item.section == floating,
                        config: activeConfig,
                      ),
                    ),
                ],
              ),
            ),
          );
          final bandKey =
              ValueKey('discover-band-${band.items.first.section.name}');
          if (useLazySliver) {
            lazyItems.add(KeyedSubtree(key: bandKey, child: bandChild));
          } else {
            rows.add(SliverToBoxAdapter(key: bandKey, child: bandChild));
          }
        }
      }

      final footer = Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 80),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (editing)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '长按模块拖动换位；按住右下角圆角拖动调整大小；点右上角 ⋯ 改档位、外形或隐藏',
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
                  // 编辑态的「完成 / 添加 / 恢复默认」已迁到页面底部 Vibrant
                  // 悬浮工具栏（非 TV，见 discover_page 的 M3EFloatingToolbar）；
                  // 页尾只保留常驻的「编辑」入口。
                  // TV 专用管理弹层的入口（遥控器不适合页面拖拽）。
                  if (editing && kTvBuild && widget.onManage != null)
                    TvCardFocus(
                      onSelect: widget.onManage!,
                      debugLabel: 'discover-manage',
                      child: M3ETextButton(
                        key: const ValueKey('discover-manage'),
                        onPressed: widget.onManage,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.tune),
                          const Gap(AppSpacing.sm),
                          const Text('模块设置'),
                        ]),
                      ),
                    ),
                  if (!editing)
                    TvCardFocus(
                      onSelect: widget.onEdit,
                      debugLabel: 'discover-edit',
                      child: M3ETextButton(
                        key: const ValueKey('discover-edit'),
                        onPressed: widget.onEdit,
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.edit_outlined),
                          const Gap(AppSpacing.sm),
                          const Text('编辑'),
                        ]),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      if (useLazySliver) {
        lazyItems.add(KeyedSubtree(
          key: const ValueKey('discover-footer'),
          child: footer,
        ));
      } else {
        rows.add(SliverToBoxAdapter(
          key: const ValueKey('discover-footer'),
          child: footer,
        ));
      }

      final result = useLazySliver
          ? SliverList(
              delegate: SliverChildListDelegate(
                lazyItems,
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: false,
                addSemanticIndexes: false,
              ),
            )
          : SliverMainAxisGroup(slivers: rows);
      _cachedConfig = config;
      _cachedCandidate = candidate ?? config;
      _cachedWidth = width;
      _cachedEditing = editing;
      _cachedLazy = useLazySliver;
      _cachedDrag = dragSection;
      _cachedFloating = floating;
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
      if (_popoverRoute != null) {
        // 悬浮窗开着时模块改档位会让布局重排：等这一帧布局完再回填挖孔与窗口位置。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _refreshPopoverAnchor();
        });
      }
      return result;
    });
  }
}

/// iOS 弹簧行程（见 [IosMotion]）：落位 / 吸附 / 让位都用同一段时长。
const Duration _kSpringDuration = Duration(milliseconds: 500);

/// 拖拽落位与把手吸附：带一点回弹（snappy）。
final Curve _kSnappyCurve = IosMotion.curve(IosMotion.snappy);

/// 邻居让位：无过冲（smooth）。
final Curve _kSmoothCurve = IosMotion.curve(IosMotion.smooth);

/// 进出编辑态时覆盖层与角落控件的淡入淡出时长。
const Duration _kVeilDuration = Duration(milliseconds: 300);
final Curve _kVeilCurve = IosMotion.curve(IosMotion.smooth, seconds: 0.3);

/// 进出编辑态的淡入淡出（iOS smooth，300ms）。[editing] 翻转后本组件仍留在
/// 树里，直到 [builder] 收到的 opacity 走到 0；减弱动态效果时直接落终态。
class _EditFade extends StatelessWidget {
  const _EditFade({required this.editing, required this.builder});

  final bool editing;
  final Widget Function(double opacity) builder;

  @override
  Widget build(BuildContext context) {
    final bool reduce = MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: editing ? 1 : 0),
      duration: reduce ? Duration.zero : _kVeilDuration,
      curve: _kVeilCurve,
      builder: (context, opacity, _) => builder(opacity.clamp(0.0, 1.0)),
    );
  }
}

/// 编辑态右上角的管理 ⋯：打开该模块的悬浮窗（尺寸、外形、卡片 UI、隐藏）。
class _SectionMoreButton extends StatelessWidget {
  const _SectionMoreButton({super.key, required this.section, required this.onTap});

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
        message: '$label：尺寸、外形、隐藏',
        child: GestureDetector(
          key: ValueKey('discover-more-${section.name}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLowest,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: cs.shadow.withValues(alpha: 0.18),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Icon(Icons.more_horiz, size: 20, color: cs.onSurface),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
