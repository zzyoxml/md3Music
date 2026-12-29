import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'pear_mesh_presets.dart';

/// 梨形网格（Pear Wall 风格）几何与 uniform 打包。
///
/// 公式逐项对齐上游：
/// - `rotation.vert`：实例旋转周期 120/70/90s、缩放 1.4/0.7/0.7、
///   平移 (0,0)/(-0.25,0.15)/(0.7,0.7)，实例 2 额外叠父级旋转（周期 120s）；
/// - `pinch.vert`：`phase = acos(sin(t·π/5))/π`、`m = phase²(3-2·phase)`；
/// - `PearMeshGlRenderer.kt`：`pulse = 1 + 0.33·lanePower²`、换歌过渡 0.5s。

/// 3 个旋转实例周期（秒）。
const List<double> pearRotationPeriods = <double>[120, 70, 90];

/// 实例缩放（主图 1.4、两副图 0.7）。
const List<double> pearInstanceScales = <double>[1.4, 0.7, 0.7];

/// 实例平移（NDC）。
const List<ui.Offset> pearInstanceTranslations = <ui.Offset>[
  ui.Offset(0, 0),
  ui.Offset(-0.25, 0.15),
  ui.Offset(0.7, 0.7),
];

/// 换歌交叉淡化时长（秒，上游 `ARTWORK_TRANSITION_SECONDS`）。
const double pearArtworkTransitionSeconds = 0.5;

/// 音频脉冲强度（上游 `IMAGE_PULSE_INTENSITY`）：`pulseScale = 1 + 0.33·activity²`。
const double pearImagePulseIntensity = 0.33;

/// pinch 形变半周期（秒）：`phase = acos(sin(t·π/5))/π`（上游 `pinch.vert`）。
const double pearPinchHalfPeriodSeconds = 5.0;

/// 频谱包络基线（[RhythmMotionEnvelope.ambient] = 1.0）与上限差（maxMotion−ambient = 0.5）。
const double pearMotionAmbient = 1.0;
const double pearMotionHeadroom = 0.5;

/// 上游 material.frag 的黑色 scrim 默认 0.4；本仓播放页在此之上另有 0.35 黑蒙版，
/// 这里取较小值避免叠加过暗（真机可调常量）。
const double pearDefaultScrimAlpha = 0.15;

/// 上游横屏 pinch 纹理变换 `aTexCoord * (0.8, 0.8) + (0.1, 0.1)`。
const double pearLandscapeTexScale = 0.8;
const double pearLandscapeTexOffset = 0.1;

/// `uViewScale`：输出宽高比 aspect≥1 → (1, aspect)，否则 (1/aspect, 1)。
ui.Offset pearViewScale(ui.Size size) {
  final height = size.height <= 0 ? 1.0 : size.height;
  final width = size.width <= 0 ? 1.0 : size.width;
  final aspect = width / height;
  return aspect >= 1.0
      ? ui.Offset(1.0, aspect)
      : ui.Offset(1.0 / aspect, 1.0);
}

/// pinch 形变混合值 `m(t) ∈ [0,1]`：`phase = acos(sin(t·π/5))/π`，再 smoothstep。
double pearPinchMix(double timeSeconds) {
  final t = timeSeconds.isFinite ? timeSeconds : 0.0;
  final phase = math.acos(math.sin(t * math.pi / pearPinchHalfPeriodSeconds)) /
      math.pi;
  return phase * phase * (3.0 - 2.0 * phase);
}

/// 频谱包络标量 → 旋转实例缩放：无数据（motion=1.0）→ 1.0；满 1.5 → 1.33。
double pearPulseScale(double motion) {
  final raw = motion.isFinite ? motion : pearMotionAmbient;
  final activity =
      ((raw - pearMotionAmbient) / pearMotionHeadroom).clamp(0.0, 1.0);
  return 1.0 + pearImagePulseIntensity * activity * activity;
}

/// 单个旋转实例在 NDC（y 向上）里的仿射变换：`p' = L·p + t`。
///
/// [transformNdc] 按上游 `rotation.vert` 的完整顶点链计算
/// （旋转 → 缩放 → 平移 → viewScale → pulse → 实例 2 叠父旋转）。
class PearInstanceTransform {
  const PearInstanceTransform({
    required this.instance,
    required this.timeSeconds,
    required this.pulseScale,
    required this.l00,
    required this.l01,
    required this.l10,
    required this.l11,
    required this.tx,
    required this.ty,
  });

  final int instance;
  final double timeSeconds;
  final double pulseScale;
  final double l00, l01, l10, l11, tx, ty;

  ui.Offset transformNdc(ui.Offset p) => ui.Offset(
        l00 * p.dx + l01 * p.dy + tx,
        l10 * p.dx + l11 * p.dy + ty,
      );
}

/// 计算实例 [instance]（0/1/2）在 [size] 画幅下的 NDC 仿射变换。
PearInstanceTransform pearInstanceTransform({
  required int instance,
  required double timeSeconds,
  required ui.Size size,
  required double pulseScale,
}) {
  final t = timeSeconds.isFinite ? timeSeconds : 0.0;
  final angle = t * 2.0 * math.pi / pearRotationPeriods[instance];
  final c = math.cos(angle);
  final s = math.sin(angle);
  final m = pearInstanceScales[instance];
  // L1 = diag(viewScale) · (R(angle) · m)
  final view = pearViewScale(size);
  var l00 = c * m * view.dx;
  var l01 = -s * m * view.dx;
  var l10 = s * m * view.dy;
  var l11 = c * m * view.dy;
  // t1 = viewScale ⊙ translation
  final translation = pearInstanceTranslations[instance];
  var tx = translation.dx * view.dx;
  var ty = translation.dy * view.dy;
  // 再整体乘 pulseScale（上游 position *= uImageScales.x）
  l00 *= pulseScale;
  l01 *= pulseScale;
  l10 *= pulseScale;
  l11 *= pulseScale;
  tx *= pulseScale;
  ty *= pulseScale;
  if (instance == 2) {
    // 实例 2 额外绕父级角（周期 120s = 实例 0 的角）旋转一次
    final parent = t * 2.0 * math.pi / pearRotationPeriods[0];
    final pc = math.cos(parent);
    final ps = math.sin(parent);
    final nl00 = pc * l00 - ps * l10;
    final nl01 = pc * l01 - ps * l11;
    final nl10 = ps * l00 + pc * l10;
    final nl11 = ps * l01 + pc * l11;
    final ntx = pc * tx - ps * ty;
    final nty = ps * tx + pc * ty;
    l00 = nl00;
    l01 = nl01;
    l10 = nl10;
    l11 = nl11;
    tx = ntx;
    ty = nty;
  }
  return PearInstanceTransform(
    instance: instance,
    timeSeconds: t,
    pulseScale: pulseScale,
    l00: l00,
    l01: l01,
    l10: l10,
    l11: l11,
    tx: tx,
    ty: ty,
  );
}

/// 封面全屏铺满层的居中裁切源矩形（等效上游 fill 层
/// `vTexCoord = (aTexCoord−0.5)/uViewScale + 0.5` 的 cover 裁切）。
ui.Rect pearCoverSourceRect(ui.Size imageSize, ui.Size viewSize) {
  final iw = imageSize.width;
  final ih = imageSize.height;
  final vw = viewSize.width <= 0 ? 1.0 : viewSize.width;
  final vh = viewSize.height <= 0 ? 1.0 : viewSize.height;
  final imageAspect = iw / ih;
  final viewAspect = vw / vh;
  if (imageAspect > viewAspect) {
    final sw = ih * viewAspect;
    return ui.Rect.fromLTWH((iw - sw) / 2.0, 0, sw, ih);
  }
  final sh = iw / viewAspect;
  return ui.Rect.fromLTWH(0, (ih - sh) / 2.0, iw, sh);
}

/// 9 个 float 的 uniform 布局（与 `shaders/pear_mesh_background.frag` 声明顺序对齐）。
///
/// | 索引 | 内容 |
/// |---|---|
/// | 0-1 | size（画布逻辑尺寸） |
/// | 2 | time（真实秒：`_timeNotifier × 2.0`） |
/// | 3 | scrimAlpha（material treated 的黑色 scrim） |
/// | 4 | fieldScale（位移场编码范围，= [pearFieldDeltaMax]） |
/// | 5-6 | texScale（横屏 0.8 / 竖屏 1.0） |
/// | 7-8 | texOffset（横屏 0.1 / 竖屏 0.0） |
class PearMeshUniforms {
  PearMeshUniforms._();

  static const int uniformFloatCount = 9;
  static const int sizeX = 0;
  static const int sizeY = 1;
  static const int time = 2;
  static const int scrimAlpha = 3;
  static const int fieldScale = 4;
  static const int texScaleX = 5;
  static const int texScaleY = 6;
  static const int texOffsetX = 7;
  static const int texOffsetY = 8;
}

/// 把当前帧 9 个 uniform 写入 [out]（复用缓冲区，逐帧零分配）。
void writePearMeshUniforms(
  Float32List out, {
  required ui.Size size,
  required double timeSeconds,
  required bool landscape,
  required double scrimAlpha,
  required PearMeshUniformState state,
}) {
  assert(out.length >= PearMeshUniforms.uniformFloatCount);
  final w = size.width.isFinite && size.width > 0 ? size.width : 1.0;
  final h = size.height.isFinite && size.height > 0 ? size.height : 1.0;
  final t = timeSeconds.isFinite ? timeSeconds : 0.0;
  out[PearMeshUniforms.sizeX] = w;
  out[PearMeshUniforms.sizeY] = h;
  out[PearMeshUniforms.time] = t;
  out[PearMeshUniforms.scrimAlpha] =
      scrimAlpha.isFinite ? scrimAlpha.clamp(0.0, 1.0).toDouble() : 0.0;
  out[PearMeshUniforms.fieldScale] = pearFieldDeltaMax;
  out[PearMeshUniforms.texScaleX] =
      landscape ? pearLandscapeTexScale : 1.0;
  out[PearMeshUniforms.texScaleY] =
      landscape ? pearLandscapeTexScale : 1.0;
  out[PearMeshUniforms.texOffsetX] =
      landscape ? pearLandscapeTexOffset : 0.0;
  out[PearMeshUniforms.texOffsetY] =
      landscape ? pearLandscapeTexOffset : 0.0;
  state.record(out);
}

/// uniform 脏检查状态（每个 shader 实例一份，语义同 `FlowingUniformState`）。
class PearMeshUniformState {
  PearMeshUniformState();

  final Float64List _written = Float64List(PearMeshUniforms.uniformFloatCount)
    ..fillRange(0, PearMeshUniforms.uniformFloatCount, double.nan);
  final Int32List _dirty = Int32List(PearMeshUniforms.uniformFloatCount);
  int _dirtyCount = 0;
  Float32List? _values;
  ui.FragmentShader? _lastShader;

  /// 上次 [record] 相对"上次已提交值"变化的 uniform 个数（诊断/测试用）。
  int get dirtyCount => _dirtyCount;

  /// 记录本帧计算值，标记脏项（尚不写 shader）。
  void record(Float32List values) {
    _values = values;
    _dirtyCount = 0;
    for (var i = 0; i < PearMeshUniforms.uniformFloatCount; i++) {
      if (_written[i] == values[i]) continue;
      _dirty[_dirtyCount++] = i;
    }
  }

  /// 把脏项提交给 shader，返回本次 `setFloat` 次数（重复调用 0 次）。
  int flush(ui.FragmentShader? shader) {
    final values = _values;
    if (values == null) return 0;
    final changedShader = shader != null && !identical(shader, _lastShader);
    if (shader != null) _lastShader = shader;
    var writes = 0;
    if (changedShader) {
      for (var i = 0; i < PearMeshUniforms.uniformFloatCount; i++) {
        shader.setFloat(i, values[i]);
        _written[i] = values[i];
        writes++;
      }
    } else {
      for (var k = 0; k < _dirtyCount; k++) {
        final i = _dirty[k];
        shader?.setFloat(i, values[i]);
        _written[i] = values[i];
        writes++;
      }
    }
    _dirtyCount = 0;
    return writes;
  }
}