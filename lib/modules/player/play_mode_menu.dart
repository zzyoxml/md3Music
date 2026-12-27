import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:material_ui/material_ui.dart';

import '../../core/theme/app_dimens.dart';
import '../../core/utils/app_haptics.dart';
import '../../providers/player_provider.dart';

const List<(PlayerPlayMode, String, IconData)> _modes = [
  (PlayerPlayMode.off, '不循环', Icons.repeat_outlined),
  (PlayerPlayMode.all, '列表循环', Icons.repeat),
  (PlayerPlayMode.one, '单曲循环', Icons.repeat_one),
  (PlayerPlayMode.shuffle, '随机播放', Icons.shuffle),
  (PlayerPlayMode.heartbeat, '心动模式', Icons.favorite),
];

/// 為播放模式按鈕加上長按清單：長按彈出，手指不放開滑到目標，放開即選。
/// 電腦可用滑鼠做同樣操作，或按右鍵打開清單再點選。
///
/// 放開時不在任何一項上，清單會留著，改用點選；點清單外或返回鍵關閉。
class PlayModeMenu extends StatefulWidget {
  const PlayModeMenu({super.key, required this.player, required this.builder});

  final PlayerProvider player;

  /// 建構按鈕本身；[openMenu] 供收不到觸控長按的 TV 遙控使用。
  final Widget Function(BuildContext context, VoidCallback openMenu) builder;

  static _PlayModeMenuState? _opened;

  /// 關閉正開著的清單；沒有清單時回傳 false。
  ///
  /// 清單是浮層而非路由（推路由會取消進行中的手勢，手指就滑不下去了），
  /// 所以頁面收到返回時要先問這裡。
  static bool closeIfOpen() {
    final opened = _opened;
    if (opened == null) return false;
    opened._controller.close();
    return true;
  }

  @override
  State<PlayModeMenu> createState() => _PlayModeMenuState();
}

class _PlayModeMenuState extends State<PlayModeMenu> {
  static const double _itemHeight = 48;
  static const double _menuPadding = 8;

  final MenuController _controller = MenuController();
  final List<GlobalKey> _itemKeys = [for (final _ in _modes) GlobalKey()];
  int? _highlighted;

  /// 手指是否已離開長按的原位；螢幕太矮時清單會蓋住按鈕，原地放開不算選擇。
  bool _slid = false;

  @override
  void dispose() {
    if (PlayModeMenu._opened == this) PlayModeMenu._opened = null;
    super.dispose();
  }

  void _open() {
    AppHaptics.longPress(HapticCategory.transport);
    _slid = false;
    _controller.open();
  }

  void _select(PlayerPlayMode mode) {
    AppHaptics.click(HapticCategory.transport);
    widget.player.selectPlayMode(mode);
  }

  int? _itemAt(Offset globalPosition) {
    for (var i = 0; i < _itemKeys.length; i++) {
      final box = _itemKeys[i].currentContext?.findRenderObject();
      if (box is RenderBox &&
          box.hasSize &&
          (Offset.zero & box.size).contains(box.globalToLocal(globalPosition))) {
        return i;
      }
    }
    return null;
  }

  void _handleSlide(LongPressMoveUpdateDetails details) {
    if (!_controller.isOpen) return;
    _slid = _slid || details.offsetFromOrigin.distance > kTouchSlop;
    final index = _slid ? _itemAt(details.globalPosition) : null;
    if (index == _highlighted) return;
    if (index != null) AppHaptics.tick(HapticCategory.transport);
    setState(() => _highlighted = index);
  }

  void _handleRelease(LongPressEndDetails details) {
    final index = _highlighted;
    if (index == null || !_controller.isOpen) return;
    _controller.close();
    _select(_modes[index].$1);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final current = widget.player.currentPlayMode;
    return MenuAnchor(
      controller: _controller,
      useRootOverlay: true,
      consumeOutsideTap: true,
      // 優先往上展開，手指才不會擋住清單；上方放不下時元件會自動換邊。
      style: MenuStyle(
        alignment: AlignmentDirectional.topStart,
        padding: const WidgetStatePropertyAll(EdgeInsets.all(_menuPadding)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.dropdownPanel),
          ),
        ),
      ),
      alignmentOffset: Offset(
        0,
        -(_itemHeight * _modes.length + _menuPadding * 3),
      ),
      onOpen: () => PlayModeMenu._opened = this,
      onClose: () {
        if (PlayModeMenu._opened == this) PlayModeMenu._opened = null;
        if (mounted) setState(() => _highlighted = null);
      },
      menuChildren: [
        for (final (index, (mode, label, icon)) in _modes.indexed)
          MenuItemButton(
            key: _itemKeys[index],
            autofocus: mode == current,
            style: MenuItemButton.styleFrom(
              minimumSize: const Size(176, _itemHeight),
              foregroundColor: mode == current ? cs.primary : null,
              iconColor: mode == current ? cs.primary : null,
              // 與面板同心：外角 = 條目圓角 + 面板內距。
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  AppRadius.dropdownPanel - _menuPadding,
                ),
              ),
              backgroundColor:
                  index == _highlighted ? cs.secondaryContainer : null,
            ),
            leadingIcon: Icon(icon),
            trailingIcon: mode == current ? const Icon(Icons.check) : null,
            onPressed: () => _select(mode),
            child: Text(label),
          ),
      ],
      builder: (context, _, _) => GestureDetector(
        onLongPressStart: (_) => _open(),
        onLongPressMoveUpdate: _handleSlide,
        onLongPressEnd: _handleRelease,
        onSecondaryTap: _open,
        child: widget.builder(context, _open),
      ),
    );
  }
}
