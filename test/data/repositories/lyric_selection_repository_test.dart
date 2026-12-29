import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/lyric_selection_repository.dart';
import 'package:md3music/services/kugou_api/lyric_candidate.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _storageKey = 'lyric_manual_selection_map';

LyricCandidate _candidate(String id, {String accesskey = 'key'}) =>
    LyricCandidate.fromJson({
      'id': id,
      'accesskey': accesskey,
      'score': 90,
      'duration': 180000,
      'product_from': '官方推荐歌词',
      'krctype': 1,
      'song': '歌名',
      'singer': '歌手',
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LyricSelectionRepository.debugResetForTest();
  });

  test('put 后可同步读取，flush 落盘只存选择不存正文', () async {
    final repository = LyricSelectionRepository();
    await repository.ensureLoaded();

    await repository.put('hash-a', _candidate('lyric-1'));
    expect(repository.get('hash-a')?.id, 'lyric-1');
    expect(repository.has('hash-a'), isTrue);

    await repository.flush();
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    expect(raw, isNotNull);
    final decoded = jsonDecode(raw!) as Map<String, dynamic>;
    expect((decoded['hash-a'] as Map)['id'], 'lyric-1');
    // 选择记录里不该出现 lyrics / content 这类正文字段
    expect(raw.contains('decodeContent'), isFalse);
    expect(raw.contains('"content"'), isFalse);
  });

  test('remove 清除单曲选择，clearAll 清空全部', () async {
    final repository = LyricSelectionRepository();
    await repository.ensureLoaded();
    await repository.put('hash-a', _candidate('lyric-1'));
    await repository.put('hash-b', _candidate('lyric-2'));

    await repository.remove('hash-a');
    expect(repository.get('hash-a'), isNull);
    expect(repository.get('hash-b')?.id, 'lyric-2');

    await repository.clearAll();
    expect(repository.get('hash-b'), isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_storageKey), isNull);
  });

  test('不可用候选（缺 accesskey）不写入', () async {
    final repository = LyricSelectionRepository();
    await repository.ensureLoaded();

    await repository.put('hash-a', _candidate('lyric-1', accesskey: ''));
    expect(repository.get('hash-a'), isNull);

    await repository.put('   ', _candidate('lyric-2'));
    expect(repository.get(''), isNull);
  });

  test('脏数据按空表处理，坏条目被丢弃', () async {
    SharedPreferences.setMockInitialValues({
      _storageKey: jsonEncode({
        'good': {
          'id': 'lyric-1',
          'accesskey': 'key',
          'score': 70,
          'duration': 180000,
        },
        'no-key': {'id': 'lyric-2'},
        'not-a-map': 'oops',
      }),
    });
    final repository = LyricSelectionRepository();
    await repository.ensureLoaded();

    final all = await repository.getAll();
    expect(all.keys, ['good']);
    expect(all['good']?.id, 'lyric-1');
  });

  test('整个存储损坏时退化为空表，不抛异常', () async {
    SharedPreferences.setMockInitialValues({_storageKey: '{not-json'});
    final repository = LyricSelectionRepository();

    await repository.ensureLoaded();
    expect(await repository.getAll(), isEmpty);
  });

  test('ensureLoaded 之前 get 返回 null（不抛错）', () {
    LyricSelectionRepository.debugResetForTest();
    expect(LyricSelectionRepository().get('hash-a'), isNull);
  });
}