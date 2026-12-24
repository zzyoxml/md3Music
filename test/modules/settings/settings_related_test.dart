// 「猜你想找」关系表一致性：每条关系的 anchor / related 都必须能在索引中解析到，
// 否则卡片会指向不存在的设置项（改标签后忘记同步关系表时这里会失败）。
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/settings/settings_search_index.g.dart';
import 'package:md3music/modules/settings/settings_related.dart';

void main() {
  // 直接读生成的索引产物（与页面运行时同一份）。
  final index = kSettingsSearchIndex;

  test('关系表非空且没有重复关联', () {
    expect(kSettingsRelations, isNotEmpty);
    final keys = kSettingsRelations
        .map(
          (relation) =>
              '${relation.anchor.category}/${relation.anchor.subpage}/'
              '${relation.anchor.label} -> ${relation.related.category}/'
              '${relation.related.subpage}/${relation.related.label}',
        )
        .toSet();
    expect(keys, hasLength(kSettingsRelations.length));
  });

  for (final relation in kSettingsRelations) {
    test('anchor ${relation.anchor.label} / related ${relation.related.label} 可解析',
        () {
      final anchorHits = index.where((e) => relation.anchor.matches(e));
      expect(
        anchorHits,
        isNotEmpty,
        reason: 'anchor ${relation.anchor.category}/${relation.anchor.subpage}/'
            '${relation.anchor.label} 不在索引中',
      );
      final relatedHits = index.where((e) => relation.related.matches(e));
      expect(
        relatedHits,
        isNotEmpty,
        reason: 'related ${relation.related.category}/${relation.related.subpage}/'
            '${relation.related.label} 不在索引中',
      );
      expect(relation.reason.trim(), isNotEmpty);
    });
  }

  test('同一 anchor 页的关联不超过 4 条（卡片上限）', () {
    final counts = <String, int>{};
    for (final r in kSettingsRelations) {
      final key = '${r.anchor.category}/${r.anchor.subpage}';
      counts[key] = (counts[key] ?? 0) + 1;
    }
    for (final entry in counts.entries) {
      expect(
        entry.value,
        lessThanOrEqualTo(4),
        reason: '${entry.key} 有 ${entry.value} 条关联，超出卡片 4 行上限',
      );
    }
  });
}
