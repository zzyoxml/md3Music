import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/providers/kugou_provider.dart';
import 'package:md3music/services/kugou_api/kugou_api_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/fake_secure_storage.dart';

/// 手机验证码登录：上游响应里 `data` 可能是字符串（不是对象）。
///
/// 旧代码 `final data = res?['data'] as Map?;` 会抛
/// "type 'String' is not a subtype of type 'Map<dynamic, dynamic>?' in type cast"，
/// 被 catch 后只剩 "登录失败: ..."，真正的 error_msg 被吞掉。
class _PhoneLoginErrorAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/login/cellphone')) {
      return ResponseBody.fromString(
        jsonEncode({
          'status': 0,
          'error_code': 20017,
          'error_msg': '验证码错误',
          'data': '',
        }),
        502,
        headers: const {
          Headers.contentTypeHeader: [Headers.jsonContentType],
        },
      );
    }
    return ResponseBody.fromString(
      jsonEncode({'status': 0, 'error_msg': 'unexpected request'}),
      404,
      headers: const {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpClientAdapter originalAdapter;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    installFakeSecureStorage();
    final client = KugouApiClient();
    final generation = KugouApiClient.markServerStarting();
    KugouApiClient.markServerReady(generation);
    originalAdapter = client.dio.httpClientAdapter;
    client.dio.httpClientAdapter = _PhoneLoginErrorAdapter();
  });

  tearDown(() {
    KugouApiClient().dio.httpClientAdapter = originalAdapter;
    uninstallFakeSecureStorage();
  });

  test('data 为字符串时返回 failed，并显示 error_msg 而不是类型转换异常', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);

    final result = await provider.loginByPhone('13800000000', '123456');

    expect(result.status, PhoneLoginStatus.failed);
    expect(provider.error, '验证码错误');
  });

  test('选账号后的二次登录同样不因 data 为字符串而抛异常', () async {
    final provider = KugouProvider(registerDeviceOnStart: false);
    addTearDown(provider.dispose);

    final ok = await provider.loginByPhoneWithAccount(
      '13800000000',
      '123456',
      '71001',
    );

    expect(ok, isFalse);
    expect(provider.error, '验证码错误');
  });
}
