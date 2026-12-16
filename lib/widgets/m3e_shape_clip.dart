// lib/widgets/m3e_shape_clip.dart
import 'package:flutter/widgets.dart';
import 'package:m3e_core/m3e_core.dart';

/// 把 [child] 裁成 m3e_core 原生 shapes 轮廓（与 M3E 加载指示器、下拉刷新
/// 用的是同一套形状引擎 `Shapes` + `M3EClipper`）。
///
/// 为什么不用 `M3EShape` / `M3EContainer`：那两个是「形状当底板、内容居中塞
/// 进去」的容器；按钮需要保留 [M3EFilledButton] 自身的按压形变、涟漪、禁用
/// 取色与 tooltip，只额外裁出外形，所以只在外面包一层 [ClipPath]。
///
/// 命中测试随轮廓走（`RenderClipPath.hitTest` 先判 clip），形状外的空白区域
/// 点不到按钮 —— 这与「按钮看着多大就能点多大」的直觉一致。
Widget m3eShapeClip(Shapes shape, {required Widget child}) {
  return ClipPath(clipper: M3EClipper(shape), child: child);
}
