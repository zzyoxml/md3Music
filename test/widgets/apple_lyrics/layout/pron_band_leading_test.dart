import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_layout.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:md3music/widgets/apple_lyrics/layout/lyric_ruby_layout.dart';
import 'package:md3music/widgets/apple_lyrics/models/lyric_line.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 逐字音译带的**额外预留量**（advance）度量测试。
///
/// 钉住 2026-12-14 真机反馈的修复：「开启逐字罗马音后间奏点位置偏下且行间距
/// 偏大」——带此前挂在行盒底之外、整条带高都追加到行下方；新口径先住进行盒
/// 自带空白、再借用下一行行盒顶部的无墨区，只有装不下时才补一截。
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LyricPreferences.instance.reset();
    LyricRubyLayout.clearBaselineRatioCache();
  });

  tearDown(() {
    LyricRubyLayout.clearBaselineRatioCache();
    LyricPreferences.instance.reset();
  });

  LyricLine pronLine() => const LyricLine(
        startTime: 0,
        duration: 2000,
        text: '花鳥',
        words: <LyricWord>[
          LyricWord(startTime: 0, duration: 1000, text: '花', pronunciation: 'hana'),
          LyricWord(startTime: 1000, duration: 1000, text: '鳥', pronunciation: 'tori'),
        ],
      );

  test('A1. 默认行距（手机 29px/1.4×，Windows 上被钳到 1.2×）：带完全装得下', () async {
    await LyricPreferences.instance.setFontSize(29);
    await LyricPreferences.instance.setLineSpacing(1.4);
    const double fs = 29;
    final double rowHeight = fs * LyricLayout.lineHeight;
    final double protrusion = LyricRubyLayout.pronunciationProtrusion(
      mainFontSize: fs,
      rowHeight: rowHeight,
      bandRows: 1,
    );
    final double advance = LyricRubyLayout.pronunciationAdvance(
      mainFontSize: fs,
      rowHeight: rowHeight,
      nextRowHeight: rowHeight,
      bandRows: 1,
    );
    expect(LyricLayout.lineHeight, greaterThan(2.2),
        reason: '前置条件：手机默认行盒约 2.3~2.7em');
    expect(protrusion, greaterThan(0),
        reason: '带本身仍会越过行盒底一点（可见部分不压缩）');
    expect(advance, lessThan(1.0),
        reason: '默认行距下不得为后续行额外预留高度（否则行距被撑大、间奏点被顶下）');
    // 带「借用」的只是下一行行盒顶部本来就不会画字的那截空白
    expect(
      LyricRubyLayout.inkFreeTopOfRow(fs, rowHeight),
      greaterThanOrEqualTo(protrusion),
      reason: '伸出量必须落在下一行的无墨区内，不能与非当前行正文重叠',
    );
  });

  test('A2. 行距调紧（Windows 50px/0.4×）：只补装不下的那一截', () async {
    await LyricPreferences.instance.setFontSize(50);
    await LyricPreferences.instance.setLineSpacing(0.4);
    const double fs = 50;
    final double rowHeight = fs * LyricLayout.lineHeight;
    final double protrusion = LyricRubyLayout.pronunciationProtrusion(
      mainFontSize: fs,
      rowHeight: rowHeight,
      bandRows: 1,
    );
    final double advance = LyricRubyLayout.pronunciationAdvance(
      mainFontSize: fs,
      rowHeight: rowHeight,
      nextRowHeight: rowHeight,
      bandRows: 1,
    );
    expect(advance, greaterThan(0), reason: '紧行距下确实装不下');
    expect(advance, lessThanOrEqualTo(protrusion + 1e-6),
        reason: '预留在伸出量之内（不重复预留整条带）');
  });

  test('A3. 行距越大额外预留越小（单调）', () async {
    const double fs = 40;
    final List<double> advances = <double>[];
    for (final double spacing in <double>[0.4, 0.8, 1.2, 1.4]) {
      await LyricPreferences.instance.setLineSpacing(spacing);
      final double rowHeight = fs * LyricLayout.lineHeight;
      advances.add(
        LyricRubyLayout.pronunciationAdvance(
          mainFontSize: fs,
          rowHeight: rowHeight,
          nextRowHeight: rowHeight,
          bandRows: 1,
        ),
      );
    }
    for (int i = 1; i < advances.length; i++) {
      expect(advances[i], lessThanOrEqualTo(advances[i - 1] + 1e-6),
          reason: '行距越松，需要额外预留的越少（$advances）');
    }
    expect(advances.last, lessThan(1.0), reason: '松行距下应完全装下');
  });

  test('A4. 视图行高预算与新口径一致（不按 showTranslation 短路）', () async {
    const double fs = 40;
    final double rowHeight = fs * LyricLayout.lineHeight;
    await LyricPreferences.instance.setShowTranslation(true);
    final double on =
        LyricLayout.pronunciationAdvanceHeight(
      pronLine(),
      fs,
      rowStarts: const <int>[0],
      rowCount: 1,
      availableWidth: 600,
      mainLineHeight: rowHeight,
    );
    await LyricPreferences.instance.setShowTranslation(false);
    final double off =
        LyricLayout.pronunciationAdvanceHeight(
      pronLine(),
      fs,
      rowStarts: const <int>[0],
      rowCount: 1,
      availableWidth: 600,
      mainLineHeight: rowHeight,
    );
    expect(on, closeTo(off, 1e-9), reason: '预算不随开关塌缩（高度由进度动画收起）');
    expect(off, lessThan(1.0), reason: '默认行距下额外预留为 0');
  });
}
