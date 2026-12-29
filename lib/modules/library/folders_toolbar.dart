import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/build_flags.dart';
import '../../widgets/glass/glass_controls.dart';

/// 本地音乐「文件夹」页的多选工具条状态：是否多选 / 选中集合 / 移除进行中。
///
/// 抽出来与 [SongsToolbarController] 同源：这些按钮原本住在文件夹列表上方的
/// 独立一行，玻璃态下那一行正好落在浮顶栏矩形内 —— 视觉被 `GlassTopMask` 的
/// 渐变盖住，点击被 `AppBar` 的 `Material` 吞掉（`extendBodyBehindAppBar` 让
/// body 顶到栏下，appBar 绘制在 body 之后且默认吸收命中）。故与「曲目」页签
/// 同口径把这些操作上提到页面顶栏 `actions`：状态上提到本 controller，顶栏与
/// 列表两边共享同一份真值。
class FoldersToolbarController extends ChangeNotifier {
  bool _selecting = false;
  final Set<String> _selected = <String>{};
  bool _removing = false;

  /// 当前可见文件夹路径；由 [FoldersPage] 每次 build 回填，用于剔除已消失的
  /// 选中项与判定「已全选」。
  Set<String> _visible = <String>{};

  /// 由 [FoldersPage] 注册：点「移除」时执行（要弹确认框 + 读 Provider，
  /// 需要页面 context，故留在页面侧）。
  VoidCallback? onRemoveSelected;

  bool _disposed = false;

  bool get selecting => _selecting;
  bool get removing => _removing;
  Set<String> get selected => _selected;
  int get selectedCount => _selected.length;

  /// 可见项是否已全部选中（空列表恒为 false）。
  bool get allSelected =>
      _visible.isNotEmpty && _selected.length == _visible.length;

  /// 移除按钮是否可用。
  bool get canRemove =>
      onRemoveSelected != null && _selected.isNotEmpty && !_removing;

  @override
  void dispose() {
    _disposed = true;
    onRemoveSelected = null;
    super.dispose();
  }

  /// 回填当前可见文件夹，并剔除已消失的选中项。
  ///
  /// 在 build 里调用：状态真要变化时（扫描 / 移除导致列表变化）只能延后一帧
  /// 通知，否则会触发「setState during build」。
  void syncFolders(Iterable<String> paths) {
    final Set<String> next = paths.toSet();
    if (setEquals(next, _visible)) return;
    _visible = next;
    final int before = _selected.length;
    final bool wasSelecting = _selecting;
    _selected.removeWhere((path) => !next.contains(path));
    // 列表被清空（移除索引 / 重新扫描）时自动退出多选，避免停在空的多选态。
    if (next.isEmpty) _selecting = false;
    // 构建期不能直接 notifyListeners（会「setState during build」），
    // 只在**状态真的变了**时延后一帧通知。
    if (_selected.length == before && _selecting == wasSelecting) return;
    _notifyDeferred();
  }

  /// 进入 / 退出多选态（进入时清空选择，与改造前一致）。
  void toggleSelecting() {
    _selecting = !_selecting;
    _selected.clear();
    notifyListeners();
  }

  /// 退出多选态并清空选择。
  void clearSelection() {
    _selecting = false;
    _selected.clear();
    notifyListeners();
  }

  void toggle(String path) {
    if (!_selected.add(path)) _selected.remove(path);
    notifyListeners();
  }

  /// 长按进入多选，且只选中 [path]（与改造前一致）。
  void selectOnly(String path) {
    _selecting = true;
    _selected
      ..clear()
      ..add(path);
    notifyListeners();
  }

  /// 全选 / 取消全选（作用于当前可见的文件夹）。
  void toggleSelectAll() {
    if (allSelected) {
      _selected.clear();
    } else {
      _selected
        ..clear()
        ..addAll(_visible);
    }
    notifyListeners();
  }

  void setRemoving(bool value) {
    if (_removing == value) return;
    _removing = value;
    notifyListeners();
  }

  /// 构建期回填引起的通知延后一帧（与 [SongsToolbarController.setCanLocate]
  /// 同款处理）。非构建期直接通知：裸 controller 的使用方（单测、其它宿主）
  /// 不必依赖「恰好有一帧」才能拿到更新。
  void _notifyDeferred() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      notifyListeners();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      notifyListeners();
    });
  }
}

/// 顶栏右侧的文件夹多选按钮（与「曲目」页签的 [SongsToolbarActions] 对等）。
///
/// - 常态：一枚「多选」；
/// - 多选态：全选 / 取消全选 · 移除索引 · 退出多选。
///
/// 玻璃开时 [AppIconButton] 是正圆玻璃，关闭时回落 Material `IconButton`；
/// 本行没有以玻璃开关为**构造参数**的子组件，故不需要额外的
/// `ListenableBuilder(kLiquidGlassEnabled)`（那个坑只在 `M3ESortButton.glass`
/// 这类传参型组件上存在）。
class FoldersToolbarActions extends StatelessWidget {
  const FoldersToolbarActions({super.key, required this.controller});

  final FoldersToolbarController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        if (!controller.selecting) {
          return AppIconButton(
            icon: const Icon(Icons.checklist),
            tooltip: '多选',
            onPressed: controller.removing ? null : controller.toggleSelecting,
          );
        }
        // 非 TV：多选态由页面底部 Vibrant 悬浮工具栏承载（已选 N 项 / 全选 /
        // 移除所选 / 退出），顶栏不再重复一排按钮；TV 遥控器不接浮栏，原样保留。
        if (!kTvBuild) return const SizedBox.shrink();
        final bool all = controller.allSelected;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIconButton(
              icon: Icon(all ? Icons.deselect : Icons.select_all),
              tooltip: all ? '取消全选' : '全选',
              onPressed: controller.removing ? null : controller.toggleSelectAll,
            ),
            AppIconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: '移除所选文件夹索引',
              onPressed:
                  controller.canRemove ? controller.onRemoveSelected : null,
            ),
            AppIconButton(
              icon: const Icon(Icons.close),
              tooltip: '退出多选',
              onPressed: controller.removing ? null : controller.clearSelection,
            ),
          ],
        );
      },
    );
  }
}
