import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import 'pear_mesh_presets.dart';

/// 位移场查找纹理边长（RGBA8，64×64 = 16KB）。
///
/// 位移场是平滑的低频场，双线性采样下 64² 足够；shader 侧每像素只采样它两次。
const int kPearFieldSize = 64;

/// 位移场通道布局：R=from.dx、G=from.dy、B=to.dx、A=to.dy（各自 0..1 编码）。
///
/// 编码：`byte = round((delta / scale * 0.5 + 0.5) * 255)`；
/// 解码：`delta = (byte / 255 * 2 - 1) * scale`。`scale = [pearFieldDeltaMax]`。
int pearEncodeFieldComponent(double delta, double scale) {
  final normalized = (delta / scale * 0.5 + 0.5).clamp(0.0, 1.0);
  return (normalized * 255.0).round();
}

/// 位移场通道解码（与 [pearEncodeFieldComponent] 互逆，单测用）。
double pearDecodeFieldComponent(int byte, double scale) =>
    (byte / 255.0 * 2.0 - 1.0) * scale;

/// 上游 `PearMeshMesh.subdivide` 的逐值移植：对控制网格做一次 Catmull-Clark 细分。
///
/// 边界规则与上游一致：角点不动；边界点 `(左 + 6·点 + 右) / 8`；
/// 内部点 `(面心均值 + 2·边中点均值 + 点) / 4`；边点/面点同上。
List<List<ui.Offset>> pearSubdivideGrid(List<List<ui.Offset>> source) {
  final rows = source.length;
  final columns = source[0].length;
  final facePoints = List<List<ui.Offset>>.generate(
    rows - 1,
    (row) => List<ui.Offset>.generate(columns - 1, (column) {
      return (source[row][column] +
              source[row][column + 1] +
              source[row + 1][column] +
              source[row + 1][column + 1]) /
          4.0;
    }),
  );
  final result = List<List<ui.Offset>>.generate(
    rows * 2 - 1,
    (_) => List<ui.Offset>.filled(columns * 2 - 1, ui.Offset.zero),
  );

  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns; column++) {
      final boundaryRow = row == 0 || row == rows - 1;
      final boundaryColumn = column == 0 || column == columns - 1;
      final point = source[row][column];
      result[row * 2][column * 2] = boundaryRow && boundaryColumn
          ? point
          : boundaryRow
              ? (source[row][column - 1] +
                      point * 6.0 +
                      source[row][column + 1]) /
                  8.0
              : boundaryColumn
                  ? (source[row - 1][column] +
                          point * 6.0 +
                          source[row + 1][column]) /
                      8.0
                  : () {
                      final faceAverage = (facePoints[row - 1][column - 1] +
                              facePoints[row - 1][column] +
                              facePoints[row][column - 1] +
                              facePoints[row][column]) /
                          4.0;
                      final edgeAverage = ((point + source[row - 1][column]) /
                                  2.0 +
                              (point + source[row + 1][column]) / 2.0 +
                              (point + source[row][column - 1]) / 2.0 +
                              (point + source[row][column + 1]) / 2.0) /
                          4.0;
                      return (faceAverage + edgeAverage * 2.0 + point) / 4.0;
                    }();
    }
  }

  for (var row = 0; row < rows; row++) {
    for (var column = 0; column < columns - 1; column++) {
      final first = source[row][column];
      final second = source[row][column + 1];
      result[row * 2][column * 2 + 1] = row == 0 || row == rows - 1
          ? (first + second) / 2.0
          : (first +
                  second +
                  facePoints[row - 1][column] +
                  facePoints[row][column]) /
              4.0;
    }
  }

  for (var row = 0; row < rows - 1; row++) {
    for (var column = 0; column < columns; column++) {
      final first = source[row][column];
      final second = source[row + 1][column];
      result[row * 2 + 1][column * 2] = column == 0 || column == columns - 1
          ? (first + second) / 2.0
          : (first +
                  second +
                  facePoints[row][column - 1] +
                  facePoints[row][column]) /
              4.0;
    }
  }

  for (var row = 0; row < rows - 1; row++) {
    for (var column = 0; column < columns - 1; column++) {
      result[row * 2 + 1][column * 2 + 1] = facePoints[row][column];
    }
  }
  return result;
}

/// 把 `size × size` 控制点数组（行优先）转成二维网格。
List<List<ui.Offset>> pearGridFromControlPoints(
  List<ui.Offset> points,
  int size,
) {
  assert(points.length == size * size, 'control points 数量应为 size²');
  return List<List<ui.Offset>>.generate(
    size,
    (row) => List<ui.Offset>.generate(
      size,
      (column) => points[row * size + column],
    ),
  );
}

/// 细分 3 次后的网格（竖屏 6→41×41、横屏 9→65×65，与上游一致）。
List<List<ui.Offset>> pearSubdividedGrid({required List<ui.Offset> controlPoints, required int gridSize}) {
  var grid = pearGridFromControlPoints(controlPoints, gridSize);
  for (var i = 0; i < 3; i++) {
    grid = pearSubdivideGrid(grid);
  }
  return grid;
}

/// 在细分网格上取 (u,v) 处的点（网格参数坐标，v=0 在网格第 0 行）。
///
/// 按上游三角剖分（每格对角线 bottomLeft→topRight）做重心插值，与 GL 光栅化一致。
ui.Offset pearSampleSubdividedGrid(
  List<List<ui.Offset>> grid,
  double u,
  double v,
) {
  final rows = grid.length;
  final columns = grid[0].length;
  final x = u.clamp(0.0, 1.0) * (columns - 1);
  final y = v.clamp(0.0, 1.0) * (rows - 1);
  var x0 = x.floor();
  var y0 = y.floor();
  if (x0 >= columns - 1) x0 = columns - 2;
  if (y0 >= rows - 1) y0 = rows - 2;
  final fx = x - x0;
  final fy = y - y0;
  final p00 = grid[y0][x0];
  final p10 = grid[y0][x0 + 1];
  final p01 = grid[y0 + 1][x0];
  final p11 = grid[y0 + 1][x0 + 1];
  if (fy >= fx) {
    // 三角 (0,0) (0,1) (1,1)
    return p00 * (1.0 - fy) + p01 * (fy - fx) + p11 * fx;
  }
  // 三角 (1,1) (1,0) (0,0)
  return p00 * (1.0 - fx) + p10 * (fx - fy) + p11 * fy;
}

/// 生成位移场 RGBA8 像素（[kPearFieldSize]²×4）。
///
/// 位移定义在**网格坐标 g**（即上游顶点属性 `aTexCoord`）上：
/// `deltaFrom(g) = subdivided(from)(g) - g`，`deltaTo(g) = subdivided(to)(g) - g`。
/// 着色器据此解 `g = p - mix(deltaFrom(g), deltaTo(g), m)`。
Uint8List buildPearFieldPixels(
  PearMeshPreset preset, {
  double scale = pearFieldDeltaMax,
  int size = kPearFieldSize,
}) {
  final fromGrid = pearSubdividedGrid(
    controlPoints: preset.from,
    gridSize: preset.gridSize,
  );
  final toGrid = pearSubdividedGrid(
    controlPoints: preset.to,
    gridSize: preset.gridSize,
  );
  final pixels = Uint8List(size * size * 4);
  var offset = 0;
  for (var j = 0; j < size; j++) {
    final v = (j + 0.5) / size;
    for (var i = 0; i < size; i++) {
      final u = (i + 0.5) / size;
      final identity = ui.Offset(u, v);
      final dFrom = pearSampleSubdividedGrid(fromGrid, u, v) - identity;
      final dTo = pearSampleSubdividedGrid(toGrid, u, v) - identity;
      pixels[offset++] = pearEncodeFieldComponent(dFrom.dx, scale);
      pixels[offset++] = pearEncodeFieldComponent(dFrom.dy, scale);
      pixels[offset++] = pearEncodeFieldComponent(dTo.dx, scale);
      pixels[offset++] = pearEncodeFieldComponent(dTo.dy, scale);
    }
  }
  return pixels;
}

/// 把 RGBA8 像素解码成 `ui.Image`（查找纹理，走 `decodeImageFromPixels`）。
Future<ui.Image> decodePearFieldImage(
  Uint8List pixels, {
  int size = kPearFieldSize,
}) {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    size,
    size,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

/// `(竖屏/横屏, 预设下标) → 位移场 ui.Image` 的进程级缓存（只缓存成功结果）。
///
/// 位移场只取决于静态预设，与歌曲/时间无关，生成一次长期复用。
class PearMeshFieldCache {
  PearMeshFieldCache._();

  static final PearMeshFieldCache instance = PearMeshFieldCache._();

  final Map<String, Future<ui.Image?>> _pending =
      <String, Future<ui.Image?>>{};
  final Map<String, ui.Image> _ready = <String, ui.Image>{};

  /// 测试注入点：替换真实解码（测试环境不依赖 GPU 解码）。
  @visibleForTesting
  Future<ui.Image> Function(PearMeshPreset preset)? debugDecoder;

  static String _key(bool landscape, int index) => '${landscape ? 'L' : 'P'}$index';

  /// 取（或生成）当前画幅/预设对应的位移场纹理；失败返回 null（不缓存失败）。
  Future<ui.Image?> fieldFor({required bool landscape, int? presetIndex}) async {
    final presets = landscape ? pearLandscapePresets : pearPortraitPresets;
    final index = (presetIndex ??
            (landscape ? pearLandscapeDefaultPreset : pearPortraitDefaultPreset))
        .clamp(0, presets.length - 1);
    final key = _key(landscape, index);
    final ready = _ready[key];
    if (ready != null) return ready;
    final pending = _pending[key];
    if (pending != null) return pending;
    final request = _createField(presets[index], key);
    _pending[key] = request;
    try {
      return await request;
    } finally {
      if (identical(_pending[key], request)) _pending.remove(key);
    }
  }

  /// 生成并缓存单张位移场纹理；任何失败都吞成 null（不缓存、不向调用方抛错）。
  Future<ui.Image?> _createField(PearMeshPreset preset, String key) async {
    try {
      final decoder = debugDecoder;
      final image = decoder != null
          ? await decoder(preset)
          : await decodePearFieldImage(buildPearFieldPixels(preset));
      _ready[key] = image;
      return image;
    } catch (_) {
      return null;
    }
  }

  /// 已就绪的同步查询（尚未就绪返回 null）。
  ui.Image? peek({required bool landscape, int? presetIndex}) {
    final presets = landscape ? pearLandscapePresets : pearPortraitPresets;
    final index = (presetIndex ??
            (landscape ? pearLandscapeDefaultPreset : pearPortraitDefaultPreset))
        .clamp(0, presets.length - 1);
    return _ready[_key(landscape, index)];
  }

  /// 测试用：释放全部缓存（dispose 图像）。清理由 [FlowingBackground.debugResetShaderState]
  /// 统一触发，故不加 `@visibleForTesting`。
  void debugReset() {
    for (final image in _ready.values) {
      image.dispose();
    }
    _ready.clear();
    _pending.clear();
    debugDecoder = null;
  }
}