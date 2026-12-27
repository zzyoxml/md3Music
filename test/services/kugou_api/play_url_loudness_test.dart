import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    kugouUrlLoudness.clear();
  });

  test('读取 info 里的响度，外层字段优先', () {
    final nested = KugouPlayUrl.fromJson({
      'url': 'u1',
      'info': {'volume': -9.5, 'volume_peak': -0.3, 'volume_gain': -4.5},
    });
    expect(nested.volumeLufs, -9.5);
    expect(nested.volumePeakDb, -0.3);
    expect(nested.volumeGainDb, -4.5);

    final outer = KugouPlayUrl.fromJson({
      'url': 'u2',
      'volume': -12,
      'info': {'volume': -9.5},
    });
    expect(outer.volumeLufs, -12);
  });

  test('以 0 占位的未分析响度视为没有数据', () {
    final url = KugouPlayUrl.fromJson({
      'url': 'u',
      'info': {'volume': 0, 'volume_peak': 0, 'volume_gain': 0},
    });
    expect(url.volumeLufs, isNull);
    expect(url.volumePeakDb, isNull);
    expect(url.volumeGainDb, isNull);
    expect(loudnessForUrl('u'), isNull);
  });

  test('缓存超量时保存最新的 300 笔', () async {
    for (var i = 0; i < 305; i++) {
      KugouPlayUrl.fromJson({'url': 'u$i', 'volume': -10});
    }
    await pumpEventQueue();
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs
        .getKeys()
        .map(prefs.get)
        .whereType<String>()
        .map(jsonDecode)
        .whereType<List>()
        .single;
    expect(saved, hasLength(300));
    expect((saved.first as Map)['u'], 'u5');
    expect((saved.last as Map)['u'], 'u304');
  });
}
