import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:m3e_core/m3e_core.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../../../core/glass/glass_mode.dart';
import '../../../core/glass/glass_style.dart';
import '../../../core/utils/app_haptics.dart';
import '../../../core/utils/app_text_context_menu.dart';
import '../../../widgets/glass/glass_controls.dart';

/// 液态玻璃判定（每次构建重算；页面顶层订阅总开关后此处跟随重建）。
bool _glassOn() => kLiquidGlassSupported && kLiquidGlassEnabled.value;

/// MV 弹幕发送输入条。
///
/// 提交后由调用方负责清空输入并收起键盘；本 widget 不持有业务状态。
/// 玻璃态：输入框外套液态玻璃胶囊（输入、中文菜单、提交逻辑全部沿用原
/// TextField），开启入口与发送按钮换玻璃控件；非玻璃态逐像素沿用原实现。
class MvDanmakuInputBar extends StatefulWidget {
  final ValueChanged<String> onSubmit;

  /// 弹幕关闭时禁用输入并给出提示。
  final bool enabled;

  /// 远端发送在途中：置 true 时禁用输入框与发送按钮，**用于防连点**。
  /// 仅反映发送状态，不影响已上屏的本地弹幕。
  final bool sending;

  /// 弹幕关闭时点击「开启弹幕」的回调。
  ///
  /// 官方 App 的 MV 弹幕**默认关闭**，因此关闭态必须给出可点击的开启入口；
  /// 只把输入框置灰会让用户找不到开启方式。
  final VoidCallback? onEnable;

  const MvDanmakuInputBar({
    super.key,
    required this.onSubmit,
    this.enabled = true,
    this.sending = false,
    this.onEnable,
  });

  @override
  State<MvDanmakuInputBar> createState() => _MvDanmakuInputBarState();
}

class _MvDanmakuInputBarState extends State<MvDanmakuInputBar> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (widget.sending) return;
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    widget.onSubmit(text);
    _controller.clear();
    FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) {
    // 关闭态：给出可点击的开启入口，而不是只把输入框置灰。
    if (!widget.enabled && !widget.sending) {
      if (_glassOn()) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: SizedBox(
            width: double.infinity,
            child: GlassPillButton(
              height: 40,
              onPressed: widget.onEnable,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.subtitles_off_outlined, size: 18),
                  SizedBox(width: 8),
                  Text('弹幕已关闭，点击开启'),
                ],
              ),
            ),
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: widget.onEnable,
            icon: const Icon(Icons.subtitles_off_outlined, size: 18),
            label: const Text('弹幕已关闭，点击开启'),
          ),
        ),
      );
    }

    if (_glassOn()) {
      // 玻璃态：文字竖向居中（textAlignVertical + 对称 contentPadding），去掉
      // 描边框让外层 LiquidGlass 成为唯一可见面（同一起听广场页搜索框）。
      final field = TextField(
        controller: _controller,
        contextMenuBuilder: buildAppTextContextMenu,
        enabled: !widget.sending,
        maxLength: 50,
        textInputAction: TextInputAction.send,
        onSubmitted: (_) => _submit(),
        textAlignVertical: TextAlignVertical.center,
        decoration: InputDecoration(
          counterText: '',
          hintText: widget.sending ? '发送中…' : '发条弹幕…',
          filled: true,
          fillColor: Colors.transparent,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
        ),
      );
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: prismThemed(
                context,
                prism.LiquidGlass(
                  style: glassPillStyleOf(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                    child: SizedBox(height: 44, child: field),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            GlassCircleButton(
              side: 44,
              // 发送是主动作，前景用主题主色区分（压在视频/列表上靠色强调）。
              iconColor: Theme.of(context).colorScheme.primary,
              iconSize: 20,
              tooltip: '发送弹幕',
              // 按钮触觉由 Dart 侧按「开关与按钮」类别发出：m3e 的 haptic 只经
              // m3e_haptics 原生通道，会被「滑块调节」闸门整体拦下。
              onPressed: widget.sending
                  ? null
                  : () {
                      AppHaptics.tick(HapticCategory.control);
                      _submit();
                    },
              icon: const Icon(Icons.send),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _controller,
              contextMenuBuilder: buildAppTextContextMenu,
              enabled: !widget.sending,
              maxLength: 50,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                hintText: widget.sending ? '发送中…' : '发条弹幕…',
                border: const OutlineInputBorder(),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
          ),
          const SizedBox(width: 8),
          M3EFilledButton(
            // 按钮触觉由 Dart 侧按「开关与按钮」类别发出：m3e 的 haptic 只经
            // m3e_haptics 原生通道，会被「滑块调节」闸门整体拦下。
            onPressed: widget.sending
                ? null
                : () {
                    AppHaptics.tick(HapticCategory.control);
                    _submit();
                  },
            tooltip: '发送弹幕',
            // 纯图标按钮：去掉内部水平内边距 + 固定正方形尺寸，
            // 配合 M3EButtonShape.round（默认，圆角 = 高度/2）得到正圆。
            decoration: const M3EButtonDecoration(
              padding: EdgeInsets.zero,
              fixedSize: Size.square(40),
              haptic: M3EHapticFeedback.none,
            ),
            child: const Icon(Icons.send, size: 20),
          ),
        ],
      ),
    );
  }
}
