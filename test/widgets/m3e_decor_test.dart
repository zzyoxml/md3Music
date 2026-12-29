import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m3e_core/m3e_core.dart';
import 'package:md3music/core/theme/app_typography.dart';
import 'package:md3music/widgets/app_empty_state.dart';
import 'package:md3music/widgets/m3e_decor.dart';
import 'package:md3music/widgets/smart_artwork_image.dart';

void main() {
  group('M3EDecorIconPlate / AppEmptyState（P2-4）', () {
    testWidgets('空态图标垫统一装饰形状底，取色用 primaryContainer 成对角色', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AppEmptyState(
              icon: Icons.inbox_outlined,
              title: '这里还没有内容',
              subtitle: '换个条件试试',
            ),
          ),
        ),
      );

      expect(find.byType(M3EDecorIconPlate), findsOneWidget);
      expect(find.byType(M3EShape), findsOneWidget);
      expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);

      final ColorScheme cs = Theme.of(tester.element(find.text('这里还没有内容'))).colorScheme;
      final Icon icon = tester.widget<Icon>(find.byIcon(Icons.inbox_outlined));
      expect(icon.color, cs.onPrimaryContainer);
      final M3EDecorIconPlate plate =
          tester.widget<M3EDecorIconPlate>(find.byType(M3EDecorIconPlate));
      expect(plate.plateColor ?? cs.primaryContainer, cs.primaryContainer);
      expect(tester.takeException(), isNull);
    });

    testWidgets('极简文字变体不渲染形状底', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppEmptyState.text(title: '暂无数据')),
        ),
      );
      expect(find.byType(M3EDecorIconPlate), findsNothing);
    });

    testWidgets('SmartArtworkImage 无封面占位复用同一形状语言，且不改封面圆角', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SmartArtworkImage(size: 52, borderRadius: 6),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(M3EDecorIconPlate), findsOneWidget);
      expect(find.byIcon(Icons.music_note), findsOneWidget);
      final ClipRRect clip =
          tester.widget<ClipRRect>(find.byType(ClipRRect).first);
      expect(clip.borderRadius, BorderRadius.circular(6));
    });
  });

  group('M3ETypeLanding.primaryAction（P2-2）', () {
    test('主操作文案在 labelLarge 上叠 wght 700', () {
      final TextStyle style = M3ETypeLanding.primaryAction(
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      );
      expect(style.fontWeight, FontWeight.w700);
      expect(
        style.fontVariations,
        contains(const FontVariation('wght', 700)),
      );
      // 未传 baseline 也能拿到可用字号兜底
      final TextStyle fallback = M3ETypeLanding.primaryAction(null);
      expect(fallback.fontSize, 14);
      expect(fallback.fontWeight, FontWeight.w700);
    });
  });
}