import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:kupod_musicdisk/main.dart';
import 'package:kupod_musicdisk/core/services/desktop_lyric_service.dart';
import 'package:kupod_musicdisk/core/services/media_notification_service.dart';
import 'package:kupod_musicdisk/data/models/song.dart';
import 'package:kupod_musicdisk/providers/player_provider.dart';
import 'package:kupod_musicdisk/providers/kugou_provider.dart';
import 'package:kupod_musicdisk/providers/theme_provider.dart';
import 'package:kupod_musicdisk/services/kugou_api/kugou_models.dart';
import 'package:kupod_musicdisk/services/kugou_api/lyric_candidate.dart';
import 'package:kupod_musicdisk/services/kugou_api/lyric_lookup_result.dart';

class _Player extends ChangeNotifier implements PlayerProvider {
  @override
  Song? currentSong;
  bool _playing = false;
  @override
  Duration get position => const Duration(seconds: 2);
  @override
  Duration? get duration => const Duration(minutes: 3);
  @override
  bool get isPlaying => _playing;

  void setPlaying(bool value) {
    _playing = value;
    notifyListeners();
  }

  void setSong(Song? song, {bool? playing}) {
    currentSong = song;
    if (playing != null) _playing = playing;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Kugou extends ChangeNotifier implements KugouProvider {
  final requests = <String, Completer<LyricLookupResult>>{};
  @override
  Future<LyricLookupResult> getLyricResult(
    String hash, {
    String? songName,
    String fmt = 'lrc',
    String? localIdentity,
    bool forceRefresh = false,
    int? durationMs,
    String? albumAudioId,
    LyricCandidate? candidate,
    void Function(KugouLyric lyric)? onProgress,
  }) {
    return (requests[hash] = Completer<LyricLookupResult>()).future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Theme extends ChangeNotifier implements ThemeProvider {
  @override
  double get displayScale => 1;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Song _song(String id) => Song(
  id: id,
  title: id,
  artist: '歌手',
  album: '',
  duration: const Duration(minutes: 3),
  isOnline: true,
);
const _lyric = KugouLyric(content: '[00:00.00]第一句\n[00:20.00]第二句');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    DesktopLyricService.instance.cancelNativeSyncProbeForTesting();
  });

  Future<({_Player player, _Kugou kugou, List<MethodCall> calls})> setupApp(
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final calls = <MethodCall>[];
    const channel = MethodChannel('com.kupod.musicdisk/floating_lyric');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call);
      if (call.method == 'isScreenOn') return true;
      return null;
    });
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });
    final player = _Player();
    final kugou = _Kugou();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<PlayerProvider>.value(value: player),
          ChangeNotifierProvider<KugouProvider>.value(value: kugou),
          ChangeNotifierProvider<ThemeProvider>.value(value: _Theme()),
        ],
        child: MaterialApp(
          navigatorKey: appNavigatorKey,
          home: const SizedBox(),
        ),
      ),
    );
    return (player: player, kugou: kugou, calls: calls);
  }

  Future<void> cleanupService(WidgetTester tester) async {
    final service = DesktopLyricService.instance;
    await service.setLyricInfoEnabled(false);
    await service.setSuperLyricEnabled(false);
    await service.setBluetoothLyricEnabled(false);
    await service.setLockScreenLyricEnabled(false);
    await tester.pump();
  }

  testWidgets('仅 LyricInfo 开启不启动逐行 ticker；逐行通道才按屏态启停', (tester) async {
    final app = await setupApp(tester);
    final service = DesktopLyricService.instance;
    service.registerNativeCallbacks();
    try {
      await service.setLyricInfoEnabled(true);
      await tester.pump();
      expect(service.lyricInfoEnabled, isTrue);
      expect(
        service.isLineTickerActiveForTesting,
        isFalse,
        reason: '整首级 LyricInfo 事件驱动，不应拉起 250ms/1s ticker（P0-1）',
      );

      app.player.setSong(_song('A'));
      await tester.pump();
      expect(
        service.isLineTickerActiveForTesting,
        isFalse,
        reason: '切歌事件不应顺带拉起 ticker',
      );

      // 开逐行级通道（蓝牙歌词）→ ticker 才启动；熄屏停表、亮屏恢复。
      await service.setBluetoothLyricEnabled(true);
      await tester.pump();
      expect(service.isLineTickerActiveForTesting, isTrue);
      expect(service.lineTickerIntervalMsForTesting, 1000);

      MediaNotificationService.onScreenStateChanged?.call(false);
      await tester.pump();
      expect(service.isScreenOnForTesting, isFalse);
      expect(
        service.isLineTickerActiveForTesting,
        isFalse,
        reason: '熄屏且未开锁屏/CarWith 时 ticker 必须真的停表',
      );

      MediaNotificationService.onScreenStateChanged?.call(true);
      await tester.pump();
      expect(service.isScreenOnForTesting, isTrue);
      expect(
        service.isLineTickerActiveForTesting,
        isTrue,
        reason: '亮屏恢复逐行 ticker',
      );
    } finally {
      await cleanupService(tester);
    }
  });

  testWidgets('无 ticker 时切歌事件驱动取词并推送 LyricInfo', (tester) async {
    final app = await setupApp(tester);
    final service = DesktopLyricService.instance;
    service.registerNativeCallbacks();
    try {
      await service.setLyricInfoEnabled(true);
      await tester.pump();
      expect(service.isLineTickerActiveForTesting, isFalse);

      // 切歌 A：仅靠 PlayerProvider 通知触发取词（没有任何 ticker 拍）
      app.player.setSong(_song('A'), playing: true);
      await tester.pump();
      expect(app.kugou.requests.containsKey('A'), isTrue);
      expect(service.isLineTickerActiveForTesting, isFalse);

      app.kugou.requests['A']!.complete(const LyricLookupResult.found(_lyric));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final infoCallsA = app.calls
          .where((c) => c.method == 'updateLyricInfo')
          .toList();
      expect(infoCallsA, isNotEmpty, reason: '歌词就绪事件应直接驱动 LyricInfo 推送');
      expect(infoCallsA.last.arguments['songId'], 'A');
      expect((infoCallsA.last.arguments['lyricInfo'] as String), isNotEmpty);

      // 切歌 B：无需 ticker，同样由切歌边沿触发取词并推送
      app.player.setSong(_song('B'));
      await tester.pump();
      expect(app.kugou.requests.containsKey('B'), isTrue);
      expect(service.isLineTickerActiveForTesting, isFalse);

      app.kugou.requests['B']!.complete(const LyricLookupResult.found(_lyric));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final infoCallsB = app.calls
          .where((c) => c.method == 'updateLyricInfo')
          .toList();
      expect(infoCallsB.last.arguments['songId'], 'B');
      expect(service.isLineTickerActiveForTesting, isFalse);
    } finally {
      await cleanupService(tester);
    }
  });

  test('原生窗口巡检周期：启用停表 / 冷却与播放 5s / 空闲 30s、60s', () {
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: true,
        playing: true,
        screenOn: true,
        inCooldown: false,
        appForeground: true,
      ),
      isNull,
    );
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: false,
        playing: false,
        screenOn: false,
        inCooldown: false,
        appForeground: true,
      ),
      isNull,
    );
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: false,
        playing: true,
        screenOn: false,
        inCooldown: false,
        appForeground: false,
      ),
      5,
    );
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: false,
        playing: false,
        screenOn: true,
        inCooldown: true,
        appForeground: false,
      ),
      5,
    );
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: false,
        playing: false,
        screenOn: true,
        inCooldown: false,
        appForeground: true,
      ),
      30,
    );
    expect(
      nativeSyncProbeIntervalSeconds(
        enabled: false,
        playing: false,
        screenOn: true,
        inCooldown: false,
        appForeground: false,
      ),
      60,
    );
  });
}
