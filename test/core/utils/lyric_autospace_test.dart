/// P2-3「中英文自动间距」单测。
///
/// 钉住四条契约（对齐 AMLL / LyricKt `LyricTextAutospace`）：
/// 1. 插入规则：CJK↔拉丁、CJK↔数字、数字↔波浪号 之间插入全角空格；
/// 2. 不插入：纯中文、纯英文、标点旁、emoji 序列；
/// 3. 源文本不被修改：返回结果带 source→display 偏移映射；
/// 4. 无插入时零开销：直接返回原串且无映射表。
library;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/core/utils/lyric_autospace.dart';
import 'package:md3music/core/utils/lyric_wrap_plan.dart';

TextStyle styleOf(double size) => TextStyle(fontSize: size);

void main() {
  group('applyAutospace —— 插入规则', () {
    test('CJK 与拉丁之间插入全角空格', () {
      final r = applyAutospace('我love你');
      expect(r.hasGaps, isTrue);
      expect(r.text, '我\u3000love\u3000你');
    });

    test('CJK 与数字之间插入', () {
      expect(applyAutospace('第1章').text, '第\u30001\u3000章');
    });

    test('数字与波浪号之间插入', () {
      expect(applyAutospace('1~2').text, '1\u3000~\u30002');
    });

    test('纯中文不插入', () {
      final r = applyAutospace('这是一句中文');
      expect(r.hasGaps, isFalse);
      expect(r.text, '这是一句中文');
    });

    test('纯英文不插入', () {
      final r = applyAutospace('hello world');
      expect(r.hasGaps, isFalse);
      expect(r.text, 'hello world');
    });

    test('标点旁不插入', () {
      // 逗号两侧既不 CJK↔拉丁 也不 CJK↔数字（标点归 other）
      final r = applyAutospace('我，love');
      // 「我」与「，」之间无间距；「，」与「love」之间（other→latin）无间距
      expect(r.text, '我，love');
    });

    test('emoji 序列不被拆开', () {
      final r = applyAutospace('好❤️看');
      // 爱心 + VS16 属 other，不与 CJK 插间距
      expect(r.hasGaps, isFalse);
      expect(r.text, '好❤️看');
    });

    test('空串安全', () {
      final r = applyAutospace('');
      expect(r.text, '');
      expect(r.hasGaps, isFalse);
    });
  });

  group('applyAutospace —— 偏移映射', () {
    test('无插入时映射按原值返回', () {
      final r = applyAutospace('中文');
      expect(r.displayOffset(1), 1);
      expect(r.hasGapBefore(1), isFalse);
    });

    test('插入后源偏移正确映射到显示偏移', () {
      final r = applyAutospace('我love'); // 我 \u3000 l o v e
      expect(r.text.length, 6);
      // 源偏移 1（'l'）在显示串里是 2
      expect(r.displayOffset(1), 2);
      expect(r.hasGapBefore(1), isTrue);
    });

    test('源文本拼接无损（去掉插入字符后等于原文）', () {
      const src = '我love你2~3中文';
      final r = applyAutospace(src);
      expect(r.text.replaceAll(kAutospaceGapChar, ''), src,
          reason: '自动间距只插入、不删改源文本');
    });
  });

  group('needsAutospaceGap 组合表', () {
    test('CJK↔LATIN / CJK↔NUMBER / NUMBER↔WAVE 需要间距', () {
      expect(needsAutospaceGap(AutospaceKind.cjk, AutospaceKind.latin), isTrue);
      expect(needsAutospaceGap(AutospaceKind.latin, AutospaceKind.cjk), isTrue);
      expect(needsAutospaceGap(AutospaceKind.cjk, AutospaceKind.number), isTrue);
      expect(needsAutospaceGap(AutospaceKind.number, AutospaceKind.cjk), isTrue);
      expect(needsAutospaceGap(AutospaceKind.number, AutospaceKind.wave), isTrue);
      expect(needsAutospaceGap(AutospaceKind.wave, AutospaceKind.number), isTrue);
    });

    test('其它组合不插入', () {
      expect(needsAutospaceGap(AutospaceKind.cjk, AutospaceKind.cjk), isFalse);
      expect(needsAutospaceGap(AutospaceKind.latin, AutospaceKind.latin), isFalse);
      expect(needsAutospaceGap(AutospaceKind.cjk, AutospaceKind.other), isFalse);
      expect(needsAutospaceGap(AutospaceKind.other, AutospaceKind.latin), isFalse);
      expect(needsAutospaceGap(AutospaceKind.latin, AutospaceKind.wave), isFalse);
    });
  });

  group('换行计划同源（本仓铁律）', () {
    test('开启自动间距：行文本带间距，行宽也计入间距', () {
      final plan = LyricWrapPlanner.forText(
        '我love你',
        styleOf(20),
        1000,
        balanced: true,
        autoSpace: true,
      );
      expect(plan.rowTexts.join(), contains(kAutospaceGapChar));
      // 行宽必须大于「无间距」版本，证明间距计入了测量
      final noSpace = LyricWrapPlanner.forText(
        '我love你',
        styleOf(20),
        1000,
        balanced: true,
        autoSpace: false,
      );
      expect(plan.rowWidths.first, greaterThan(noSpace.rowWidths.first),
          reason: '间距必须计入行宽，否则测宽与绘制不同源');
    });

    test('关闭自动间距：行文本不含间距（零回归）', () {
      final plan = LyricWrapPlanner.forText(
        '我love你',
        styleOf(20),
        1000,
        balanced: true,
        autoSpace: false,
      );
      expect(plan.rowTexts.join(), isNot(contains(kAutospaceGapChar)));
    });

    test('缓存键含 autoSpace：开关切换不会命中旧计划', () {
      final on = LyricWrapPlanner.forText(
        '我love你',
        styleOf(20),
        1000,
        balanced: true,
        autoSpace: true,
      );
      final off = LyricWrapPlanner.forText(
        '我love你',
        styleOf(20),
        1000,
        balanced: true,
        autoSpace: false,
      );
      expect(identical(on, off), isFalse,
          reason: 'autoSpace 必须进缓存键，否则切换开关会拿到旧计划');
      expect(on.rowTexts.join(), isNot(off.rowTexts.join()));
    });
  });
}
