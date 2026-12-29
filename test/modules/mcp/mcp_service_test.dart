import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/data/models/song.dart';
import 'package:md3music/modules/mcp/mcp_ports.dart';
import 'package:md3music/modules/mcp/mcp_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 什么都不做的播放器端口实现：用于验证 service 自身的启停语义。
class _NoopPlayerControl implements McpPlayerControl {
  @override
  McpPlayerSnapshot snapshot() => McpPlayerSnapshot.empty();

  @override
  Future<void> resume() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> next() async {}

  @override
  Future<void> previous() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> playSong(Song song) async {}

  @override
  Future<void> enqueue(Song song) async {}

  @override
  Future<void> setLoopMode(String mode) async {}

  @override
  Future<void> setShuffle(bool enabled) async {}

  @override
  Future<void> playAt(int index) async {}

  @override
  Future<void> removeFromQueue(int index) async {}

  @override
  Future<void> reorderQueue(int from, int to) async {}

  @override
  Future<void> clearQueue() async {}

  @override
  Future<void> playOnlinePlaylist(List<Song> songs, int startIndex) async {}

  @override
  Future<String?> waitForEvent(McpWatchEvent event, Duration timeout) async =>
      null;

  @override
  List<Map<String, Object?>> queue({int limit = 20}) =>
      const <Map<String, Object?>>[];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认配置下不启动、不监听端口', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 令牌已迁移到 secure storage，测试需注入 mock 平台实现
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    final service = McpService(playerControl: _NoopPlayerControl());
    // 让构造函数里的异步 _autoStart 跑完
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.status, McpStatus.stopped);
    expect(service.port, 0);
    expect(service.isRunning, isFalse);
    expect(service.endpointUrl, isEmpty);
    // 未启用时也不应该有任何调用日志
    expect(service.log, isEmpty);
    await service.dispose();
  });

  test('显式启用后才监听端口', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings_mcp_enabled': true,
      'settings_mcp_port': 0, // 0 = 让系统分配，避免测试环境端口冲突
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    final service = McpService(playerControl: _NoopPlayerControl());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.status, McpStatus.running);
    expect(service.isRunning, isTrue);
    expect(service.port, greaterThan(0));
    expect(service.endpointUrl, contains('/mcp'));
    await service.dispose();
  });

  test('关停后端端口释放且回到 stopped', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings_mcp_enabled': true,
      'settings_mcp_port': 0,
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    final service = McpService(playerControl: _NoopPlayerControl());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.status, McpStatus.running);

    await service.stop();
    expect(service.status, McpStatus.stopped);
    expect(service.port, 0);
    expect(service.endpointUrl, isEmpty);
    await service.dispose();
  });

  test('update 关闭开关会停服', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'settings_mcp_enabled': true,
      'settings_mcp_port': 0,
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    final service = McpService(playerControl: _NoopPlayerControl());
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(service.isRunning, isTrue);

    final current = service.settings!;
    await service.update(current.copyWith(enabled: false));
    expect(service.status, McpStatus.stopped);
    expect(service.port, 0);
    await service.dispose();
  });

  /// MCP 调用结果系统通知：mock `md3music/mcp_notify` 通道，记录每次调用。
  late List<Map<String, Object?>> notifyCalls;

  Future<void> mockNotifyChannel() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    notifyCalls = <Map<String, Object?>>[];
    messenger.setMockMethodCallHandler(
      const MethodChannel('md3music/mcp_notify'),
      (MethodCall call) async {
        final record = <String, Object?>{'method': call.method};
        if (call.arguments != null) {
          record['args'] = Map<String, Object?>.from(call.arguments as Map);
        }
        notifyCalls.add(record);
        return true;
      },
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('md3music/mcp_notify'),
        null,
      ),
    );
  }

  test('默认开启：recordCall 后发系统通知，标题含工具名与成功', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await mockNotifyChannel();
    final service = McpService(playerControl: _NoopPlayerControl());
    await service.settingsReady;

    service.recordCall('md3_play_song', true);
    // 通知投递是异步平台通道往返，等它落地再断言。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final post = notifyCalls.lastWhere((c) => c['method'] == 'post');
    expect((post['args'] as Map)['title'], 'MD3Music · MCP 调用');
    expect((post['args'] as Map)['body'], contains('md3_play_song'));
    expect((post['args'] as Map)['body'], contains('成功'));
    await service.dispose();
  });

  test('权限未授权时走 requestPermission 且不发 post', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await mockNotifyChannel();
    // 覆盖为未授权：areEnabled 恒 false，requestPermission 也拿不到授权。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('md3music/mcp_notify'),
      (MethodCall call) async {
        notifyCalls.add(<String, Object?>{'method': call.method});
        return false;
      },
    );
    final service = McpService(playerControl: _NoopPlayerControl());
    await service.settingsReady;

    service.recordCall('md3_play_song', true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(notifyCalls.any((c) => c['method'] == 'requestPermission'), isTrue);
    expect(notifyCalls.any((c) => c['method'] == 'post'), isFalse);
    await service.dispose();
  });

  test('关闭开关后 recordCall 不再发系统通知', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await mockNotifyChannel();
    final service = McpService(playerControl: _NoopPlayerControl());
    await service.settingsReady;
    await service.update(service.settings!.copyWith(notifyOnCall: false));

    service.recordCall('md3_get_player_state', true);
    expect(notifyCalls, isEmpty);
    await service.dispose();
  });

  test('节流：5 秒内第二条调用不重复发通知', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await mockNotifyChannel();
    final service = McpService(playerControl: _NoopPlayerControl());
    await service.settingsReady;

    service.recordCall('md3_get_player_state', true);
    service.recordCall('md3_get_player_state', true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(notifyCalls.where((c) => c['method'] == 'post'), hasLength(1));
    await service.dispose();
  });

  test('失败通知正文含工具名与失败字样', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await mockNotifyChannel();
    final service = McpService(playerControl: _NoopPlayerControl());
    await service.settingsReady;

    service.recordCall('md3_play_song', false, '{"hash": "bad-hash"}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final post = notifyCalls.lastWhere((c) => c['method'] == 'post');
    final body = (post['args'] as Map)['body'] as String;
    expect(body, contains('md3_play_song'));
    expect(body, contains('失败'));
    expect(body, contains('bad-hash'));
    await service.dispose();
  });
}
