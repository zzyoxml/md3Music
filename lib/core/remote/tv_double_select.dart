import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/widgets.dart';

/// tv: 遥控「连按两次 OK」/ 指针「双击」触发二级动作的判定窗口。
const Duration kTvDoubleSelectWindow = Duration(milliseconds: 400);

typedef TvDoubleSelectBuilder = Widget Function(
  BuildContext context,
  VoidCallback? onSelect,
);

/// tv: 给单个可聚焦控件补「双击直接进播放器」语义。
///
/// - 遥控：把 [builder] 里的 `onSelect` 包成连按检测（首按走 [onSingle]，
///   400ms 内第二次按走 [onDouble]）；
/// - 指针（触屏/鼠标）：通过 [Listener] 记录原始抬起，双击同一位置走
///   [onDouble]；单击仍由内层 InkWell / 原控件处理，不改变既有单击行为；
/// - 仅 TV 构建应实例化本组件（调用方自行以 kTvBuild 门控），非 TV 原样
///   走旧逻辑。
class TvDoubleSelectDetector extends StatefulWidget {
  const TvDoubleSelectDetector({
    super.key,
    required this.onSingle,
    required this.onDouble,
    required this.builder,
  });

  final VoidCallback? onSingle;
  final VoidCallback? onDouble;
  final TvDoubleSelectBuilder builder;

  @override
  State<TvDoubleSelectDetector> createState() => _TvDoubleSelectDetectorState();
}

class _TvDoubleSelectDetectorState extends State<TvDoubleSelectDetector> {
  DateTime? _lastSelectAt;
  DateTime? _lastPointerTapAt;
  Offset? _lastPointerTapPos;
  DateTime? _pendingPointerDownAt;
  Offset? _pendingPointerDownPos;
  DateTime? _lastDoubleAt;

  void _fireDouble() {
    final onDouble = widget.onDouble;
    if (onDouble == null) return;
    final now = DateTime.now();
    final lastDouble = _lastDoubleAt;
    if (lastDouble != null &&
        now.difference(lastDouble) < const Duration(milliseconds: 150)) {
      return;
    }
    _lastDoubleAt = now;
    _lastSelectAt = null;
    _lastPointerTapAt = null;
    _lastPointerTapPos = null;
    onDouble();
  }

  void _handleSelect() {
    final onSingle = widget.onSingle;
    final onDouble = widget.onDouble;
    if (onDouble == null) {
      onSingle?.call();
      return;
    }
    if (onSingle == null) return;
    final now = DateTime.now();
    final last = _lastSelectAt;
    if (last != null && now.difference(last) <= kTvDoubleSelectWindow) {
      _fireDouble();
      return;
    }
    _lastSelectAt = now;
    onSingle();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) {
      _pendingPointerDownAt = null;
      _pendingPointerDownPos = null;
      return;
    }
    _pendingPointerDownAt = DateTime.now();
    _pendingPointerDownPos = event.position;
  }

  void _onPointerUp(PointerUpEvent event) {
    final downAt = _pendingPointerDownAt;
    final downPos = _pendingPointerDownPos;
    _pendingPointerDownAt = null;
    _pendingPointerDownPos = null;
    if (widget.onDouble == null || downAt == null || downPos == null) return;
    final now = DateTime.now();
    // 拖动列表、长按等不算一次点击。
    if (now.difference(downAt) > const Duration(milliseconds: 600)) return;
    if ((event.position - downPos).distance > 24) return;

    final lastAt = _lastPointerTapAt;
    final lastPos = _lastPointerTapPos;
    if (lastAt != null &&
        lastPos != null &&
        now.difference(lastAt) <= kTvDoubleSelectWindow &&
        (event.position - lastPos).distance <= 32) {
      _fireDouble();
      return;
    }
    _lastPointerTapAt = now;
    _lastPointerTapPos = event.position;
  }

  @override
  Widget build(BuildContext context) {
    final content = widget.builder(
      context,
      widget.onSingle == null ? null : _handleSelect,
    );
    // 结构始终保持 Listener 包裹，避免数据刷新导致子树重建丢焦点。
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerUp: _onPointerUp,
      child: content,
    );
  }
}
