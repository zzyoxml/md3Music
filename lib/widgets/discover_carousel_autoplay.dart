import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 发现页轮播自动切换的归属协调器。
///
/// 发现页的所有区块由 [SliverMainAxisGroup] 预先挂载，每个轮播组件都常驻
/// 在树里。若各自按固定周期计时，屏幕外的轮播也会到点翻页。本协调器在
/// 纵向滚动后（post-frame 合并测量）根据当前视口计算「第一个可见轮播」，
/// 同一时刻只允许它自动切换；它滚出可见范围后由新进入视口的第一个轮播接管。
class DiscoverCarouselAutoPlayCoordinator extends ChangeNotifier {
  /// 挂到发现页主纵向滚动视图上的 key，用于测量当前视口矩形。
  final GlobalKey viewportKey = GlobalKey();

  /// 轮播 token → 自身全局矩形测量函数（按 attach 顺序保存）。
  final Map<Object, Rect? Function()> _entries =
      <Object, Rect? Function()>{};

  Object? _active;
  bool _scheduled = false;
  bool _disposed = false;

  /// 编辑态暂停：发现页进入 Launcher 编辑态后暂停所有轮播自动切换，
  /// 退出后恢复；不销毁轮播子树，状态不丢。
  bool _paused = false;
  bool get paused => _paused;

  void setPaused(bool value) {
    if (_disposed || _paused == value) return;
    _paused = value;
    notifyListeners();
  }

  /// 当前唯一允许自动切换的轮播 token；没有可见轮播时为 null。
  Object? get active => _active;

  /// 判断指定轮播是否为当前自动切换归属。
  bool isActive(Object token) => identical(_active, token);

  /// 登记一个轮播，并安排一次帧后重算。
  void attach(Object token, Rect? Function() rectOf) {
    if (_disposed) return;
    _entries[token] = rectOf;
    scheduleUpdate();
  }

  /// 注销一个轮播；若它是当前归属则立即让出。
  void detach(Object token) {
    if (_disposed) return;
    if (!_entries.containsKey(token)) return;
    _entries.remove(token);
    if (identical(_active, token)) {
      _active = null;
      notifyListeners();
    }
    scheduleUpdate();
  }

  /// 接收纵向滚动通知：不直接测量，合并到帧后统一重算，避免布局阶段读几何。
  void handleScroll(ScrollNotification notification) {
    if (_disposed) return;
    if (notification.metrics.axis != Axis.vertical) return;
    scheduleUpdate();
  }

  /// 合并到帧后重算一次可见归属；同一帧内多次调用只测量一次。
  void scheduleUpdate() {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed) return;
      _update();
    });
  }

  void _update() {
    final viewportBox = viewportKey.currentContext?.findRenderObject();
    if (viewportBox is! RenderBox || !viewportBox.attached || !viewportBox.hasSize) {
      _setActive(null);
      return;
    }
    final viewportRect =
        viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    if (viewportRect.isEmpty) {
      _setActive(null);
      return;
    }

    Object? bestToken;
    Rect? bestRect;
    for (final entry in _entries.entries) {
      final rect = entry.value();
      if (rect == null || rect.isEmpty) continue;
      final overlap = viewportRect.intersect(rect);
      if (overlap.isEmpty) continue;
      final double span =
          math.min(rect.height, viewportRect.height);
      if (span <= 0) continue;
      // 可见高度不足一半视为不可见（半遮挡的上下轮播不抢自动切换）。
      if (overlap.height / span < 0.5) continue;
      if (bestToken == null || _isBefore(rect, bestRect!)) {
        bestToken = entry.key;
        bestRect = rect;
      }
    }
    _setActive(bestToken);
  }

  /// 视口内更靠上者优先；宽屏并排同高时取更靠左者。
  bool _isBefore(Rect candidate, Rect current) {
    const double eps = 0.5;
    if (candidate.top < current.top - eps) return true;
    if ((candidate.top - current.top).abs() <= eps &&
        candidate.left < current.left - eps) {
      return true;
    }
    return false;
  }

  void _setActive(Object? next) {
    if (identical(_active, next)) return;
    _active = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _entries.clear();
    _active = null;
    super.dispose();
  }
}
