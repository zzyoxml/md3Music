import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/repositories/lyric_selection_repository.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/providers/lyric_selection_controller.dart';
import 'package:md3music/services/kugou_api/lyric_candidate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

LyricCandidate _candidate(String id) => LyricCandidate.fromJson({
  'id': id,
  'accesskey': 'key-$id',
  'score': 95,
  'duration': 180000,
  'product_from': '官方推荐歌词',
  'song': '歌名',
  'singer': '歌手',
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    LyricSelectionRepository.debugResetForTest();
  });

  tearDown(uninstallFakeSecureStorage);

  test('应用候选：落库 + 记录当前版本 + 广播刷新', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);
    var bumps = 0;
    String? bumpedIdentity;
    void listener() {
      bumps++;
      bumpedIdentity = LyricSelectionController.instance.identity;
    }

    LyricSelectionController.instance.addListener(listener);
    addTearDown(
      () => LyricSelectionController.instance.removeListener(listener),
    );

    final candidate = _candidate('lyric-1');
    await provider.applyLyricCandidate('hash-a', candidate);

    expect(LyricSelectionRepository().get('hash-a')?.id, 'lyric-1');
    expect(provider.currentLyricCandidateKey, candidate.key);
    expect(bumps, 1);
    expect(bumpedIdentity, 'hash-a');
    expect(provider.lyricSelectionFor('hash-a')?.id, 'lyric-1');
  });

  test('恢复智能推荐：清掉选择与当前版本标记，并广播', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);
    var bumps = 0;
    void listener() => bumps++;
    LyricSelectionController.instance.addListener(listener);
    addTearDown(
      () => LyricSelectionController.instance.removeListener(listener),
    );

    await provider.applyLyricCandidate('hash-a', _candidate('lyric-1'));
    await provider.restoreAutoLyric('hash-a');

    expect(LyricSelectionRepository().get('hash-a'), isNull);
    expect(provider.currentLyricCandidateKey, isNull);
    expect(bumps, 2);
  });

  test('不同歌曲的选择互不影响', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);

    await provider.applyLyricCandidate('hash-a', _candidate('lyric-a'));
    await provider.applyLyricCandidate('hash-b', _candidate('lyric-b'));

    expect(provider.lyricSelectionFor('hash-a')?.id, 'lyric-a');
    expect(provider.lyricSelectionFor('hash-b')?.id, 'lyric-b');
    expect(provider.currentLyricCandidateKey, _candidate('lyric-b').key);

    await provider.restoreAutoLyric('hash-a');
    expect(provider.lyricSelectionFor('hash-a'), isNull);
    expect(provider.lyricSelectionFor('hash-b')?.id, 'lyric-b');
  });

  test('空身份或不可用候选是 no-op，不写库也不广播', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);
    var bumps = 0;
    void listener() => bumps++;
    LyricSelectionController.instance.addListener(listener);
    addTearDown(
      () => LyricSelectionController.instance.removeListener(listener),
    );

    await provider.applyLyricCandidate('   ', _candidate('lyric-1'));
    await provider.applyLyricCandidate(
      'hash-a',
      LyricCandidate.fromJson({'id': 'no-key'}),
    );

    expect(bumps, 0);
    expect(provider.currentLyricCandidateKey, isNull);
    expect(await LyricSelectionRepository().getAll(), isEmpty);
  });
}