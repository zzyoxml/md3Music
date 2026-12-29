import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide RoundedPolygon, CornerRounding;
import 'package:md3music/core/services/app_icon_service.dart';
import 'package:md3music/modules/settings/settings_page.dart';

void main() {
  Widget buildHost(Size size, ValueChanged<String> onSelect) {
    return MediaQuery(
      data: MediaQueryData(size: size),
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    showDragHandle: true,
                    builder: (sheetCtx) => AppIconPickerSheet(
                      selectedMode: 'bars_m_dark',
                      onSelect: onSelect,
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('常规手机竖屏：全部 7 个图标变体一次完整显示不被截断', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildHost(const Size(390, 844), (_) {}));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(AppIconService.variants, hasLength(7));
    for (final variant in AppIconService.variants) {
      final finder = find.text(variant.label);
      expect(finder, findsOneWidget, reason: '缺少 ${variant.label}');
      final bottom = tester.getBottomLeft(finder).dy;
      final top = tester.getTopLeft(finder).dy;
      expect(top, greaterThanOrEqualTo(0), reason: '${variant.label} 顶部越界');
      expect(bottom, lessThanOrEqualTo(844), reason: '${variant.label} 底部被截断');
    }
    // 最后一项「竖条 M 图标（浅色）」的勾选圈也完整在屏内
    final lastRadio = find.byIcon(Icons.radio_button_unchecked).last;
    expect(tester.getBottomLeft(lastRadio).dy, lessThanOrEqualTo(844));
  });

  testWidgets('矮屏手机：弹窗不溢出且可滚动点到最后一个浅色变体', (tester) async {
    tester.view.physicalSize = const Size(360, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    String? picked;
    await tester.pumpWidget(buildHost(const Size(360, 600), (m) => picked = m));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('竖条 M 图标（浅色）'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('竖条 M 图标（浅色）'));
    await tester.pumpAndSettle();
    expect(picked, 'bars_m_light');
    expect(find.text('选择桌面图标（切换后桌面图标立即生效，不打断播放）'), findsNothing,
        reason: '选择后弹窗应正常关闭');
  });
}
