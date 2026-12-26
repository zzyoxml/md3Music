import 'package:flutter/widgets.dart';

/// 根頁面的返回攔截：App 內還有東西可退時自己處理，否則完全交給系統。
///
/// 交給系統（[PopScope.canPop] 為 true）時，Flutter 會註銷 Android 的
/// `OnBackInvokedCallback`，「返回桌面」的預測動畫便由系統（One UI 等）繪製。
///
/// 為什麼要攔下子樹的 [NavigationNotification]：各 tab 的 Navigator 由
/// `IndexedStack` 保活，框架只看「最後一則通知」。隱藏 tab 的通知，或切回仍停在
/// 二級頁的 tab，都會讓框架得到錯誤結論。這裡一律以 [canSystemHandleBack]
/// 重新判定，再往上回報唯一的結果。
class SystemBackScope extends StatefulWidget {
  const SystemBackScope({
    super.key,
    required this.canSystemHandleBack,
    required this.onBack,
    required this.child,
    this.refreshListenable,
  });

  /// App 內已沒有可退的內容時回傳 true。只讀狀態，不可有副作用。
  final bool Function() canSystemHandleBack;

  /// App 自己消費這次返回。
  final VoidCallback onBack;

  /// 不經重建、也不發導航通知的狀態來源（例如播放器拖曳層）。
  final Listenable? refreshListenable;

  final Widget child;

  @override
  State<SystemBackScope> createState() => _SystemBackScopeState();
}

class _SystemBackScopeState extends State<SystemBackScope> {
  bool _systemHandles = false;
  bool _refreshScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.refreshListenable?.addListener(_scheduleRefresh);
  }

  @override
  void didUpdateWidget(SystemBackScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.refreshListenable, widget.refreshListenable)) {
      oldWidget.refreshListenable?.removeListener(_scheduleRefresh);
      widget.refreshListenable?.addListener(_scheduleRefresh);
    }
  }

  @override
  void dispose() {
    widget.refreshListenable?.removeListener(_scheduleRefresh);
    super.dispose();
  }

  /// 內層 Navigator 要到本幀建完才反映新狀態，因此統一在幀末判定。
  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      _refresh();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 回傳判定是否改變；改變時由 [PopScope] 自己發出新通知。
  bool _refresh() {
    if (!mounted) return false;
    final next = widget.canSystemHandleBack();
    if (next == _systemHandles) return false;
    setState(() => _systemHandles = next);
    return true;
  }

  bool _onNavigationNotification(NavigationNotification notification) {
    if (!_refresh()) {
      NavigationNotification(canHandlePop: !_systemHandles).dispatch(context);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    _scheduleRefresh();
    return PopScope(
      // 「交給系統」只在幀末確認後生效；「收回」則當幀生效，寧可多攔一次，
      // 也不能在還有頁面可退時退出 App。
      canPop: _systemHandles && widget.canSystemHandleBack(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onBack();
      },
      child: NotificationListener<NavigationNotification>(
        onNotification: _onNavigationNotification,
        child: widget.child,
      ),
    );
  }
}
