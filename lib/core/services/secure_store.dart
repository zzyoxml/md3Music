import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// 敏感键值存储（token / 密码 / MCP token 等）。
///
/// - Android / iOS / Windows：原样委托 `flutter_secure_storage`（Keystore / DPAPI）。
/// - Linux 移植：`flutter_secure_storage_linux` 依赖 libsecret 的 Secret Service，
///   在无 keyring 守护进程的会话里会由原生层抛出未捕获的 `LibsecretError` 直接
///   终止进程。因此 Linux 改为应用支持目录下权限 0600 的 JSON 文件（仅当前用户
///   可读），避免启动即崩溃；它不是系统级加密保险箱，安全性低于 keystore。
class SecureStore {
  SecureStore._();

  static final SecureStore instance = SecureStore._();

  static const FlutterSecureStorage _impl = FlutterSecureStorage();
  static const String _fileName = 'secure_store.json';

  static bool get _useLinuxFileStore => !kIsWeb && Platform.isLinux;

  static Map<String, String>? _cache;
  static Future<void> _writeChain = Future<void>.value();

  Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$_fileName');
  }

  Future<Map<String, String>> _load() async {
    final cached = _cache;
    if (cached != null) return cached;
    final map = <String, String>{};
    try {
      final file = await _file();
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            if (entry.value is String) {
              map[entry.key.toString()] = entry.value as String;
            }
          }
        }
      }
    } catch (_) {
      // 损坏或不可读时按空表处理（等价于首次使用）。
    }
    _cache = map;
    return map;
  }

  Future<void> _persist(Map<String, String> map) {
    final payload = jsonEncode(map);
    final next = _writeChain.then((_) async {
      try {
        final file = await _file();
        await file.parent.create(recursive: true);
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(payload, flush: true);
        await tmp.rename(file.path);
        if (!kIsWeb && Platform.isLinux) {
          // 仅当前用户可读写；失败不影响存储本身。
          await Process.run('chmod', ['600', file.path]).catchError(
            (_) => ProcessResult(0, 1, '', ''),
          );
        }
      } catch (error) {
        debugPrint('[SecureStore] persist failed: $error');
      }
    });
    _writeChain = next.catchError((_) {});
    return next;
  }

  Future<String?> read({required String key}) async {
    if (!_useLinuxFileStore) return _impl.read(key: key);
    final map = await _load();
    return map[key];
  }

  Future<void> write({required String key, required String value}) async {
    if (!_useLinuxFileStore) {
      await _impl.write(key: key, value: value);
      return;
    }
    final map = await _load();
    map[key] = value;
    await _persist(map);
  }

  Future<void> delete({required String key}) async {
    if (!_useLinuxFileStore) {
      await _impl.delete(key: key);
      return;
    }
    final map = await _load();
    if (map.remove(key) != null) await _persist(map);
  }
}