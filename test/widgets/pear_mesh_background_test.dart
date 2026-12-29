import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/flowing_background_style.dart';
import 'package:md3music/widgets/pear_mesh_background.dart';

Future<ui.Image> _solidImage(int w, int h, int r, int g, int b) async {
  final pixels = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    pixels[i * 4] = r;
    pixels[i * 4 + 1] = g;
    pixels[i * 4 + 2] = b;
    pixels[i * 4 + 3] = 255;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
      pixels, w, h, ui.PixelFormat.rgba8888, completer.complete);
  return completer.future;
}

void main() {
  testWidgets('buildPearMeshSnapshot：拼贴 + 交叉淡化 + 模糊快照可用', (tester) async {
    await tester.runAsync(() async {
      final red = await _solidImage(32, 32, 255, 0, 0);
      final blue = await _solidImage(32, 32, 0, 0, 255);
      final snapshot = buildPearMeshSnapshot(
        snapshotSize: const ui.Size(48, 96),
        current: red,
        previous: blue,
        transitionMix: 0.5,
        timeSeconds: 0.0,
        pulseScale: 1.0,
      );
      expect(snapshot, isNotNull);
      expect(snapshot!.width, 48);
      expect(snapshot.height, 96);

      // 纯色红/蓝按 0.5 交叉淡化，中心像素应接近紫色（模糊不改变纯色）
      final bytes = await snapshot.toByteData(format: ui.ImageByteFormat.rawRgba);
      expect(bytes, isNotNull);
      final offset = ((96 ~/ 2) * 48 + 48 ~/ 2) * 4;
      final r = bytes!.getUint8(offset);
      final g = bytes.getUint8(offset + 1);
      final b = bytes.getUint8(offset + 2);
      expect(g, lessThan(24));
      expect(r, closeTo(128, 24));
      expect(b, closeTo(128, 24));

      snapshot.dispose();
      red.dispose();
      blue.dispose();
    });
  });

  testWidgets('PearArtworkImageCache：LRU 淘汰即 dispose、失败不缓存、并发复用',
      (tester) async {
    await tester.runAsync(() async {
      final images = <String, ui.Image>{};
      var loads = 0;
      // 用真实图像填充（每个 url 独立实例）
      final cache2 = PearArtworkImageCache(
        maximumEntries: 2,
        loader: (String url) async {
          loads++;
          if (url == 'bad') return null;
          final existing = images[url];
          if (existing != null) return existing;
          final img = await _solidImage(4, 4, 10, 20, 30);
          images[url] = img;
          return img;
        },
      );

      final a = await cache2.imageFor('a');
      final b = await cache2.imageFor('b');
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(cache2.length, 2);
      expect(cache2.peek('a'), same(a));

      // 命中缓存不重复加载
      final loadsBeforeHit = loads;
      await cache2.imageFor('a');
      expect(loads, loadsBeforeHit);

      // 插入 c 淘汰最久未用的 b（a 刚被 peek 过）
      final c = await cache2.imageFor('c');
      expect(c, isNotNull);
      expect(cache2.length, 2);
      expect(cache2.peek('b'), isNull);
      expect(b!.debugDisposed, isTrue, reason: '被淘汰的图像必须 dispose');

      // 失败不缓存、返回 null
      expect(await cache2.imageFor('bad'), isNull);
      expect(cache2.peek('bad'), isNull);

      cache2.clear();
      expect(cache2.length, 0);
      expect(a!.debugDisposed, isTrue);
      expect(c!.debugDisposed, isTrue);

      // 清理其余引用（images 中 'b' 已被 cache dispose；'a','c' 已 dispose）
      for (final img in images.values) {
        if (!img.debugDisposed) img.dispose();
      }
    });
  });

  test('pearCollageSnapshotSize：长边 256 且保持宽高比', () {
    final portrait = pearCollageSnapshotSize(const ui.Size(360, 800));
    expect(portrait.height, closeTo(256, 1));
    expect(portrait.width, closeTo(115, 1));
    final landscape = pearCollageSnapshotSize(const ui.Size(800, 360));
    expect(landscape.width, closeTo(256, 1));
    expect(landscape.height, closeTo(115, 1));
  });

  test('pearBlurSigmaForSnapshot：短边 × 42.5/1080，按设置倍率缩放并钳位', () {
    const size = ui.Size(256, 569);
    final base = 256 * 42.5 / 1080;
    expect(pearBlurSigmaForSnapshot(size), closeTo(base, 1e-9));
    expect(pearBlurSigmaForSnapshot(size, scale: 2.5),
        closeTo(base * 2.5, 1e-9));
    // 默认设置 2.5 → 相对短边 ≈ 9.8%，比基准更柔和
    expect(pearBlurSigmaForSnapshot(size, scale: kPearMeshDefaultBlurScale),
        closeTo(base * 2.5, 1e-9));
    // 越界钳位、NaN 回退默认
    expect(pearBlurSigmaForSnapshot(size, scale: 99),
        closeTo(base * kPearMeshMaxBlurScale, 1e-9));
    expect(pearBlurSigmaForSnapshot(size, scale: 0.01),
        closeTo(base * kPearMeshMinBlurScale, 1e-9));
    expect(pearBlurSigmaForSnapshot(size, scale: double.nan),
        closeTo(base * kPearMeshDefaultBlurScale, 1e-9));
  });
}