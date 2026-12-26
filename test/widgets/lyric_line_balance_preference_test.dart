/// 「平衡行换行」偏好的两态行为：默认关闭、可持久化、reset 回默认。
///
/// AM 与 MD3 播放页共用 `lyric_line_balance`；旧的 `md3_lyric_line_balance`
/// 只在首次加载时迁移一次。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:kupod_musicdisk/widgets/apple_lyrics/layout/lyric_preferences.dart';
import 'package:kupod_musicdisk/widgets/md3_lyric_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.reset();
    await Md3LyricPreferences.instance.reset();
  });
  tearDown(() async {
    await LyricPreferences.instance.reset();
    await Md3LyricPreferences.instance.reset();
  });

  test('首次加载时 AM 播放页效果及歌词换行默认全部关闭', () async {
    SharedPreferences.setMockInitialValues({});
    await LyricPreferences.instance.load();
    await Md3LyricPreferences.instance.load();

    expect(LyricPreferences.instance.useDuetLayout, isFalse);
    expect(LyricPreferences.instance.useDynamicLyricColor, isFalse);
    expect(LyricPreferences.instance.useGaussianBlur, isFalse);
    expect(LyricPreferences.instance.useGlowEffect, isFalse);
    expect(LyricPreferences.instance.lineBalance, isFalse);
    expect(LyricPreferences.instance.ecoMode, isFalse);
  });

  test('setter 先通知再落盘', () async {
    await LyricPreferences.instance.setLineBalance(true);
    int notified = 0;
    void listener() => notified++;
    LyricPreferences.instance.addListener(listener);
    addTearDown(() => LyricPreferences.instance.removeListener(listener));

    await LyricPreferences.instance.setLineBalance(false);
    expect(notified, 1, reason: '值变化必须 notifyListeners，视图才能重算换行');
    expect(LyricPreferences.instance.lineBalance, isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('lyric_line_balance'), isFalse);
  });

  test('同值写入不重复通知（沿用仓内 setter 的门控写法）', () async {
    await LyricPreferences.instance.setLineBalance(false);
    int notified = 0;
    void listener() => notified++;
    LyricPreferences.instance.addListener(listener);
    addTearDown(() => LyricPreferences.instance.removeListener(listener));

    await LyricPreferences.instance.setLineBalance(false);
    expect(notified, 0);
  });

  test('迁移：AM 未设置过时沿用旧 MD3 开关，并清掉旧 key', () async {
    SharedPreferences.setMockInitialValues({'md3_lyric_line_balance': true});
    final prefs = await SharedPreferences.getInstance();
    expect(await LyricPreferences.readLineBalance(prefs), isTrue);
    expect(prefs.getBool('lyric_line_balance'), isTrue);
    expect(prefs.containsKey('md3_lyric_line_balance'), isFalse);
  });

  test('迁移：AM 已有设置时以 AM 为准', () async {
    SharedPreferences.setMockInitialValues({
      'lyric_line_balance': false,
      'md3_lyric_line_balance': true,
    });
    final prefs = await SharedPreferences.getInstance();
    expect(await LyricPreferences.readLineBalance(prefs), isFalse);
    expect(prefs.containsKey('md3_lyric_line_balance'), isFalse);
  });
}
