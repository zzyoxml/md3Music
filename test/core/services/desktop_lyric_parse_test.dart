import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';

/// 2000 行 × 约 30 字节 ≈ 60KB，稳定超过 32KB isolate 阈值。
String _buildBigLyric() {
  final big = StringBuffer();
  for (int i = 0; i < 2000; i++) {
    big.writeln(
      '[00:${(i % 60).toString().padLeft(2, '0')}.${(i % 100).toString().padLeft(2, '0')}]第$i行歌词内容测试文本',
    );
  }
  return big.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(clearParsedLyricCache);

  test('小文本直接解析', () async {
    final lines = await parseLyricOffMainThread('[00:01.00]你好');
    expect(lines, isNotEmpty);
    expect(lines.first.text, '你好');
  });

  test('超过 32KB 的大文本经 isolate 解析结果一致', () async {
    final lines = await parseLyricOffMainThread(_buildBigLyric());
    expect(lines.length, 2000);
  });

  group('解析结果复用缓存', () {
    test('相同输入（桌面歌词 / Lyricon 同曲）复用同一解析结果', () async {
      final first = await parseLyricOffMainThread('[00:01.00]你好');
      final second = await parseLyricOffMainThread('[00:01.00]你好');
      expect(
        identical(first, second),
        isTrue,
        reason: '同一文本重复解析应直接命中 LRU，避免同曲被解析两遍',
      );
    });

    test('翻译 / 罗马音不同视为不同缓存键，不串歌', () async {
      const text = '[00:01.00]你好';
      final plain = await parseLyricOffMainThread(text);
      final translated = await parseLyricOffMainThread(
        text,
        translationText: '[00:01.00]hello',
      );
      final roma = await parseLyricOffMainThread(text, romaText: 'ni hao');
      expect(identical(plain, translated), isFalse);
      expect(identical(plain, roma), isFalse);
      expect(identical(translated, roma), isFalse);
    });

    test('并发同键请求合并为一次解析（in-flight 去重）', () async {
      final big = _buildBigLyric();
      final a = parseLyricOffMainThread(big);
      final b = parseLyricOffMainThread(big);
      expect(identical(a, b), isTrue, reason: '在途同键请求应共享同一个 Future');
      final results = await Future.wait([a, b]);
      expect(results[0].length, 2000);
      expect(identical(results[0], results[1]), isTrue);
    });

    test('LRU 超过容量（8 条）淘汰最久未用项', () async {
      final first = await parseLyricOffMainThread('[00:01.00]第0句');
      final second = await parseLyricOffMainThread('[00:01.00]第1句');
      for (int i = 2; i < 9; i++) {
        await parseLyricOffMainThread('[00:01.00]第$i句');
      }
      // 第 0 句最先进入，已超出容量被淘汰；第 1 句仍在缓存中（先验证，
      // 避免随后重解析第 0 句写回缓存时把第 1 句挤出去）。
      final secondAgain = await parseLyricOffMainThread('[00:01.00]第1句');
      final firstAgain = await parseLyricOffMainThread('[00:01.00]第0句');
      expect(identical(second, secondAgain), isTrue);
      expect(identical(first, firstAgain), isFalse);
    });
  });

  test('锁屏整包推送重置轻量进度的500ms节流基线', () {
    final gate = LockScreenProgressPushGate();
    gate.markFullPush(nowMs: 1000, isPlaying: true);

    expect(gate.shouldPush(nowMs: 1499, isPlaying: true), isFalse);
    expect(gate.shouldPush(nowMs: 1500, isPlaying: true), isTrue);
    expect(gate.shouldPush(nowMs: 1600, isPlaying: false), isTrue);
    expect(gate.shouldPush(nowMs: 2099, isPlaying: false), isFalse);
    expect(gate.shouldPush(nowMs: 2100, isPlaying: false), isTrue);
    gate.reset();
    expect(gate.shouldPush(nowMs: 2200, isPlaying: false), isTrue);
  });
}
