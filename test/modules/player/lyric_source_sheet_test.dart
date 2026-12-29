// 测试 harness 口径：必须导入 material_ui（而非 flutter/material.dart），
// 否则 MaterialApp 的 Material 类型与页面组件不匹配。
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/data/repositories/lyric_selection_repository.dart';
import 'package:md3music/data/repositories/song_match_repository.dart';
import 'package:md3music/modules/player/lyric_source_sheet.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_models.dart';
import 'package:md3music/services/kugou_api/lyric_candidate.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helpers/fake_secure_storage.dart';

Song _onlineSong() => const Song(
  id: 'hash-a',
  title: '晴天',
  artist: '周杰伦',
  album: '叶惠美',
  duration: Duration(seconds: 180),
  isOnline: true,
);

LyricCandidate _candidate({
  required String id,
  required String song,
  required int score,
  required int durationMs,
  String productFrom = '官方推荐歌词',
  int krctype = 1,
}) => LyricCandidate.fromJson({
  'id': id,
  'accesskey': 'key-$id',
  'song': song,
  'singer': '歌手$id',
  'score': score,
  'duration': durationMs,
  'product_from': productFrom,
  'krctype': krctype,
  'contenttype': 0,
});

/// 只重写歌词源相关能力的假 provider（不触网）。
class _FakeKugou extends KugouProvider {
  _FakeKugou() : super(registerDeviceOnStart: false);

  List<LyricCandidate> listCandidates = const [];
  List<LyricCandidate> autoCandidates = const [];
  bool throwOnSearch = false;
  final List<String> applied = [];
  final List<String> restored = [];
  final List<String> searchedMan = [];
  String? candidateKeyOverride;

  @override
  String? get currentLyricCandidateKey => candidateKeyOverride;

  @override
  Future<List<LyricCandidate>> searchLyricCandidatesFor(
    String identity, {
    String? hash,
    String? keywords,
    int? durationMs,
    String? albumAudioId,
    bool man = true,
    bool force = false,
  }) async {
    searchedMan.add(man ? 'yes' : 'no');
    if (throwOnSearch) throw StateError('offline');
    return man ? listCandidates : autoCandidates;
  }

  @override
  Future<KugouLyric?> previewLyricCandidate(LyricCandidate candidate) async {
    return KugouLyric(
      content: '',
      decodedContent: '[00:01.00]${candidate.id} 的歌词',
    );
  }

  @override
  Future<void> applyLyricCandidate(
    String identity,
    LyricCandidate candidate,
  ) async {
    applied.add(candidate.id);
    candidateKeyOverride = candidate.key;
  }

  @override
  Future<void> restoreAutoLyric(String identity) async {
    restored.add(identity);
    candidateKeyOverride = null;
  }
}

Widget _harness(KugouProvider provider, Song song) {
  // Provider 必须包在 MaterialApp 之上：弹层走根 Navigator，
  // 放在 MaterialApp 之下时弹层子树读不到 Provider。
  return ChangeNotifierProvider<KugouProvider>.value(
    value: provider,
    child: MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              onPressed: () => showLyricSourceSheet(ctx, song),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openSheet(WidgetTester tester, _FakeKugou kugou) async {
  await tester.pumpWidget(_harness(kugou, _onlineSong()));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const toastChannel = MethodChannel('PonnamKarthik/fluttertoast');
  final toasts = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    SongMatchRepository.debugResetForTest();
    LyricSelectionRepository.debugResetForTest();
    toasts.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(toastChannel, (call) async {
          toasts.add('${call.arguments}');
          return true;
        });
  });

  tearDown(() {
    uninstallFakeSecureStorage();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(toastChannel, null);
  });

  testWidgets('打开即拉候选：智能推荐排首位并默认选中，预览展示该版歌词', (tester) async {
    final kugou = _FakeKugou()
      ..listCandidates = [
        _candidate(id: 'version-a', song: '版本A', score: 60, durationMs: 205000),
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ]
      ..autoCandidates = [
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ];
    addTearDown(kugou.dispose);

    await _openSheet(tester, kugou);

    expect(find.text('选择歌词'), findsOneWidget);
    // 两次搜索：man=yes 拿列表、man=no 拿官方默认
    expect(kugou.searchedMan, ['yes', 'no']);
    // 智能推荐（version-b）排在最前
    final autoY = tester.getTopLeft(find.text('版本B - 歌手version-b')).dy;
    final otherY = tester.getTopLeft(find.text('版本A - 歌手version-a')).dy;
    expect(autoY, lessThan(otherY));
    expect(find.text('智能推荐'), findsOneWidget);
    // 时长差标签：205s 对 180s → +25 s
    expect(find.text('+25 s'), findsOneWidget);
    // 默认选中智能推荐，预览其正文
    expect(find.text('version-b 的歌词'), findsOneWidget);
  });

  testWidgets('点选其他候选后预览切换到该版本，并提示时长差异', (tester) async {
    final kugou = _FakeKugou()
      ..listCandidates = [
        _candidate(id: 'version-a', song: '版本A', score: 60, durationMs: 205000),
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ]
      ..autoCandidates = [
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ];
    addTearDown(kugou.dispose);

    await _openSheet(tester, kugou);
    expect(find.text('version-b 的歌词'), findsOneWidget);

    await tester.tap(find.text('版本A - 歌手version-a'));
    await tester.pumpAndSettle();

    expect(find.text('version-a 的歌词'), findsOneWidget);
    expect(find.text('这份歌词时长差异较大，可能不同步'), findsOneWidget);
  });

  testWidgets('点「应用」把选中候选交给 provider 并关闭面板', (tester) async {
    final kugou = _FakeKugou()
      ..listCandidates = [
        _candidate(id: 'version-a', song: '版本A', score: 60, durationMs: 180000),
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ]
      ..autoCandidates = [
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ];
    addTearDown(kugou.dispose);

    await _openSheet(tester, kugou);
    await tester.tap(find.text('版本A - 歌手version-a'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();

    expect(kugou.applied, ['version-a']);
    expect(find.text('选择歌词'), findsNothing);
    expect(toasts, isNotEmpty);
    // fluttertoast 内部还有 1s 计时器，推到它结束避免「Timer still pending」
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('已有手动选择时展示「恢复智能推荐」，点击即清选择', (tester) async {
    await LyricSelectionRepository().ensureLoaded();
    await LyricSelectionRepository().put(
      'hash-a',
      _candidate(id: 'version-a', song: '版本A', score: 60, durationMs: 180000),
    );
    final kugou = _FakeKugou()
      ..listCandidates = [
        _candidate(id: 'version-a', song: '版本A', score: 60, durationMs: 180000),
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ]
      ..autoCandidates = [
        _candidate(id: 'version-b', song: '版本B', score: 96, durationMs: 180000),
      ];
    addTearDown(kugou.dispose);

    await _openSheet(tester, kugou);
    expect(find.text('当前：手动选择的版本'), findsOneWidget);

    await tester.tap(find.text('恢复智能推荐'));
    await tester.pumpAndSettle();

    expect(kugou.restored, ['hash-a']);
    expect(find.text('选择歌词'), findsNothing);
    // 预置/清理选择都会挂 5s 防抖落盘计时器，测试内先落盘收掉
    await LyricSelectionRepository().flush();
    // 恢复智能推荐会弹 toast，其内部 1s 计时器也要推完
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('搜索失败时给出错误文案与重试入口', (tester) async {
    final kugou = _FakeKugou()..throwOnSearch = true;
    addTearDown(kugou.dispose);

    await _openSheet(tester, kugou);

    expect(find.text('歌词搜索失败，请重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}