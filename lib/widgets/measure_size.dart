import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 量出子树的实际尺寸并回调（无第三方依赖的极简实现）。
///
/// 用途：**浮层头部**的方案里，列表要让出头部真实高度，而头部高度往往不是常量
/// （横幅按状态出现/隐藏、搜索框按文案换行）。写死估算值会在某一状态下差出
/// 一整条内容的高度，首行被浮层压住。
///
/// 回调在**布局阶段结束后**统一到帧末触发：`performLayout` 里直接改状态会触发
/// 「setState during build」。
///
/// 用法：
/// ```dart
/// final ValueNotifier<double> height = ValueNotifier<double>(0);
/// // ...
/// MeasureSize(
///   onChanged: (size) => height.value = size.height,
///   child: header,
/// )
/// // 列表：padding: EdgeInsets.only(top: height.value)
/// ```
///
/// 见 `docs/agents/glass-pages.md` §5.1（浮层头部）与
/// `lib/modules/user/cloud_music_page.dart`、`lib/modules/settings/settings_page.dart`。
class MeasureSize extends SingleChildRenderObjectWidget {
  const MeasureSize({super.key, required this.onChanged, required super.child});

  final ValueChanged<Size> onChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      MeasureSizeRenderObject(onChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    MeasureSizeRenderObject renderObject,
  ) {
    renderObject.onChanged = onChanged;
  }
}

/// [MeasureSize] 的 render object（公开仅为满足 override 签名）。
class MeasureSizeRenderObject extends RenderProxyBox {
  MeasureSizeRenderObject(this.onChanged);

  ValueChanged<Size> onChanged;
  Size? _oldSize;

  @override
  void performLayout() {
    super.performLayout();
    final Size newSize = size;
    if (_oldSize == newSize) return;
    _oldSize = newSize;
    // 布局阶段直接回调会触发「setState during build」：延到帧末。
    WidgetsBinding.instance.addPostFrameCallback((_) => onChanged(newSize));
  }
}
