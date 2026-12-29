import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/modules/discover/discover_card_shape.dart';
import 'package:md3music/modules/discover/discover_sections.dart';
import 'package:md3music/modules/discover/discover_tile.dart';

void main() {
  test('每个非 rounded 形状都映射到 m3e_core Shapes 并生成非空 Path', () {
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) {
        expect(shape.shapesEnum, isNull);
        expect(discoverCardShapePath(shape, const Size(120, 80)), isNull);
        continue;
      }
      expect(shape.shapesEnum, isNotNull, reason: '${shape.name} 缺少 Shapes 映射');
      final path = discoverCardShapePath(shape, const Size(120, 80));
      expect(path, isNotNull, reason: '${shape.name} 未生成路径');
      expect(path!.getBounds().isEmpty, isFalse, reason: '${shape.name} 路径为空');
    }
  });

  test('形状路径按 (shape, size) 缓存，第二次取同一实例', () {
    const size = Size(150, 90);
    final a = discoverCardShapePath(DiscoverCardShape.arch, size);
    final b = discoverCardShapePath(DiscoverCardShape.arch, size);
    expect(identical(a, b), isTrue);
    final c = discoverCardShapePath(DiscoverCardShape.arch, const Size(160, 90));
    expect(identical(a, c), isFalse);
    // 非法的 0 尺寸不崩。
    expect(discoverCardShapePath(DiscoverCardShape.arch, const Size(0, 0)), isNull);
    expect(discoverCardShapePath(DiscoverCardShape.arch, const Size(-1, 10)), isNull);
  });

  test('DiscoverShapeClipper 在形状变化时重新裁剪', () {
    const a = DiscoverShapeClipper(DiscoverCardShape.arch);
    const b = DiscoverShapeClipper(DiscoverCardShape.arch);
    const c = DiscoverShapeClipper(DiscoverCardShape.puffy);
    expect(a.shouldReclip(b), isFalse);
    expect(a.shouldReclip(c), isTrue);
    // rounded 走矩形兜底，不崩。
    const rounded = DiscoverShapeClipper(DiscoverCardShape.rounded);
    final rect = rounded.getClip(const Size(100, 50));
    expect(rect.contains(const Offset(10, 10)), isTrue);
  });

  test('多次 getClip 不污染缓存路径（级联优先级回归钉）', () {
    // 曾经写成 `cached ?? Path()..addRect(...)`：级联优先级低于 ??，每次
    // getClip 都往缓存 Path 追加整块矩形，异形渲染成直角矩形 / 反相。
    const size = Size(200, 120);
    const center = Offset(100, 60);
    const corner = Offset(1, 1);
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) continue;
      final clipper = DiscoverShapeClipper(shape);
      for (var i = 0; i < 4; i++) {
        final path = clipper.getClip(size);
        expect(path.contains(center), isTrue,
            reason: '${shape.name} 第 ${i + 1} 次 getClip 中心应仍被填充');
        expect(path.contains(corner), isFalse,
            reason: '${shape.name} 第 ${i + 1} 次 getClip 不应退化成直角矩形');
      }
    }
  });

  test('DiscoverShapeBorder：rounded 走圆角矩形，原生形状走 Path', () {
    final rounded = DiscoverShapeBorder(DiscoverCardShape.rounded);
    final native = DiscoverShapeBorder(DiscoverCardShape.puffy);
    final p1 = rounded.getOuterPath(const Rect.fromLTWH(0, 0, 100, 60));
    final p2 = native.getOuterPath(const Rect.fromLTWH(0, 0, 100, 60));
    expect(p1.getBounds().isEmpty, isFalse);
    expect(p2.getBounds().isEmpty, isFalse);
    expect(identical(p1, p2), isFalse);
    expect(p2.getBounds().width, closeTo(100, 1));
    // 颜色角色装饰：rounded 是 BoxDecoration，其余是 ShapeDecoration。
    expect(
      discoverCardDecoration(
        shape: DiscoverCardShape.rounded,
        radius: 24,
        color: const Color(0xFF112233),
      ),
      isA<BoxDecoration>(),
    );
    expect(
      discoverCardDecoration(
        shape: DiscoverCardShape.arch,
        radius: 24,
        color: const Color(0xFF112233),
      ),
      isA<ShapeDecoration>(),
    );
  });

  test('安全区：rounded 为 0，非法尺寸为 0；安全矩形角点在轮廓内、紧邻外侧不在', () {
    expect(discoverShapeSafeInsets(DiscoverCardShape.rounded, const Size(100, 100)),
        EdgeInsets.zero);
    expect(discoverShapeSafeInsets(DiscoverCardShape.flower, const Size(0, 0)),
        EdgeInsets.zero);
    expect(discoverShapeSafeInsets(DiscoverCardShape.flower, const Size(-5, 10)),
        EdgeInsets.zero);
    expect(DiscoverCardShape.rounded.safeFraction, 1);
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) continue;
      for (final size in const [Size(96, 96), Size(280, 132), Size(280, 280)]) {
        final insets = discoverShapeSafeInsets(shape, size);
        final path = discoverCardShapePath(shape, size)!;
        final safe = insets.deflateRect(Offset.zero & size);
        // 安全矩形四角稍微内缩一点应落在轮廓内。
        for (final corner in [
          safe.topLeft + const Offset(0.6, 0.6),
          safe.topRight + const Offset(-0.6, 0.6),
          safe.bottomLeft + const Offset(0.6, -0.6),
          safe.bottomRight + const Offset(-0.6, -0.6),
        ]) {
          expect(path.contains(corner), isTrue,
              reason: '${shape.name} $size 的安全角点 $corner 应在轮廓内');
        }
        expect(path.contains(safe.center), isTrue,
            reason: '${shape.name} $size 的安全区中心应在轮廓内');
        // 安全区不能过分保守：至少占卡片尺寸的 60%。
        expect(safe.width, greaterThan(size.width * 0.6),
            reason: '${shape.name} $size 的安全区过窄');
        expect(safe.height, greaterThan(size.height * 0.6),
            reason: '${shape.name} $size 的安全区过矮');
      }
    }
  });

  test('旋转路径：90/270 交换宽高生成再绕中心旋转，四角轮廓不越界；缓存按 rotation 区分', () {
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) continue;
      for (final size in const [Size(96, 96), Size(280, 132), Size(132, 280)]) {
        for (final rotation in const [0, 90, 180, 270]) {
          final path = discoverCardShapePath(shape, size, rotation: rotation);
          expect(path, isNotNull);
          final bounds = path!.getBounds();
          // 旋转后的轮廓仍贴合卡片边界（允许亚像素误差），不会跑出卡片。
          expect(bounds.left, greaterThanOrEqualTo(-0.75),
              reason: '${shape.name} $size @$rotation° 左越界 ${bounds.left}');
          expect(bounds.top, greaterThanOrEqualTo(-0.75),
              reason: '${shape.name} $size @$rotation° 上越界 ${bounds.top}');
          expect(bounds.right, lessThanOrEqualTo(size.width + 0.75),
              reason: '${shape.name} $size @$rotation° 右越界 ${bounds.right}');
          expect(bounds.bottom, lessThanOrEqualTo(size.height + 0.75),
              reason: '${shape.name} $size @$rotation° 下越界 ${bounds.bottom}');
        }
      }
      // 90° 与 0° 的路径不是同一个缓存实例；同参数第二次取同一实例。
      final a = discoverCardShapePath(shape, const Size(150, 90));
      final b = discoverCardShapePath(shape, const Size(150, 90), rotation: 90);
      final c = discoverCardShapePath(shape, const Size(150, 90), rotation: 90);
      expect(identical(a, b), isFalse);
      expect(identical(b, c), isTrue);
    }
  });

  test('旋转后的安全区：内容内接矩形仍落在轮廓内；90/270 用交换后的宽高比例并转置', () {
    for (final shape in DiscoverCardShape.values) {
      if (shape == DiscoverCardShape.rounded) continue;
      for (final size in const [Size(96, 96), Size(280, 132), Size(132, 280)]) {
        for (final rotation in const [0, 90, 180, 270]) {
          final insets = discoverShapeSafeInsets(shape, size, rotation: rotation);
          final path = discoverCardShapePath(shape, size, rotation: rotation)!;
          final safe = insets.deflateRect(Offset.zero & size);
          for (final corner in [
            safe.topLeft + const Offset(0.6, 0.6),
            safe.topRight + const Offset(-0.6, 0.6),
            safe.bottomLeft + const Offset(0.6, -0.6),
            safe.bottomRight + const Offset(-0.6, -0.6),
          ]) {
            expect(path.contains(corner), isTrue,
                reason: '${shape.name} $size @$rotation° 的安全角点 $corner 应在轮廓内');
          }
          expect(safe.width, greaterThan(size.width * 0.6));
          expect(safe.height, greaterThan(size.height * 0.6));
        }
      }
    }
  });

  test('旋转后的 clipper / border / ripple 在旋转变化时重新裁剪', () {
    const a = DiscoverShapeClipper(DiscoverCardShape.arch);
    const b = DiscoverShapeClipper(DiscoverCardShape.arch, rotation: 90);
    expect(a.shouldReclip(b), isTrue);
    expect(b.shouldReclip(const DiscoverShapeClipper(DiscoverCardShape.arch, rotation: 90)), isFalse);
    const border = DiscoverShapeBorder(DiscoverCardShape.arch, rotation: 90);
    const same = DiscoverShapeBorder(DiscoverCardShape.arch, rotation: 90);
    expect(border == same, isTrue);
    expect(border == const DiscoverShapeBorder(DiscoverCardShape.arch), isFalse);
    final ripple = discoverShapeRippleShape(DiscoverCardShape.arch, 24, rotation: 180);
    expect(ripple, isA<DiscoverShapeBorder>());
    expect((ripple as DiscoverShapeBorder).rotation, 180);
    // 圆角走 RoundedRectangleBorder，忽略旋转。
    expect(discoverShapeRippleShape(DiscoverCardShape.rounded, 24, rotation: 90),
        isA<RoundedRectangleBorder>());
    final deco = discoverCardDecoration(
        shape: DiscoverCardShape.arch, radius: 24, color: Colors.black, rotation: 270);
    expect((deco as ShapeDecoration).shape, isA<DiscoverShapeBorder>());
    expect(((deco.shape as DiscoverShapeBorder)).rotation, 270);
  });

  testWidgets('DiscoverShapeSwatch 各旋转角度渲染无异常', (tester) async {
    for (final shape in DiscoverCardShape.values) {
      for (final rotation in const [0, 90, 180, 270]) {
        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Center(
              child: DiscoverShapeSwatch(shape: shape, selected: true, rotation: rotation),
            ),
          ),
        ));
        expect(tester.takeException(), isNull, reason: '${shape.name} @$rotation° 渲染异常');
      }
    }
  });

  testWidgets('DiscoverShapeSwatch 对每个形状都能渲染且无异常', (tester) async {
    for (final shape in DiscoverCardShape.values) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Center(
            child: DiscoverShapeSwatch(shape: shape, selected: shape == DiscoverCardShape.arch),
          ),
        ),
      ));
      expect(tester.takeException(), isNull, reason: '${shape.name} 渲染异常');
    }
  });

  test('形变路径 discoverCardMorphPath：各外形/旋转的 0/0.5/1 帧都为有效轮廓，非法尺寸返回 null', () {
    const size = Size(160, 100);
    const center = Offset(80, 50);
    for (final from in DiscoverCardShape.values) {
      for (final to in [from, DiscoverCardShape.flower]) {
        for (final rotation in const [0, 90]) {
          for (final t in const [0.0, 0.5, 1.0]) {
            final path = discoverCardMorphPath(
              fromShape: from,
              fromRotation: rotation,
              toShape: to,
              toRotation: rotation,
              size: size,
              radius: 24,
              progress: t,
            );
            expect(path, isNotNull, reason: '${from.name}→${to.name}@$rotation t=$t');
            expect(path!.getBounds().isEmpty, isFalse,
                reason: '${from.name}→${to.name}@$rotation t=$t 路径为空');
            expect(path.contains(center), isTrue,
                reason: '${from.name}→${to.name}@$rotation t=$t 中心应在轮廓内');
          }
        }
      }
    }
    expect(
      discoverCardMorphPath(
        fromShape: DiscoverCardShape.arch,
        fromRotation: 0,
        toShape: DiscoverCardShape.flower,
        toRotation: 0,
        size: Size.zero,
        radius: 24,
        progress: 0.5,
      ),
      isNull,
    );
  });

  test('形变路径端点：rounded 起点是圆角矩形，异形终点在缺口处不在轮廓内', () {
    const size = Size(160, 100);
    const center = Offset(80, 50);
    final start = discoverCardMorphPath(
      fromShape: DiscoverCardShape.rounded,
      fromRotation: 0,
      toShape: DiscoverCardShape.arch,
      toRotation: 0,
      size: size,
      radius: 24,
      progress: 0,
    )!;
    expect(start.contains(center), isTrue);
    expect(start.contains(const Offset(1, 1)), isFalse, reason: '圆角矩形的圆角外应被切掉');
    final end = discoverCardMorphPath(
      fromShape: DiscoverCardShape.rounded,
      fromRotation: 0,
      toShape: DiscoverCardShape.arch,
      toRotation: 0,
      size: size,
      radius: 24,
      progress: 1,
    )!;
    expect(end.contains(center), isTrue);
    expect(end.contains(const Offset(1, 1)), isFalse, reason: '拱形左上缺口应被切掉');
  });

  test('配色角色分工：模块族 → tone；容器底与前景走成对 on* 角色', () {
    expect(discoverCardToneFor(DiscoverSection.daily), DiscoverCardTone.primary);
    expect(discoverCardToneFor(DiscoverSection.personalFm), DiscoverCardTone.primary);
    expect(discoverCardToneFor(DiscoverSection.newSongs), DiscoverCardTone.secondary);
    expect(discoverCardToneFor(DiscoverSection.homeDiscover), DiscoverCardTone.secondary);
    expect(discoverCardToneFor(DiscoverSection.conceptNewSong), DiscoverCardTone.tertiary);
    expect(discoverCardToneFor(DiscoverSection.conceptCard1), DiscoverCardTone.tertiary);
    expect(discoverCardToneFor(DiscoverSection.conceptCard10), DiscoverCardTone.tertiary);
    expect(discoverCardToneFor(DiscoverSection.newAlbums), DiscoverCardTone.surface);
    expect(discoverCardToneFor(DiscoverSection.discoveryCards), DiscoverCardTone.surface);

    final cs = ColorScheme.fromSeed(seedColor: const Color(0xFF6750A4));
    final primary = discoverCardToneColors(cs, DiscoverCardTone.primary);
    expect(primary.container, cs.primaryContainer);
    expect(primary.onContainer, cs.onPrimaryContainer);
    expect(primary.onContainerMuted, cs.onPrimaryContainer);
    final secondary = discoverCardToneColors(cs, DiscoverCardTone.secondary);
    expect(secondary.container, cs.secondaryContainer);
    expect(secondary.onContainer, cs.onSecondaryContainer);
    final tertiary = discoverCardToneColors(cs, DiscoverCardTone.tertiary);
    expect(tertiary.container, cs.tertiaryContainer);
    expect(tertiary.onContainer, cs.onTertiaryContainer);
    // 表面档保持现行取值（壳底色 surfaceContainerLow / 次要前景 onSurfaceVariant）。
    final surface = discoverCardToneColors(cs, DiscoverCardTone.surface);
    expect(surface.container, cs.surfaceContainerLow);
    expect(surface.onContainer, cs.onSurface);
    expect(surface.onContainerMuted, cs.onSurfaceVariant);
  });
}
