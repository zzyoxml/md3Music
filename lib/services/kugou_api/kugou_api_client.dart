import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/models/dy_cover_models.dart';
import '../../data/models/kugou_account.dart';
import '../../data/models/mv_models.dart';
import '../../data/models/song.dart';
import 'kugou_endpoints.dart';
import 'kugou_models.dart';
import 'lyric_candidate.dart';
import 'lyric_lookup_result.dart';
import 'comment_send_result.dart';
import 'favorite_list_paging.dart';
import 'playlist_track_order.dart' as track_order;
import '../local_server_lifecycle.dart';

/// 一次广告领取（/youth/vip → /youth/v1/ad/play_report）的判定结果。
enum AdClaimOutcome {
  /// 领取成功（status == 1），可继续下一轮
  success,

  /// 今日次数已用光（error_code == 30002），正常停止
  quotaDone,

  /// 领取失败（其他错误码或响应为空），停止并上报
  failure,
}

enum _LyricApiFailure { transient, invalidData }

/// 一次歌词匹配的查询条件。
///
/// 惰性翻译回退要用**同一套条件**再查一次候选列表（hash 优先、歌曲名兜底），
/// 抽成记录类型避免到处传一串可选参数。
typedef LyricLookupSeed =
    ({String hash, String songName, int? durationMs, String? albumAudioId});

/// 播放URL请求失败在本地API边界上的可恢复分类。
enum PlaybackUrlLocalFailure { serverBusy, serverUnavailable }

class _LyricFailureTracker {
  bool sawTransient = false;
  bool sawInvalidData = false;

  void record(_LyricApiFailure failure) {
    if (failure == _LyricApiFailure.transient) {
      sawTransient = true;
    } else {
      sawInvalidData = true;
    }
  }

  LyricLookupResult noMatchResult() {
    return LyricLookupResult.noMatch(
      sawTransientFailure: sawTransient,
      sawInvalidData: sawInvalidData,
    );
  }
}

class KugouApiClient {
  static final KugouApiClient _instance = KugouApiClient._internal();

  factory KugouApiClient() => _instance;

  KugouApiClient._internal() {
    _dio = Dio(
      BaseOptions(
        baseUrl: KugouEndpoints.baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {'Accept': 'application/json'},
        extra: {'withCredentials': true},
      ),
    );

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: _onRequest,
        onResponse: (response, handler) {
          // dio 拿到了响应（无论 statusCode），视为服务端可达
          networkReachable.value = true;
          handler.next(response);
        },
        onError: (e, handler) {
          // 只有连接类错误才算"服务端不可达"；
          // 4xx/5xx 业务错误（如未登录）仍然代表网络可达
          if (_isConnectionError(e)) {
            networkReachable.value = false;
            if (_isLocalApiUri(e.requestOptions.uri)) {
              KugouApiClient.onLocalServerUnavailable?.call();
            }
          }
          handler.next(e);
        },
      ),
    );

    _initFromStorage();
  }

  /// 全局网络可达性状态。任意 dio 请求成功 → true；连接类错误 → false。
  /// 业务错误（4xx/5xx）不影响此值。
  /// FavoritesPage 等页面用它实时反映 banner 显示。
  static final ValueNotifier<bool> networkReachable = ValueNotifier(true);

  /// Local API transport failures notify the lifecycle owner for background recovery.
  static void Function()? onLocalServerUnavailable;

  static bool _isConnectionError(DioException e) {
    return e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.receiveTimeout;
  }

  late final Dio _dio;

  /// 暴露 Dio 实例供外部使用（如封面资源下载）。
  Dio get dio => _dio;

  String? _token;
  String? _userid;
  String? _vipToken;
  String? _dfid;
  bool _isInitialized = false;
  Completer<void>? _initCompleter;

  // ==================== 多账号管理 ====================
  /// 账号列表持久化键：JSON 序列化的 [KugouAccount] 数组。
  static const String _kAccountsKey = 'kugou_accounts';

  /// 等待 `_initFromStorage` 完成。
  ///
  /// `_initFromStorage` 在构造函数中异步启动（fire-and-forget），其旧版兼容
  /// 分支会重写内存 `_token`/`_userid`。若在初始化完成前调用登录/切换等方法，
  /// 会被随后完成的初始化覆盖。此处统一等待初始化完成后再操作，消除竞态。
  Future<void> _ensureInitialized() async {
    if (!_isInitialized) {
      await _initCompleter?.future;
    }
  }

  /// 已保存的账号摘要列表（按最近登录时间倒序）。
  final List<KugouAccount> _accounts = [];

  /// 只读暴露账号列表（调用方不得直接修改）。
  List<KugouAccount> get savedAccounts => List.unmodifiable(_accounts);

  /// 最近登录时间倒序排序后的账号列表（供 UI 展示与自动切换）。
  List<KugouAccount> get sortedAccounts {
    final list = List<KugouAccount>.of(_accounts)
      ..sort((a, b) => b.loginTime.compareTo(a.loginTime));
    return list;
  }

  /// 服务状态与等待者按启动代次隔离，避免一次性Completer在重启后残留ready。
  static final LocalServerLifecycle _serverLifecycle = LocalServerLifecycle();

  static int markServerStarting() => _serverLifecycle.beginStart();

  static void markServerReady([int? generation]) =>
      _serverLifecycle.markReady(generation ?? _serverLifecycle.generation);

  static void markServerStartFailed([int? generation]) =>
      _serverLifecycle.markFailed(
        generation ?? _serverLifecycle.generation,
      );

  static int markServerStopping() => _serverLifecycle.beginStop();

  static void markServerStopped(int generation) =>
      _serverLifecycle.markStopped(generation);

  static LocalServerState get localServerState => _serverLifecycle.state;
  static int get localServerGeneration => _serverLifecycle.generation;

  void _onRequest(
    RequestOptions options,
    RequestInterceptorHandler handler,
  ) async {
    if (!_isInitialized) {
      await _initCompleter?.future;
    }

    // 启动失败/停止/ready超时均快速拒绝，不把请求放到旧端口或默认端口。
    final readiness = _serverLifecycle.waitUntilCurrentReady(
      timeout: const Duration(seconds: 8),
    );
    final cancelToken = options.cancelToken;
    final ready = cancelToken == null
        ? await readiness
        : await Future.any<bool>([
            readiness,
            cancelToken.whenCancel.then((_) => false),
          ]);
    if (cancelToken?.isCancelled ?? false) {
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.cancel,
          message: '请求在等待本地服务就绪时已取消',
        ),
      );
      return;
    }
    if (!ready) {
      handler.reject(
        DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: '本地音乐服务尚未就绪',
        ),
      );
      return;
    }

    // 登录等全部请求统一走本地 API 服务器（Rust），不再依赖第三方云端
    options.baseUrl = KugouEndpoints.baseUrl;

    // 关键修复：每次请求前验证用户身份
    // /images 接口不需要登录态，带 token 会导致上游返回不同响应（缺少 imgs 字段）
    final skipAuth = options.path.contains('/images');
    if (_token != null && _userid != null && !skipAuth) {
      // 把 vip_token 一并写入 Authorization，服务端的 cookieToJson
      // 会按 ; 切成 cookie 对象，song_url_new 等模块可直接读取。
      final authParts = <String>['token=$_token', 'userid=$_userid'];
      if (_vipToken != null && _vipToken!.isNotEmpty) {
        authParts.add('vip_token=$_vipToken');
      }
      options.headers['Authorization'] = authParts.join(';');

      // 已认证的请求绕过 Rust apicache：其缓存 key 不含 token，
      // 切账号后用户态接口会命中旧账号缓存（昵称/头像/VIP/歌单等串号）。
      options.headers['x-apicache-bypass'] = '1';
      options.headers['Cache-Control'] = 'no-cache';
    } else {
      // 未登录或 /images 路径，清除 Authorization 头
      options.headers.remove('Authorization');
    }

    // /images 也不注入 dfid（避免上游按 dfid 返回不同响应）
    if (_dfid != null && !skipAuth) {
      options.queryParameters['dfid'] = _dfid;
    }

    // 调用方通过 options.extra['noCache'] = true 标记需要绕过 server_android 的 apicache。
    // server_android 的 apicache 中间件认 x-apicache-bypass / x-apicache-force-fetch 头
    // （util/apicache.js L596-597）。这样"我的收藏"新增/取消后下拉刷新能立刻拿到新数据，
    // 不必等 2 分钟过期。
    //
    // 有状态端点兜底：/newsong/recommend（批次流，语义在 body 的 since_id/session/history）
    // 与 /youth/playhistory/upload（写操作，语义在 body 的播放记录）在 Rust 侧已有 apicache
    // 旁路，但 Dart 侧也不允许任何调用方把它们缓存下来（缓存必丢上报/永远同一批），
    // 因此即使 extra['noCache'] 未置真也强制 bypass，且不依赖未来新增的共享缓存层。
    final extra = options.extra;
    final statefulNoCache =
        options.path == KugouEndpoints.newsongRecommend ||
        options.path == KugouEndpoints.youthPlayhistoryUpload;
    if (extra['noCache'] == true || statefulNoCache) {
      options.headers['x-apicache-bypass'] = '1';
      options.headers['Cache-Control'] = 'no-cache';
      // 同时给查询参数加 t= 戳，避免部分路径在 cache 命中时跳过参数比对
      if (options.queryParameters['t'] == null) {
        options.queryParameters['t'] = DateTime.now().millisecondsSinceEpoch;
      }
    } else {
      options.headers.remove('x-apicache-bypass');
      options.headers.remove('Cache-Control');
    }

    handler.next(options);
  }

  /// 服务器随机端口就绪后更新 baseUrl。不清登录态、不重新注册设备。
  void updateBaseUrl(String url) {
    final cleanUrl = url.replaceAll(RegExp(r'/+$'), '');
    KugouEndpoints.baseUrl = cleanUrl;
    _dio.options.baseUrl = cleanUrl;
  }

  void setBaseUrl(String url) {
    updateBaseUrl(url);
    _dfid = null;
    registerDevice();
  }

  Future<Map<String, dynamic>?> _get(
    String path, {
    Map<String, dynamic>? queryParameters,
    bool noCache = false,
    CancelToken? cancelToken,
    void Function(_LyricApiFailure failure)? onLyricFailure,
    void Function(PlaybackUrlLocalFailure failure)? onPlaybackLocalFailure,
  }) async {
    try {
      final response = await _dio.get(
        path,
        queryParameters: queryParameters,
        options: Options(extra: {'noCache': noCache}),
        cancelToken: cancelToken,
      );
      if (response.statusCode == 200) {
        if (response.data is Map<String, dynamic>) {
          return response.data as Map<String, dynamic>;
        }
        onLyricFailure?.call(_LyricApiFailure.invalidData);
      } else {
        onLyricFailure?.call(_lyricHttpFailure(response.statusCode));
        final localFailure = _playbackLocalFailure(
          response.statusCode,
          response.data,
        );
        if (localFailure != null) onPlaybackLocalFailure?.call(localFailure);
      }
      debugPrint(
        '[API _get] Non-200 or non-map: path=$path status=${response.statusCode} data=${response.data}',
      );
      return null;
    } on DioException catch (e) {
      final response = e.response;
      if (response != null) {
        if (response.statusCode == 200 &&
            response.data is! Map<String, dynamic>) {
          onLyricFailure?.call(_LyricApiFailure.invalidData);
        } else {
          onLyricFailure?.call(_lyricHttpFailure(response.statusCode));
        }
        final localFailure = _playbackLocalFailure(
          response.statusCode,
          response.data,
        );
        if (localFailure != null) onPlaybackLocalFailure?.call(localFailure);
      } else if (e.type != DioExceptionType.cancel &&
          cancelToken?.isCancelled != true &&
          _isLocalApiUri(e.requestOptions.uri)) {
        onPlaybackLocalFailure?.call(PlaybackUrlLocalFailure.serverUnavailable);
        onLyricFailure?.call(_LyricApiFailure.transient);
      } else {
        onLyricFailure?.call(_LyricApiFailure.transient);
      }
      debugPrint(
        '[API _get] DioException: url=${e.requestOptions.uri} err=${e.type} response=${e.response?.statusCode} ${e.response?.data}',
      );
      return null;
    } catch (e) {
      onLyricFailure?.call(_LyricApiFailure.invalidData);
      debugPrint('[API _get] Error: $e');
      return null;
    }
  }

  PlaybackUrlLocalFailure? _playbackLocalFailure(
    int? statusCode,
    dynamic responseData,
  ) {
    if (statusCode != 503 || responseData is! Map) return null;
    if (responseData['error'] == 'local_server_busy' &&
        responseData['retryable'] == true) {
      return PlaybackUrlLocalFailure.serverBusy;
    }
    return null;
  }

  bool _isLocalApiUri(Uri uri) =>
      uri.host == '127.0.0.1' || uri.host == 'localhost' || uri.host == '::1';

  _LyricApiFailure _lyricHttpFailure(int? statusCode) {
    if (statusCode == null ||
        statusCode >= 500 ||
        statusCode == 408 ||
        statusCode == 429) {
      return _LyricApiFailure.transient;
    }
    return _LyricApiFailure.invalidData;
  }

  /// 允许非 200 状态码的 GET（用于登录等场景：Rust 服务端把上游业务错误
  /// 如"手机号多账号"（error_code=34175）包装成 HTTP 502，但 body 里带
  /// `data.info_list` 账号列表，需读取而非丢弃）。
  Future<Map<String, dynamic>?> _getAllowNonOk(
    String path, {
    Map<String, dynamic>? queryParameters,
    bool noCache = false,
  }) async {
    try {
      final response = await _dio.get(
        path,
        queryParameters: queryParameters,
        options: Options(
          extra: {'noCache': noCache},
          validateStatus: (_) => true,
        ),
      );
      if (response.data is Map<String, dynamic>) {
        return response.data as Map<String, dynamic>;
      }
      return null;
    } on DioException catch (e) {
      // 连接类错误无响应体 → null；有响应体则返回（如 502 业务包装）
      final body = e.response?.data;
      if (body is Map<String, dynamic>) {
        return body;
      }
      debugPrint(
        '[API _getAllowNonOk] DioException: ${e.type} ${e.message} response=${e.response?.statusCode}',
      );
      return null;
    } catch (e) {
      debugPrint('[API _getAllowNonOk] Error: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> _post(
    String path, {
    Map<String, dynamic>? data,
    Map<String, dynamic>? queryParameters,
    bool noCache = false,
  }) async {
    try {
      final response = await _dio.post(
        path,
        data: data,
        queryParameters: queryParameters,
        options: Options(extra: {'noCache': noCache}),
      );
      if (response.statusCode == 200) {
        if (response.data is Map<String, dynamic>) {
          return response.data as Map<String, dynamic>;
        }
      }
      debugPrint(
        '[API _post] Non-200 or non-map: status=${response.statusCode} data=${response.data}',
      );
      return null;
    } on DioException catch (e) {
      debugPrint(
        '[API _post] DioException: ${e.type} ${e.message} response=${e.response?.statusCode} ${e.response?.data}',
      );
      // 酷狗服务器在 4xx/5xx 响应体中通常仍返回 JSON（含 error_code），
      // 保留这些信息供调用方判断业务错误
      if (e.response?.data is Map<String, dynamic>) {
        return e.response?.data as Map<String, dynamic>;
      }
      return null;
    } catch (e) {
      debugPrint('[API _post] Error: $e');
      return null;
    }
  }

  /// 用户数据类请求的自动重试包装（收藏/云盘/签到等首屏数据）。
  ///
  /// 弱网或低端设备上首屏请求偶发"无响应"（_get/_post 吞异常后返回 null，
  /// 无任何业务错误体），页面层只能显示空态或"加载失败"。此包装对返回 null
  /// 的请求自动重试，最多 3 次尝试、间隔 800ms；有响应体的业务失败
  /// （如未登录、风控）不重试，直接透传给调用方判定。
  ///
  /// 每次重试都写 debugPrint 入诊断日志（DiagnosticLogger 重定向
  /// debugPrint 自动入库），弱设备上的间歇性失败可在诊断包中定位。
  Future<Map<String, dynamic>?> _userDataWithRetry(
    String tag,
    Future<Map<String, dynamic>?> Function() request,
  ) async {
    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final result = await request();
      if (result != null) return result;
      debugPrint(
        '[KugouApi] $tag 第 $attempt 次请求无响应'
        '${attempt < maxAttempts ? '，800ms 后自动重试' : '，已放弃'}',
      );
      if (attempt < maxAttempts) {
        await Future<void>.delayed(const Duration(milliseconds: 800));
      }
    }
    return null;
  }

  /// 发送二进制 POST 请求（用于听歌识曲等接口）
  /// 使用 http 包直接发送，避免 Dio 把 Uint8List JSON 序列化成数组
  Future<Map<String, dynamic>?> _postBinary(
    String path, {
    required Uint8List body,
    Map<String, dynamic>? queryParameters,
  }) async {
    try {
      // 构建 URL
      var url = '${KugouEndpoints.baseUrl}$path';
      if (queryParameters != null && queryParameters.isNotEmpty) {
        final qs = queryParameters.entries
            .map(
              (e) =>
                  '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value.toString())}',
            )
            .join('&');
        url = '$url?$qs';
      }
      final headers = <String, String>{
        'Content-Type': 'application/octet-stream',
        // 二进制 POST 一律绕过本地 apicache：缓存键只含 URL query（不含 body），
        // 云盘上传等同参数不同文件的请求 120s 内会串台返回旧结果。
        'x-apicache-bypass': '1',
      };
      // 添加认证信息（与 Dio 请求一致）
      if (_token != null && _userid != null) {
        final cookieParts = <String>['token=$_token', 'userid=$_userid'];
        if (_dfid != null) cookieParts.add('dfid=$_dfid');
        headers['cookie'] = cookieParts.join(';');
        headers['Authorization'] = cookieParts.join(';');
      }
      final response = await http
          .post(Uri.parse(url), headers: headers, body: body)
          // 上传大文件（云盘上传）耗时可长达数分钟，加超时兜底，
          // 避免服务器异常时前端永久挂起（批量上传卡在某一首）。
          .timeout(const Duration(minutes: 5));
      // 酷狗指纹接口在"未匹配"时返回 502 + JSON body（含 error_code），
      // 需要解析 body 以区分"未识别"和"真正的服务错误"
      try {
        final json = jsonDecode(response.body);
        if (json is Map<String, dynamic>) {
          return json;
        }
      } catch (_) {}
      debugPrint(
        '[API _postBinary] Non-JSON body: status=${response.statusCode} body=${response.body.substring(0, response.body.length.clamp(0, 200))}',
      );
      return null;
    } catch (e) {
      debugPrint('[API _postBinary] Error: $e');
      return null;
    }
  }

  Future<void> _initFromStorage() async {
    _initCompleter = Completer<void>();
    try {
      final prefs = await SharedPreferences.getInstance();
      // 敏感凭证（token/vip_token）从加密存储（Android Keystore）读取
      const secure = FlutterSecureStorage();

      // 读取已保存的账号列表（多账号）
      _accounts
        ..clear()
        ..addAll(KugouAccount.decodeList(prefs.getString(_kAccountsKey)));

      // 先读取当前登录的用户ID
      final currentUserid = prefs.getString('kugou_current_userid');

      if (currentUserid != null && currentUserid.isNotEmpty) {
        final userIdKey = 'kugou_userid_$currentUserid';

        // token/vip_token 从加密存储读取；userid 仍用 prefs（非机密、用于定位账号）
        _token = await secure.read(key: 'kugou_token_$currentUserid');
        _userid = prefs.getString(userIdKey);
        _vipToken = await secure.read(key: 'kugou_vip_token_$currentUserid');

        // 兼容旧版本明文存储：加密存储无值但存在明文 token → 迁移并删除明文
        final legacyToken = prefs.getString('kugou_token_$currentUserid');
        if (_token == null && legacyToken != null) {
          _token = legacyToken;
          await secure.write(
            key: 'kugou_token_$currentUserid',
            value: legacyToken,
          );
          await prefs.remove('kugou_token_$currentUserid');
        }
        final legacyVip = prefs.getString('kugou_vip_token_$currentUserid');
        if (_vipToken == null && legacyVip != null) {
          _vipToken = legacyVip;
          await secure.write(
            key: 'kugou_vip_token_$currentUserid',
            value: legacyVip,
          );
          await prefs.remove('kugou_vip_token_$currentUserid');
        }

        if (_token != null && _userid != null) {
          // 登录状态恢复成功
        } else {
          // 凭证不完整，清除残留状态
          _token = null;
          _userid = null;
          _vipToken = null;
        }
      } else {
        // 兼容旧版本：读取全局明文键，并迁移到按 userid 隔离的加密存储
        _token = prefs.getString('kugou_token');
        _userid = prefs.getString('kugou_userid');
        _vipToken = prefs.getString('kugou_vip_token');

        if (_token != null && _userid != null && _userid!.isNotEmpty) {
          final uid = _userid!;
          await secure.write(key: 'kugou_token_$uid', value: _token!);
          if (_vipToken != null && _vipToken!.isNotEmpty) {
            await secure.write(key: 'kugou_vip_token_$uid', value: _vipToken!);
          }
          await prefs.setString('kugou_userid_$uid', uid);
          await prefs.setString('kugou_current_userid', uid);
          // 删除全局明文凭证（保留 kugou_dfid，非机密且下方还需读取）
          await prefs.remove('kugou_token');
          await prefs.remove('kugou_userid');
          await prefs.remove('kugou_vip_token');
        }

        // 旧版本迁移：全局凭证存在且账号列表为空时，播种一个账号条目，
        // 保证老用户升级后账号出现在「账号管理」列表（昵称/头像留空，
        // 待 _autoConnect 拉取用户信息后回填）。
        if (_token != null &&
            _userid != null &&
            _userid!.isNotEmpty &&
            _accounts.isEmpty) {
          _accounts.add(
            KugouAccount(
              userid: _userid!,
              loginTime: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            ),
          );
          await prefs.setString(
            _kAccountsKey,
            KugouAccount.encodeList(_accounts),
          );
        }
      }

      _dfid = prefs.getString('kugou_dfid');
    } catch (e) {
      debugPrint('❌ [Auth] 从存储初始化失败: $e');
    } finally {
      _isInitialized = true;
      _initCompleter?.complete();
    }
  }

  Future<void> setLoginCookies(
    String token,
    String userid, {
    String? vipToken,
  }) async {
    // 多账号：登录新账号时**不再**清除其他账号的凭证，
    // 只把该账号写入按 userid 隔离的键，并维护账号列表与当前账号。

    // 等待 _initFromStorage 完成，避免其旧版分支覆盖本方法刚写入的内存凭证
    await _ensureInitialized();

    try {
      final prefs = await SharedPreferences.getInstance();
      // 敏感凭证（token/vip_token）写入加密存储（Keystore），
      // userid/账号列表等非机密数据仍用 prefs（用于定位与展示）
      const secure = FlutterSecureStorage();

      // 仅清除旧版本全局键（一次性迁移清理，不碰其他账号的按用户键）
      await prefs.remove('kugou_token');
      await prefs.remove('kugou_userid');
      await prefs.remove('kugou_vip_token');
      await prefs.remove('kugou_dfid');

      // 使用带用户ID的键名存储（防止多用户冲突）
      final userIdKey = 'kugou_userid_$userid';
      final currentUserKey = 'kugou_current_userid';

      // token / vip_token → 加密存储；vipToken 为空时清除旧值
      await secure.write(key: 'kugou_token_$userid', value: token);
      if (vipToken != null && vipToken.isNotEmpty) {
        await secure.write(key: 'kugou_vip_token_$userid', value: vipToken);
      } else {
        await secure.delete(key: 'kugou_vip_token_$userid');
      }
      // 清除该账号历史明文 token（旧版本迁移遗留）
      await prefs.remove('kugou_token_$userid');
      await prefs.remove('kugou_vip_token_$userid');

      await prefs.setString(userIdKey, userid);

      // 记录当前登录的用户ID
      await prefs.setString(currentUserKey, userid);

      // 维护账号列表：已存在则更新登录时间并清除过期标记，否则新增条目
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final idx = _accounts.indexWhere((a) => a.userid == userid);
      if (idx >= 0) {
        _accounts[idx] = _accounts[idx].copyWith(
          loginTime: now,
          expired: false,
        );
      } else {
        _accounts.add(KugouAccount(userid: userid, loginTime: now));
      }
      await prefs.setString(_kAccountsKey, KugouAccount.encodeList(_accounts));
      // 持久化成功才公布登录状态，避免本次成功、重启却丢失凭证。
      _token = token;
      _userid = userid;
      _vipToken = vipToken;
    } catch (e) {
      debugPrint('❌ [Auth] 保存登录状态失败: $e');
      throw StateError('登录凭证保存失败，请重试');
    }
  }

  /// 切换到指定账号（读取其按 userid 隔离的凭证写入内存 + 更新当前账号）。
  /// 返回是否切换成功（凭证不完整时返回 false）。
  Future<bool> switchToUser(String userid) async {
    await _ensureInitialized();
    try {
      final prefs = await SharedPreferences.getInstance();
      // 凭证从加密存储读取
      const secure = FlutterSecureStorage();
      final userIdKey = 'kugou_userid_$userid';

      final token = await secure.read(key: 'kugou_token_$userid');
      final uid = prefs.getString(userIdKey);
      if (token == null || uid == null || uid.isEmpty) return false;

      _token = token;
      _userid = uid;
      _vipToken = await secure.read(key: 'kugou_vip_token_$userid');

      await prefs.setString('kugou_current_userid', uid);
      return true;
    } catch (e) {
      debugPrint('❌ [Auth] 切换账号失败: $e');
      return false;
    }
  }

  /// 标记账号登录态已过期（切换时校验 token 失败）。
  /// 过期账号在账号管理列表显示「登录已过期」，重新登录成功后由
  /// [setLoginCookies] 清除该标记。
  Future<void> markAccountExpired(String userid) async {
    if (userid.isEmpty) return;
    await _ensureInitialized();
    final idx = _accounts.indexWhere((a) => a.userid == userid);
    if (idx < 0) return;
    if (_accounts[idx].expired) return;
    _accounts[idx] = _accounts[idx].copyWith(expired: true);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAccountsKey, KugouAccount.encodeList(_accounts));
    } catch (e) {
      debugPrint('❌ [Auth] 保存过期标记失败: $e');
    }
  }

  /// 更新账号列表中的昵称/头像（用于登录后回填展示信息）。
  Future<void> updateAccountProfile(
    String userid, {
    String? nickname,
    String? avatar,
  }) async {
    if (userid.isEmpty) return;
    await _ensureInitialized();
    final idx = _accounts.indexWhere((a) => a.userid == userid);
    if (idx < 0) return;
    final current = _accounts[idx];
    if ((nickname == null || nickname == current.nickname) &&
        (avatar == null || avatar == current.avatar)) {
      return;
    }
    _accounts[idx] = current.copyWith(nickname: nickname, avatar: avatar);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAccountsKey, KugouAccount.encodeList(_accounts));
    } catch (e) {
      debugPrint('❌ [Auth] 保存账号资料失败: $e');
    }
  }

  /// 删除指定账号：移除其按 userid 隔离的凭证与账号列表条目。
  /// 若删除的是当前账号，同时清空内存凭证与 `kugou_current_userid`。
  Future<void> removeAccount(String userid) async {
    await _ensureInitialized();
    try {
      final prefs = await SharedPreferences.getInstance();
      const secure = FlutterSecureStorage();
      // 清除加密存储中的凭证 + prefs 中的 userid 定位键与明文遗留
      await secure.delete(key: 'kugou_token_$userid');
      await secure.delete(key: 'kugou_vip_token_$userid');
      await prefs.remove('kugou_token_$userid');
      await prefs.remove('kugou_userid_$userid');
      await prefs.remove('kugou_vip_token_$userid');

      _accounts.removeWhere((a) => a.userid == userid);
      await prefs.setString(_kAccountsKey, KugouAccount.encodeList(_accounts));

      if (_userid == userid) {
        _token = null;
        _userid = null;
        _vipToken = null;
        await prefs.remove('kugou_current_userid');
      }
    } catch (e) {
      debugPrint('❌ [Auth] 删除账号失败: $e');
    }
  }

  Future<void> clearCookies() async {
    // v34：对齐其余登录态写者（setLoginCookies/switchToUser/removeAccount 均
    // 先 ensure）——init 读回 Keystore 在途时，同步清空会被续延的 init 覆写。
    await _ensureInitialized();
    final oldUserid = _userid;

    _token = null;
    _userid = null;
    _vipToken = null;
    _dfid = null;

    try {
      final prefs = await SharedPreferences.getInstance();
      const secure = FlutterSecureStorage();

      // 清除当前用户的加密凭证 + prefs 定位键（加密存储无旧全局键，无需清除）
      if (oldUserid != null) {
        await secure.delete(key: 'kugou_token_$oldUserid');
        await secure.delete(key: 'kugou_vip_token_$oldUserid');
        await prefs.remove('kugou_token_$oldUserid');
        await prefs.remove('kugou_userid_$oldUserid');
        await prefs.remove('kugou_vip_token_$oldUserid');
      }

      // 清除全局键（兼容旧版本，新版本加密存储无这些键）
      await prefs.remove('kugou_token');
      await prefs.remove('kugou_userid');
      await prefs.remove('kugou_vip_token');
      await prefs.remove('kugou_dfid');
      await prefs.remove('kugou_current_userid');

      // 多账号：全清时同时清空账号列表
      _accounts.clear();
      await prefs.remove(_kAccountsKey);
    } catch (e) {
      debugPrint('❌ [Auth] 清除登录状态失败: $e');
    }
  }

  String? get token => _token;
  String? get userid => _userid;
  String? get vipToken => _vipToken;
  String? get dfid => _dfid;
  bool get isLoggedIn => _token != null && _userid != null;

  /// 登录态就绪快照：`_initFromStorage` 在构造函数里异步启动（Keystore/prefs
  /// 读取有延迟），启动恢复/连车唤醒等链路在凭证载入前同步读 [isLoggedIn]
  /// 会误判"未登录"。需要据登录态分流的调用一律先 await 本方法。
  Future<bool> isLoggedInWhenReady() async {
    await _ensureInitialized();
    return isLoggedIn;
  }

  bool get hasVipToken => _vipToken != null && _vipToken!.isNotEmpty;

  Future<void> registerDevice() async {
    try {
      final json = await _get(KugouEndpoints.registerDev);
      if (json != null) {
        final data = json['data'] as Map<String, dynamic>?;
        if (data != null && data['dfid'] != null) {
          _dfid = data['dfid'].toString();
        }
      }
    } catch (e) {}
  }

  // ==================== Search ====================

  Future<KugouSearchResult?> search(
    String keywords, {
    int page = 1,
    int pagesize = 30,
    String type = 'song',
  }) async {
    final params = <String, dynamic>{
      'keywords': keywords,
      'page': page,
      'pagesize': pagesize,
      'type': type,
    };
    // 搜索接口需要 cookie 认证
    if (_token != null && _userid != null) {
      final cookieParts = <String>['token=$_token', 'userid=$_userid'];
      if (_dfid != null) cookieParts.add('dfid=$_dfid');
      params['cookie'] = cookieParts.join(';');
    }
    final json = await _get(KugouEndpoints.search, queryParameters: params);
    if (json == null) return null;
    try {
      return KugouSearchResult.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouAlbumBrief>?> searchAlbums(
    String keywords, {
    int page = 1,
    int pagesize = 20,
  }) async {
    final params = <String, dynamic>{
      'keyword': keywords,
      'page': page,
      'pagesize': pagesize,
    };
    // 搜索接口需要 cookie 认证
    if (_token != null && _userid != null) {
      final cookieParts = <String>['token=$_token', 'userid=$_userid'];
      if (_dfid != null) cookieParts.add('dfid=$_dfid');
      params['cookie'] = cookieParts.join(';');
    }
    final json = await _get(
      KugouEndpoints.searchAlbum,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      final data = json['data'];
      List<dynamic> list = [];
      if (data is List) {
        list = data;
      } else if (data is Map) {
        list = data['info'] ?? data['list'] ?? [];
      }
      final albums = list
          .map((e) => KugouAlbumBrief.fromJson(e as Map<String, dynamic>))
          .toList();
      return albums;
    } catch (e) {
      debugPrint('[SearchAlbums] parse error: $e');
      return null;
    }
  }

  Future<List<KugouPlaylistBrief>?> searchPlaylists(
    String keywords, {
    int page = 1,
    int pagesize = 20,
  }) async {
    final json = await _get(
      KugouEndpoints.searchSpecial,
      queryParameters: {
        'keyword': keywords,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'];
      List<dynamic> list = [];
      if (data is List) {
        list = data;
      } else if (data is Map) {
        list = data['info'] ?? data['list'] ?? [];
      }
      return list
          .map((e) => KugouPlaylistBrief.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouArtistBrief>?> searchArtists(
    String keywords, {
    int page = 1,
    int pagesize = 20,
  }) async {
    final json = await _get(
      KugouEndpoints.searchArtist,
      queryParameters: {
        'keyword': keywords,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'];
      List<dynamic> list = [];
      if (data is List) {
        list = data;
      } else if (data is Map) {
        list = data['info'] ?? data['list'] ?? data['artists'] ?? [];
      }
      return list
          .map((e) => KugouArtistBrief.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> searchComplex(String keywords) async {
    return await _get(
      KugouEndpoints.searchComplex,
      queryParameters: {'keywords': keywords},
    );
  }

  Future<String?> searchDefault() async {
    final json = await _get(KugouEndpoints.searchDefault);
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      return data['keyword']?.toString();
    } catch (e) {
      return null;
    }
  }

  /// 热搜榜单。失败/非 200 时 `_get` 归一为 null → 返回空列表，
  /// 由 Provider 判定失败态（旧签名返回 `List<String>?` 已无调用方依赖）。
  Future<List<HotSearchBoard>> getHotSearch() async {
    final json = await _get(KugouEndpoints.searchHot);
    if (json == null) return const [];
    return HotSearchBoard.parseList(json);
  }

  Future<List<String>?> getSearchSuggest(String keywords) async {
    final json = await _get(
      KugouEndpoints.searchSuggest,
      queryParameters: {'keywords': keywords},
    );
    if (json == null) return null;
    try {
      final data = json['data'];
      List<dynamic> items = [];
      if (data is List) {
        for (final category in data) {
          if (category is Map<String, dynamic>) {
            final recordDatas = category['RecordDatas'];
            if (recordDatas is List) {
              for (final record in recordDatas) {
                if (record is Map<String, dynamic>) {
                  final hintInfo = record['HintInfo'];
                  if (hintInfo is String && hintInfo.isNotEmpty) {
                    items.add(hintInfo);
                  } else if (hintInfo is Map<String, dynamic>) {
                    final word =
                        hintInfo['HintWords'] ?? hintInfo['keyword'] ?? '';
                    if (word.toString().isNotEmpty) {
                      items.add(word.toString());
                    }
                  }
                }
              }
            }
          }
        }
      } else if (data is Map) {
        final list = data['list'] ?? data['info'] ?? [];
        for (final e in list) {
          if (e is String) {
            items.add(e);
          } else if (e is Map<String, dynamic>) {
            final word = e['keyword'] ?? e['searchword'] ?? e['name'] ?? '';
            if (word.toString().isNotEmpty) {
              items.add(word.toString());
            }
          }
        }
      }
      return items.cast<String>().toList();
    } catch (e) {
      return null;
    }
  }

  // ==================== Song ====================

  Map<String, dynamic> _extractData(dynamic rawData) {
    if (rawData is Map<String, dynamic>) return rawData;
    if (rawData is List && rawData.isNotEmpty) {
      final first = rawData.first;
      if (first is Map<String, dynamic>) return first;
    }
    return {};
  }

  Future<KugouPlayUrl?> getSongUrl(
    String hash, {
    String quality = KugouQuality.standard,
    String? albumId,
    String? albumAudioId,
    bool downgrade = true,
    String? ppageId,
    CancelToken? cancelToken,
    void Function(PlaybackUrlLocalFailure failure)? onLocalFailure,
  }) async {
    final params = <String, dynamic>{
      'hash': hash.toLowerCase(),
      'quality': quality,
    };
    if (albumId != null) params['album_id'] = albumId;
    if (albumAudioId != null) params['album_audio_id'] = albumAudioId;
    if (ppageId != null) params['ppage_id'] = ppageId;

    // VIP 用户优先用 /song/url/new（→ /v6/priv_url），它会读取
    // Authorization 头里的 vip_token，能拿到完整音质。
    // 如果 _getSongUrlNew 因 priv_status=0 / fail_process 等返回 null，
    // 继续走 /song/url 兜底，让 ppage_id（收藏页）有机会解锁已收藏的无版权歌曲。
    if (hasVipToken) {
      final vipUrl = await _getSongUrlNew(
        hash,
        quality: quality,
        albumId: albumId,
        albumAudioId: albumAudioId,
        cancelToken: cancelToken,
        onLocalFailure: onLocalFailure,
      );
      if (vipUrl != null) return vipUrl;
      // 不再直接 return null，继续走 /song/url 兜底
    }

    var json = await _get(
      KugouEndpoints.songUrl,
      queryParameters: params,
      cancelToken: cancelToken,
      onPlaybackLocalFailure: onLocalFailure,
    );
    if (json == null) {
      // 非标准音质请求失败（如听书章节只有 128k 免费部分，320 音质上游返回
      // 31863 no free part info / 502）→ 降级到标准音质重试一次。
      // 过滤已按 fail_process 判断可播，此处解决"可播但音质不可用"的播放失败。
      if (downgrade && quality != KugouQuality.standard) {
        params['quality'] = KugouQuality.standard;
        json = await _get(
          KugouEndpoints.songUrl,
          queryParameters: params,
          cancelToken: cancelToken,
          onPlaybackLocalFailure: onLocalFailure,
        );
      }
      if (json == null) return null;
    }

    var data = _extractData(json['data'] ?? json);
    final errcode = data['errcode'];

    if (errcode != null && errcode == 20028) {
      await registerDevice();
      if (_dfid == null) return null;

      json = await _get(
        KugouEndpoints.songUrl,
        queryParameters: params,
        cancelToken: cancelToken,
        onPlaybackLocalFailure: onLocalFailure,
      );
      if (json == null) return null;
      data = _extractData(json['data'] ?? json);
    }

    final status = data['status'];
    final errorCode = data['error_code'];
    if (status == 2 &&
        errorCode == 20018 &&
        _token != null &&
        _userid != null) {
      final refreshed = await _tryRefreshToken();
      if (refreshed) {
        // refresh 后 vip_token 也会更新，重试 /song/url/new 一次
        if (hasVipToken) {
          final vipUrl = await _getSongUrlNew(
            hash,
            quality: quality,
            albumId: albumId,
            albumAudioId: albumAudioId,
            cancelToken: cancelToken,
            onLocalFailure: onLocalFailure,
          );
          if (vipUrl != null) return vipUrl;
        }
        json = await _get(
          KugouEndpoints.songUrl,
          queryParameters: params,
          cancelToken: cancelToken,
          onPlaybackLocalFailure: onLocalFailure,
        );
        if (json == null) return null;
        data = _extractData(json['data'] ?? json);
        if (data['url'] != null) {
          final refreshedQuality = data['quality'];
          return KugouPlayUrl.fromJson(
            refreshedQuality is String && refreshedQuality.isNotEmpty
                ? data
                : {...data, 'quality': quality},
          );
        }
      }
    }

    try {
      // 先检查 fail_process：上游返回 fail_process: ['buy'] 时，
      // 说明该音质需要购买/VIP，返回的 URL 实际是试听片段。
      // 必须在此处拦截，不能让 data['url'] 检查抢先返回试听 URL。
      final failProcess = data['fail_process'];
      if (failProcess is List &&
          failProcess.contains('buy') &&
          quality != KugouQuality.standard) {
        if (downgrade) {
          // 降级到标准音质重新请求
          params['quality'] = KugouQuality.standard;
          json = await _get(
            KugouEndpoints.songUrl,
            queryParameters: params,
            cancelToken: cancelToken,
            onPlaybackLocalFailure: onLocalFailure,
          );
          if (json != null) {
            final fallbackData = _extractData(json['data'] ?? json);
            if (fallbackData['url'] != null) {
              return KugouPlayUrl.fromJson(fallbackData);
            }
          }
        }
        // 不降级则返回 null，让上层调用者处理降级
        return null;
      }

      if (data['url'] != null) {
        // Rust 侧把实际音质写进 data.quality；响应结构异常时（没有 data 层 /
        // body 未被解析成 JSON）拿不到该字段，退回请求值——否则会被 fromJson
        // 的默认值恒标成 128，UI 与降级判定全部失真。
        final serverQuality = data['quality'];
        return KugouPlayUrl.fromJson(
          serverQuality is String && serverQuality.isNotEmpty
              ? data
              : {...data, 'quality': quality},
        );
      }

      // VIP 用户不要再走 free_part=1 主动拉 30 秒试听。
      // 试听只对未登录 / 没有 VIP 凭证的人兜底。
      if (hasVipToken) {
        return null;
      }

      final freeParams = Map<String, dynamic>.from(params);
      freeParams['free_part'] = 1;
      final freeJson = await _get(
        KugouEndpoints.songUrl,
        queryParameters: freeParams,
        cancelToken: cancelToken,
        onPlaybackLocalFailure: onLocalFailure,
      );
      if (freeJson != null) {
        final freeData = _extractData(freeJson['data'] ?? freeJson);
        if (freeData['url'] != null) {
          final trial = KugouPlayUrl.fromJson(freeData);
          return KugouPlayUrl(
            url: trial.url,
            fileSize: trial.fileSize,
            bitRate: trial.bitRate,
            quality: trial.quality,
            isTrial: true,
          );
        }
      }
    } catch (e) {}
    return null;
  }

  /// /song/url/new 走的是 /v6/priv_url，服务端会读 cookie 里的 vip_token
  /// 并作为 tracker_param.viptoken 上传给酷狗。返回结构通常为：
  ///   { data: { url: [...], bitRate, priv_status, fail_process, ... } }
  ///
  /// 关键：必须检查 `priv_status`，0 表示酷狗没认 VIP，返回的是 30s/1min
  /// 试听片段；`fail_process` 含 `buy` 时也是同样情况。这两种情况下
  /// 即便 url 字段非空也不能直接拿来用，否则会播放到片段末尾就跳结束。
  Future<KugouPlayUrl?> _getSongUrlNew(
    String hash, {
    String quality = KugouQuality.standard,
    String? albumId,
    String? albumAudioId,
    CancelToken? cancelToken,
    void Function(PlaybackUrlLocalFailure failure)? onLocalFailure,
  }) async {
    final query = <String, dynamic>{
      'hash': hash.toLowerCase(),
      'quality': quality,
    };
    if (albumId != null) query['album_id'] = albumId;
    if (albumAudioId != null) query['album_audio_id'] = albumAudioId;
    try {
      final json = await _get(
        KugouEndpoints.songUrlNew,
        queryParameters: query,
        cancelToken: cancelToken,
        onPlaybackLocalFailure: onLocalFailure,
      );
      if (json == null) {
        return null;
      }
      final data = _extractData(json['data'] ?? json);
      final rawUrl = data['url'];
      final hasUrl = rawUrl is List
          ? rawUrl.isNotEmpty
          : (rawUrl is String && rawUrl.isNotEmpty);

      if (hasUrl) {
        // 1) priv_status 显式标记 VIP 是否生效。
        //    酷狗约定：1 = VIP 验证通过给完整音源，0 = 走试听/包月/购买。
        final privStatus = _parseInt(data['priv_status']);
        if (privStatus == 0) {
          return null;
        }

        // 2) fail_process 含 buy/pkg 时也是试听兜底，丢弃。
        final failProcess = data['fail_process'];
        if (failProcess is List && failProcess.isNotEmpty) {
          return null;
        }

        // 3) 用 fileSize 兜底识别：3~5 分钟的普通歌曲通常 > 2MB，
        //    如果不到 200KB 几乎一定是 30s 试听片段。
        final fileSize = _parseInt(data['fileSize'] ?? data['file_size']);
        if (fileSize > 0 && fileSize < 200 * 1024) {
          return null;
        }

        // 实际音质以服务端为准：Rust 侧按 qualities 下标 / 码率判定后写回
        // data.quality。拿不到该字段时（上游异常）才回退到请求值。
        final serverQuality = data['quality'];
        final actualQuality =
            serverQuality is String && serverQuality.isNotEmpty
            ? serverQuality
            : quality;
        return KugouPlayUrl.fromJson({...data, 'quality': actualQuality});
      }
    } catch (e) {}
    return null;
  }

  /// 根据请求音质返回降级链（static，便于单元测试）。
  /// 例如 'high' → ['high', 'flac', '320', '128']
  /// 'viper_tape' → ['viper_tape', 'high', 'flac', '320', '128']
  /// （母带不可用时逐级回退；非 VIP 请求 viper_tape 失败也由本链兜底）
  static List<String> downgradeChain(String quality) {
    switch (quality) {
      case KugouQuality.viperTape: // 'viper_tape'
        return [
          KugouQuality.viperTape,
          KugouQuality.hires,
          KugouQuality.lossless,
          KugouQuality.high,
          KugouQuality.standard,
        ];
      case KugouQuality.hires: // 'high'
        return [
          KugouQuality.hires,
          KugouQuality.lossless,
          KugouQuality.high,
          KugouQuality.standard,
        ];
      case KugouQuality.lossless: // 'flac'
        return [
          KugouQuality.lossless,
          KugouQuality.high,
          KugouQuality.standard,
        ];
      case KugouQuality.high: // '320'
        return [KugouQuality.high, KugouQuality.standard];
      default:
        return [KugouQuality.standard];
    }
  }

  /// 音质档位排序，用于比较哪一次尝试的结果更好（static，便于单元测试）。
  static int qualityRank(String q) {
    switch (q) {
      case KugouQuality.viperTape: // 'viper_tape'
        return 4;
      case KugouQuality.hires: // 'high'
        return 3;
      case KugouQuality.lossless: // 'flac'
        return 2;
      case KugouQuality.high: // '320'
        return 1;
      default: // '128'
        return 0;
    }
  }

  /// 带自动降级的获取播放链接。
  ///
  /// 逐层降级：蝰蛇母带 → Hi-Res → 无损 → 320 → 128，每一档都核对**实际**音质。
  /// 上游在请求音质不可用时常常静默返回一个更低音质的链接（不在 fail_process
  /// 里标记），所以"拿到了链接"不等于"拿到了请求的音质"——只有实际音质与请求
  /// 档位一致才采用，否则继续往下一档尝试，避免选了 Hi-Res 却直接掉到标准音质。
  /// 全部档位都不匹配时，退回尝试过程中拿到的最好结果。
  Future<KugouPlayUrl?> getSongUrlWithFallback(
    String hash, {
    String quality = KugouQuality.standard,
    String? albumId,
    String? albumAudioId,
    Duration totalTimeout = const Duration(seconds: 45),
    void Function(PlaybackUrlLocalFailure failure)? onLocalFailure,
  }) async {
    final cancelToken = CancelToken();
    final deadline = Timer(totalTimeout, () {
      cancelToken.cancel('playback URL resolution deadline exceeded');
    });
    void stopAfterLocalFailure(PlaybackUrlLocalFailure failure) {
      if (!cancelToken.isCancelled) {
        cancelToken.cancel('local playback API ${failure.name}');
      }
      onLocalFailure?.call(failure);
    }

    try {
      final chain = downgradeChain(quality);

      KugouPlayUrl? best;
      for (final q in chain) {
        if (cancelToken.isCancelled) break;
        try {
          final result = await getSongUrl(
            hash,
            quality: q,
            albumId: albumId,
            albumAudioId: albumAudioId,
            downgrade: false,
            cancelToken: cancelToken,
            onLocalFailure: stopAfterLocalFailure,
          );
          // 跳过试听结果：非 VIP 用户在高等级音质请求时，getSongUrl 内部的
          // free_part=1 兜底可能返回 30s 试听 URL。如果在此处接受试听结果，
          // 降级链会被短路——更低音质的完整播放链接永远不会被尝试。
          // 试听兜底统一在本方法末尾（所有音质都尝试完毕后）执行。
          if (result == null || result.url.isEmpty || result.isTrial) {
            continue;
          }
          // quality 取服务端回写的实际音质，而不是请求值：
          // /song/url/new 的上游不接收 quality，用请求值会让 UI 虚标音质。
          if (result.quality == q) {
            return KugouPlayUrl(
              url: result.url,
              fileSize: result.fileSize,
              bitRate: result.bitRate,
              quality: q,
              isTrial: false,
              // 上游 /song/url 的响度元数据必须随重建结果保留，
              // 否则调用方读到的永远 null（音量均衡失效）。
              volumeLufs: result.volumeLufs,
              volumePeakDb: result.volumePeakDb,
              volumeGainDb: result.volumeGainDb,
            );
          }
          if (best == null ||
              qualityRank(result.quality) > qualityRank(best.quality)) {
            best = result;
          }
        } catch (_) {
          // 单档失败允许继续降级，除非整个请求已超时/取消。
        }
      }

      if (best != null) {
        return KugouPlayUrl(
          url: best.url,
          fileSize: best.fileSize,
          bitRate: best.bitRate,
          quality: best.quality,
          isTrial: false,
          volumeLufs: best.volumeLufs,
          volumePeakDb: best.volumePeakDb,
          volumeGainDb: best.volumeGainDb,
        );
      }

      // 已收藏无版权歌曲兜底：用 ppage_id=356753938（收藏页）尝试获取完整播放链接。
      // 酷狗约定：歌曲被收藏后，即便无版权也可通过该 page_id 解锁播放。
      // 必须放在 free_part 试听兜底之前，否则试听 URL 会抢先返回 30s 片段。
      // 参考 EchoMusic 的 resolver.ts 中 getSongUrl(track.hash, '', 356753938) 实现。
      if (cancelToken.isCancelled) return null;
      try {
        final result = await getSongUrl(
          hash,
          quality: KugouQuality.standard,
          albumId: albumId,
          albumAudioId: albumAudioId,
          downgrade: false,
          ppageId: '356753938',
          cancelToken: cancelToken,
          onLocalFailure: stopAfterLocalFailure,
        );
        if (result != null && result.url.isNotEmpty && !result.isTrial) {
          return result;
        }
      } catch (_) {}

      // 最后尝试带降级的 standard 请求
      // （会走 free_part=1 的 30s 试听兜底）
      if (cancelToken.isCancelled) return null;
      try {
        return await getSongUrl(
          hash,
          quality: KugouQuality.standard,
          albumId: albumId,
          albumAudioId: albumAudioId,
          downgrade: true,
          cancelToken: cancelToken,
          onLocalFailure: stopAfterLocalFailure,
        );
      } catch (_) {}

      return null;
    } finally {
      deadline.cancel();
    }
  }

  /// 查询歌曲实际可用的音质集合。
  ///
  /// 原理：调用 [getSongUrlWithFallback] 请求最高音质（Hi-Res），
  /// 返回的 actualQuality 即为该歌曲当前账号可获取的最高音质。
  /// 由于音质可用性递减（高音质可用 ⇒ 低音质必可用），
  /// 可直接从 actualQuality 推断完整可用集合。
  /// 失败时回退为仅 standard。
  Future<Set<String>> getAvailableQualities(
    String hash, {
    String? albumId,
    String? albumAudioId,
  }) async {
    try {
      final result = await getSongUrlWithFallback(
        hash,
        quality: KugouQuality.hires,
        albumId: albumId,
        albumAudioId: albumAudioId,
      );
      if (result == null || result.url.isEmpty) {
        return {KugouQuality.standard};
      }
      switch (result.quality) {
        case KugouQuality.hires:
          return {
            KugouQuality.standard,
            KugouQuality.high,
            KugouQuality.lossless,
            KugouQuality.hires,
          };
        case KugouQuality.lossless:
          return {
            KugouQuality.standard,
            KugouQuality.high,
            KugouQuality.lossless,
          };
        case KugouQuality.high:
          return {KugouQuality.standard, KugouQuality.high};
        default:
          return {KugouQuality.standard};
      }
    } catch (_) {
      return {KugouQuality.standard};
    }
  }

  int _parseInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
  }

  Future<List<KugouSongDetail>?> getRecommendSongs() async {
    final json = await _get(KugouEndpoints.recommendSongs);
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list =
          data['song_list'] ??
          data['songs'] ??
          data['list'] ??
          data['info'] ??
          [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<KugouSongDetail?> getSongDetail(String hash) async {
    final json = await _get(
      KugouEndpoints.songDetail,
      queryParameters: {'hash': hash},
    );
    if (json == null) return null;
    try {
      final rawData = json['data'] ?? json;
      Map<String, dynamic> data;
      if (rawData is List && rawData.isNotEmpty) {
        data = rawData.first as Map<String, dynamic>;
      } else if (rawData is Map<String, dynamic>) {
        data = rawData;
      } else {
        return null;
      }
      return KugouSongDetail.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  /// 批量获取歌曲详情：/audio 端点支持 hash 逗号拼接，一次请求补齐整批
  /// （对齐 EchoMusic getAudioMetadata）。一起听封面富化用，替代逐首串行请求。
  /// 返回按响应顺序的详情列表；单项解析失败跳过，整体失败返回空列表。
  Future<List<KugouSongDetail>> getSongsDetails(List<String> hashes) async {
    final normalized = hashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList();
    if (normalized.isEmpty) return const [];
    final json = await _get(
      KugouEndpoints.songDetail,
      queryParameters: {'hash': normalized.join(',')},
    );
    if (json == null) return const [];
    try {
      final rawData = json['data'] ?? json;
      final List<dynamic> entries;
      if (rawData is List) {
        entries = rawData;
      } else if (rawData is Map<String, dynamic>) {
        entries = [rawData];
      } else {
        return const [];
      }
      final out = <KugouSongDetail>[];
      for (final e in entries) {
        if (e is! Map<String, dynamic>) continue;
        try {
          out.add(KugouSongDetail.fromJson(e));
        } catch (_) {
          // 单项脏数据跳过，不影响整批
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<KugouSongClimax?> getSongClimax(
    String hash, {
    String? albumAudioId,
  }) async {
    final params = <String, dynamic>{'hash': hash};
    if (albumAudioId != null) params['album_audio_id'] = albumAudioId;
    final json = await _get(KugouEndpoints.songClimax, queryParameters: params);
    if (json == null) return null;
    try {
      return KugouSongClimax.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 歌曲成绩单（榜单成就汇总，匿名可用）。参数为 album_audio_id（即 MixSongID）。
  Future<KugouSongRanking?> getSongRanking(String albumAudioId) async {
    final json = await _get(
      KugouEndpoints.songRanking,
      queryParameters: {'album_audio_id': albumAudioId},
    );
    if (json == null) return null;
    try {
      return KugouSongRanking.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 歌曲成绩单详情（各子榜单历史成绩，需登录，服务端默认 page=1/pagesize=30）。
  Future<List<KugouSongRankingFilterItem>?> getSongRankingFilter(
    String albumAudioId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.songRankingFilter,
      queryParameters: {
        'album_audio_id': albumAudioId,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list = data['info'] ?? data['list'] ?? data['data'];
      if (list is! List) return const [];
      return list
          .whereType<Map<String, dynamic>>()
          .map(KugouSongRankingFilterItem.fromJson)
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouSongDetail>?> getAudioRelated(String hash) async {
    final json = await _get(
      KugouEndpoints.audioRelated,
      queryParameters: {'hash': hash},
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list = data['list'] ?? data['songs'] ?? data['info'] ?? [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  // ==================== Lyric ====================

  Future<KugouLyric?> getLyric(
    String hash, {
    String? accesskey,
    String? songName,
    String fmt = 'lrc',
    bool decode = true,
    int? durationMs,
    String? albumAudioId,
    LyricCandidate? candidate,
  }) async => (await getLyricResult(
    hash,
    accesskey: accesskey,
    songName: songName,
    fmt: fmt,
    decode: decode,
    durationMs: durationMs,
    albumAudioId: albumAudioId,
    candidate: candidate,
  )).lyric;

  /// 保留歌词边界的传输/数据语义；通用API仍使用原nullable契约。
  Future<LyricLookupResult> getLyricResult(
    String hash, {
    String? accesskey,
    String? songName,
    String fmt = 'lrc',
    bool decode = true,
    int? durationMs,
    String? albumAudioId,
    LyricCandidate? candidate,
    void Function(KugouLyric lyric)? onProgress,
  }) async {
    final failures = _LyricFailureTracker();
    final trimmedHash = hash.trim();
    final trimmedName = songName?.trim() ?? '';
    if (trimmedHash.isEmpty && trimmedName.isEmpty && candidate == null) {
      return const LyricLookupResult.invalidData();
    }

    // 手动指定版本：跳过所有搜索，直接按候选 id/accesskey 取正文。
    if (candidate != null && candidate.isUsable) {
      return _fetchCandidateResult(
        candidate,
        fmt: fmt,
        decode: decode,
        onProgress: onProgress,
        failures: failures,
      );
    }

    // 自动择优：与官方 App（及 EchoMusic）一致，先用 man=no 取「官方默认命中」
    // 这一版，而不是把 man=yes 候选列表的第一条当成默认值。
    final resolved = await _resolveAutoCandidate(
      hash: trimmedHash,
      songName: trimmedName,
      durationMs: durationMs,
      albumAudioId: albumAudioId,
      failures: failures,
    );
    if (resolved == null) return failures.noMatchResult();

    return _fetchCandidateResult(
      resolved,
      fmt: fmt,
      decode: decode,
      onProgress: onProgress,
      failures: failures,
      // 主候选无翻译时才按同一匹配条件惰性拉一次 man=yes 候选列表做回退，
      // 常见情况（有翻译或无需翻译）不多发请求。
      translationSeed: (
        hash: trimmedHash,
        songName: trimmedName,
        durationMs: durationMs,
        albumAudioId: albumAudioId,
      ),
    );
  }

  /// 搜索歌词候选列表（对外版本，失败与「无候选」都返回空表）。
  ///
  /// - [man] 为 true 时返回完整候选（含翻译/罗马音独立版本，官方推荐按 score
  ///   排序）；为 false 时只返回官方默认命中，供播放默认路径使用。
  /// - 命中条件用 hash 优先、keywords 兜底（本地/云盘歌曲没有官方 hash）。
  /// - 返回列表已过滤掉缺 id/accesskey 的不可用项。
  Future<List<LyricCandidate>> searchLyricCandidates({
    String? hash,
    String? keywords,
    int? durationMs,
    String? albumAudioId,
    bool man = true,
  }) => _searchLyricCandidates(
    hash: hash,
    keywords: keywords,
    durationMs: durationMs,
    albumAudioId: albumAudioId,
    man: man,
  );

  /// [searchLyricCandidates] 的内部实现：多一个失败通道，供取词主链路区分
  /// 「确实没有候选」与「请求失败」（前者进负缓存，后者要重试）。
  Future<List<LyricCandidate>> _searchLyricCandidates({
    String? hash,
    String? keywords,
    int? durationMs,
    String? albumAudioId,
    bool man = true,
    void Function(_LyricApiFailure failure)? onFailure,
  }) async {
    final trimmedHash = hash?.trim().toLowerCase() ?? '';
    final trimmedKeywords = keywords?.trim() ?? '';
    if (trimmedHash.isEmpty && trimmedKeywords.isEmpty) return const [];

    final params = <String, dynamic>{'man': man ? 'yes' : 'no'};
    if (trimmedHash.isNotEmpty) {
      params['hash'] = trimmedHash;
    } else {
      // 只传 keywords 时不携带原 hash：hash 在歌词库匹配失败时，酷狗会优先按
      // 无效 hash 过滤，导致关键词搜索同样返回空（部分歌曲歌词空白）。
      params['keywords'] = trimmedKeywords;
    }
    // 时长与专辑 id 参与匹配，能显著提高「同名不同版本」的命中准确度；
    // 上游以毫秒为单位（与歌词版本 duration 同量纲）。
    final duration = durationMs ?? 0;
    if (duration > 0) params['duration'] = duration;
    if (albumAudioId != null && albumAudioId.trim().isNotEmpty) {
      params['album_audio_id'] = albumAudioId.trim();
    }

    final json = await _get(
      KugouEndpoints.searchLyric,
      queryParameters: params,
      onLyricFailure: onFailure,
    );
    if (json == null) return const [];

    final candidates = LyricCandidate.listFromSearchPayload(json);
    if (candidates.isEmpty) {
      // 空结果要区分两种语义：
      // - 上游明确返回了空的 candidates/info 数组 → 确实没有歌词（进负缓存）；
      // - 节点缺失或结构不是数组 → 上游数据异常（短退避后重试，不写负缓存）。
      if (!_hasCandidateListContainer(json)) {
        onFailure?.call(_LyricApiFailure.invalidData);
      }
      return const [];
    }
    return candidates.where((c) => c.isUsable).toList(growable: false);
  }

  /// 响应里是否存在「数组形态」的 candidates/info 节点（顶层或 data 下）。
  static bool _hasCandidateListContainer(Map<String, dynamic> json) {
    final data = json['data'];
    final values = <Object?>[
      json['candidates'],
      json['info'],
      if (data is Map) data['candidates'],
      if (data is Map) data['info'],
    ];
    return values.any((value) => value is List);
  }

  /// 自动择优：按「hash 精确 → 失效 hash 找回 → 关键词兜底」的顺序取候选，
  /// 每一步都用 `man=no`（官方默认命中），命中即停，避免多发请求。
  Future<LyricCandidate?> _resolveAutoCandidate({
    required String hash,
    required String songName,
    required int? durationMs,
    required String? albumAudioId,
    required _LyricFailureTracker failures,
  }) async {
    // 1) 有 hash 时先精确搜索（在线歌曲通常直接命中官方歌词）
    if (hash.isNotEmpty) {
      final byHash = await _searchLyricCandidates(
        hash: hash,
        durationMs: durationMs,
        albumAudioId: albumAudioId,
        man: false,
        onFailure: failures.record,
      );
      if (byHash.isNotEmpty) return byHash.first;
    }

    // 2) hash 未命中（失效 hash）→ 歌曲搜索找回正确 hash 再查。
    // 优先走此路径：用正确 hash 搜索通常命中官方完整版，与官方 App 一致。
    if (hash.isNotEmpty && songName.isNotEmpty) {
      final recoveredHash = await _recoverHashBySongSearch(songName, failures);
      if (recoveredHash != null) {
        final byRecovered = await _searchLyricCandidates(
          hash: recoveredHash,
          durationMs: durationMs,
          albumAudioId: albumAudioId,
          man: false,
          onFailure: failures.record,
        );
        if (byRecovered.isNotEmpty) return byRecovered.first;
      }
    }

    // 3) 仍无结果（本地歌曲 hash 为空等）→ 关键词歌词搜索兜底
    if (songName.isNotEmpty) {
      final byKeywords = await _searchLyricCandidates(
        keywords: songName,
        durationMs: durationMs,
        man: false,
        onFailure: failures.record,
      );
      if (byKeywords.isNotEmpty) return byKeywords.first;
    }
    return null;
  }

  /// 按候选拉取正文并合并 LRC/KRC。
  ///
  /// `fmt='lrc'`（默认）触发并发双请求，返回同时携带两种明文的 `KugouLyric`；
  /// 显式传 `fmt='krc'` 等非 lrc 时走单请求路径（向后兼容）。
  /// [translationSeed] 非空时，主候选缺翻译会惰性拉一次 `man=yes` 候选列表，
  /// 从其他版本回退补翻译（酷狗的翻译常是独立歌词 id）。
  Future<LyricLookupResult> _fetchCandidateResult(
    LyricCandidate candidate, {
    required String fmt,
    required bool decode,
    required _LyricFailureTracker failures,
    void Function(KugouLyric lyric)? onProgress,
    LyricLookupSeed? translationSeed,
  }) async {
    final lyricId = candidate.id;
    final lyricAccesskey = candidate.accesskey;

    // 默认 fmt='lrc' 触发并发双请求（LRC + KRC）；显式传 fmt='krc' 走单请求路径
    final bool dualRequest = (fmt == 'lrc');

    if (dualRequest) {
      Map<String, dynamic>? availableLrc;
      Map<String, dynamic>? availableKrc;
      // 正文一到就交给页面，不等待另一种格式及备用翻译下载。
      void publishAvailable() {
        final partial = mergeLyricResponses(availableLrc, availableKrc);
        if (_hasLyricText(partial)) onProgress?.call(partial!);
      }
      // 并发双请求：Future.wait 同时发起，每个请求独立 try/catch 防止单点失败
      final results = await Future.wait([
        _fetchLyricContent(
          lyricId,
          lyricAccesskey,
          'lrc',
          decode,
          onFailure: failures.record,
        ).then((json) {
          availableLrc = json;
          publishAvailable();
          return json;
        }),
        _fetchLyricContent(
          lyricId,
          lyricAccesskey,
          'krc',
          decode,
          onFailure: failures.record,
        ).then((json) {
          availableKrc = json;
          publishAvailable();
          return json;
        }),
      ]);
      final merged = mergeLyricResponses(results[0], results[1]);
      if (!_hasLyricText(merged)) {
        failures.record(_LyricApiFailure.invalidData);
        return failures.noMatchResult();
      }
      final validMerged = merged!;
      // 主候选无翻译（官方推荐可能只有罗马音，翻译是独立 id）→ 从其他候选回退补翻译
      final trans = validMerged.translatedContent;
      if ((trans == null || trans.trim().isEmpty) &&
          translationSeed != null) {
        final fallback = await _resolveTranslationFallback(
          seed: translationSeed,
          primary: candidate,
        );
        if (fallback.translation != null) {
          return LyricLookupResult.found(
            KugouLyric(
              content: validMerged.content,
              decodedContent: validMerged.decodedContent,
              decodedKrcContent: validMerged.decodedKrcContent,
              translatedContent: fallback.translation,
              romaContent: validMerged.romaContent ?? fallback.roma,
            ),
          );
        }
      }
      return LyricLookupResult.found(validMerged);
    }

    // 单请求路径（显式 fmt=krc 等非 lrc 场景）
    final json = await _fetchLyricContent(
      lyricId,
      lyricAccesskey,
      fmt,
      decode,
      onFailure: failures.record,
    );
    if (json == null) return failures.noMatchResult();
    try {
      final lyric = KugouLyric.fromJson(json);
      if (!_hasLyricText(lyric)) {
        failures.record(_LyricApiFailure.invalidData);
        return failures.noMatchResult();
      }
      return LyricLookupResult.found(lyric);
    } catch (e) {
      failures.record(_LyricApiFailure.invalidData);
      return failures.noMatchResult();
    }
  }

  bool _hasLyricText(KugouLyric? lyric) =>
      lyric != null &&
      <String?>[
        lyric.content,
        lyric.decodedContent,
        lyric.decodedKrcContent,
        lyric.translatedContent,
        lyric.romaContent,
      ].any((text) => text != null && text.trim().isNotEmpty);

  /// 抽取的私有方法：发起单个歌词下载请求，返回响应中的 data 节点。
  /// 任何异常都吞掉返回 null，确保并发场景下单个请求失败不影响另一个。
  Future<Map<String, dynamic>?> _fetchLyricContent(
    String lyricId,
    String? lyricAccesskey,
    String fmt,
    bool decode, {
    void Function(_LyricApiFailure failure)? onFailure,
  }) async {
    try {
      final params = <String, dynamic>{
        'id': lyricId,
        'fmt': fmt,
        'decode': decode.toString(),
      };
      if (lyricAccesskey != null) params['accesskey'] = lyricAccesskey;
      final json = await _get(
        KugouEndpoints.lyric,
        queryParameters: params,
        onLyricFailure: onFailure,
      );
      if (json == null) return null;
      final data = json['data'];
      if (data == null) return json;
      if (data is Map<String, dynamic>) return data;
      if (data is Map) return Map<String, dynamic>.from(data);
      onFailure?.call(_LyricApiFailure.invalidData);
      return null;
    } catch (e) {
      // 单点失败不影响另一个并发请求
      onFailure?.call(_LyricApiFailure.invalidData);
      return null;
    }
  }

  /// hash 找回：hash 搜索失败时，用歌曲搜索接口找回正确的酷狗 hash，
  /// 再由调用方用该 hash 查一次歌词。解决歌曲条目 hash 失效导致歌词空白。
  ///
  /// 只返回 hash，不再顺带取候选：查询条件（duration / album_audio_id / man）
  /// 统一由调用方决定，避免这里写死 `man=yes` 与默认路径不一致。
  Future<String?> _recoverHashBySongSearch(
    String songName,
    _LyricFailureTracker failures,
  ) async {
    try {
      final params = <String, dynamic>{
        'keywords': songName,
        'page': 1,
        'pagesize': 5,
        'type': 'song',
      };
      if (_token != null && _userid != null) {
        final cookieParts = <String>['token=$_token', 'userid=$_userid'];
        if (_dfid != null) cookieParts.add('dfid=$_dfid');
        params['cookie'] = cookieParts.join(';');
      }
      final searchJson = await _get(
        KugouEndpoints.search,
        queryParameters: params,
        onLyricFailure: failures.record,
      );
      if (searchJson == null) return null;
      late final KugouSearchResult searchResult;
      try {
        searchResult = KugouSearchResult.fromJson(searchJson);
      } catch (_) {
        failures.record(_LyricApiFailure.invalidData);
        return null;
      }
      if (searchResult.songs.isEmpty) {
        return null;
      }
      // 取第一首歌的 FileHash 作为正确 hash
      final correctHash = searchResult.songs.first.hash;
      return correctHash.isEmpty ? null : correctHash.toLowerCase();
    } catch (_) {
      failures.record(_LyricApiFailure.invalidData);
      return null;
    }
  }

  /// 主歌词候选无中文翻译时的翻译回退。
  ///
  /// 酷狗的中文翻译（如 TME 翻译版）是独立于官方主版本的歌词 id：
  /// 官方推荐版本（score 最高）可能只带罗马音，翻译另存为其他候选。本方法
  /// 用与本次取词一致的匹配条件（[seed]）拉一次 `man=yes` 完整候选列表，
  /// 排除主候选后依次拉取 KRC，解析其 `[language:]` 是否含整行翻译，找到
  /// 第一个带翻译的候选即返回其翻译与罗马音，供与主歌词按时间戳合并。
  ///
  /// [seed] 的 hash 为空（本地歌曲）时改用歌曲名做关键词检索。
  /// 返回 `(translation, roma)`，翻译为 null 表示所有候选均无翻译。
  ///
  /// **探测结果按版本身份缓存**：默认路径已改为 `man=no`（一次搜索），翻译
  /// 回退是额外的一次搜索。中文歌大多既无翻译也无罗马音，若不记住「这一版
  /// 确实没有翻译」，同一首歌每次重取都会多打一次搜索。
  Future<({String? translation, String? roma})> _resolveTranslationFallback({
    required LyricLookupSeed seed,
    required LyricCandidate primary,
  }) async {
    final probed = _translationProbeCache[primary.id];
    if (probed != null) return probed;
    // 只有「主候选之外还可能有翻译版」才值得多花一次搜索：本地歌曲靠关键词
    // 检索，在线歌曲靠 hash，两者都没有时不发请求。
    if (seed.hash.isEmpty && seed.songName.isEmpty) {
      return (translation: null, roma: null);
    }
    final candidates = await _searchLyricCandidates(
      hash: seed.hash.isEmpty ? null : seed.hash,
      keywords: seed.songName.isEmpty ? null : seed.songName,
      durationMs: seed.durationMs,
      albumAudioId: seed.albumAudioId,
      man: true,
    );
    if (candidates.length < 2) {
      return _rememberTranslationProbe(primary.id, (translation: null, roma: null));
    }

    final seen = <String>{primary.id};
    for (final c in candidates) {
      if (!c.isUsable) continue;
      if (!seen.add(c.id)) continue;
      try {
        final krcJson = await _fetchLyricContent(
          c.id,
          c.accesskey,
          'krc',
          true,
        );
        if (krcJson == null) continue;
        final krcContent =
            krcJson['decodeContent']?.toString() ??
            krcJson['decoded_krc_content']?.toString() ??
            krcJson['krcContent']?.toString();
        if (krcContent == null) continue;
        final extracted = _extractTranslationFromKrc(krcContent);
        if (extracted.translation != null &&
            extracted.translation!.isNotEmpty) {
          return _rememberTranslationProbe(primary.id, extracted);
        }
      } catch (_) {
        // 单个候选失败不影响继续扫描其他候选
      }
    }
    return _rememberTranslationProbe(primary.id, (translation: null, roma: null));
  }

  /// 翻译探测结果的小容量缓存（键 = 主候选 id，上限 32 条）。
  ///
  /// 只缓存「这次探测的结论」，供同一版本重复取词时省掉一次搜索；
  /// 版本身份（id）变化即自然失效。
  static final Map<String, ({String? translation, String? roma})>
  _translationProbeCache = {};
  static const int _translationProbeCacheLimit = 32;

  /// 仅测试用：清空翻译探测缓存。
  @visibleForTesting
  static void debugClearTranslationProbeCache() =>
      _translationProbeCache.clear();

  ({String? translation, String? roma}) _rememberTranslationProbe(
    String id,
    ({String? translation, String? roma}) result,
  ) {
    _translationProbeCache.remove(id);
    _translationProbeCache[id] = result;
    while (_translationProbeCache.length > _translationProbeCacheLimit) {
      _translationProbeCache.remove(_translationProbeCache.keys.first);
    }
    return result;
  }

  /// 合并 LRC 与 KRC 两个响应，构造同时携带两种明文的 KugouLyric。
  /// 抽为静态方法便于单元测试（无需 mock HTTP）。
  ///
  /// 字段映射规则（依 spec.md "Requirement: KRC 双请求与降级"）：
  /// - LRC 响应的 `decodeContent` → `KugouLyric.decodedContent`
  /// - KRC 响应的 `decodeContent` → `KugouLyric.decodedKrcContent`
  ///
  /// 注意：`KugouLyric.fromJson` 会把 `decodeContent` 统一映射到 `decodedContent`，
  /// 因此对 KRC 响应不能直接用 fromJson 的 `decodedKrcContent` 字段（除非上游
  /// 显式返回 `decodeKrcContent` / `decoded_krc_content` / `krcContent`）。
  /// 这里对 KRC 响应做特殊处理：优先取专用字段，否则把 `decodeContent` 作为 KRC 明文。
  /// 两者都为 null 时返回 null。
  static KugouLyric? mergeLyricResponses(
    Map<String, dynamic>? lrcJson,
    Map<String, dynamic>? krcJson,
  ) {
    if (lrcJson == null && krcJson == null) return null;

    final lrcLyric = lrcJson != null ? KugouLyric.fromJson(lrcJson) : null;
    final krcLyric = krcJson != null ? KugouLyric.fromJson(krcJson) : null;

    // KRC 明文：优先用专用字段，否则把 KRC 响应的 decodeContent 当作 KRC 明文
    String? krcContent;
    if (krcJson != null) {
      final explicitKrc =
          krcJson['decodeKrcContent'] ??
          krcJson['decoded_krc_content'] ??
          krcJson['krcContent'];
      if (explicitKrc != null) {
        krcContent = explicitKrc.toString();
      } else if (krcJson['decodeContent'] != null) {
        krcContent = krcJson['decodeContent'].toString();
      }
    }

    // 从 KRC [language:] 字段提取翻译和罗马音（酷狗翻译只在 KRC 里，LRC 接口无翻译）
    // 格式：[language:<base64>] 解码后是 JSON：
    //   {"content":[{"language":0,"lyricContent":[["行1"],["行2"],...]}, ...]}
    // language=0 是中文翻译，language=1 是音译（罗马音）
    // lyricContent 按行序对应 KRC 歌词行，无时间戳，需要从 KRC 明文提取每行时间戳合成 LRC
    String? translationLrc =
        lrcLyric?.translatedContent ?? krcLyric?.translatedContent;
    // 空字符串视为 null，允许后续 ??= 生效（避免 LRC JSON 返回空翻译截断 KRC 提取）
    if (translationLrc != null && translationLrc.trim().isEmpty) {
      translationLrc = null;
    }
    String? romaLrc;
    if (krcContent != null) {
      final extracted = _extractTranslationFromKrc(krcContent);
      translationLrc ??= extracted.translation;
      romaLrc = extracted.roma;
    }
    if (romaLrc != null && romaLrc.trim().isEmpty) {
      romaLrc = null;
    }

    final merged = KugouLyric(
      content: lrcLyric?.content ?? krcLyric?.content ?? '',
      decodedContent: lrcLyric?.decodedContent,
      decodedKrcContent: krcContent,
      translatedContent: translationLrc,
      romaContent: romaLrc,
    );
    return merged;
  }

  /// 从 KRC 明文中同时提取翻译和罗马音，各自合成 LRC 格式返回。
  ///
  /// KRC 明文包含：
  /// - 歌词行：`[start_ms,duration_ms]<offset,duration,0>字<offset,duration,0>字...`
  /// - 元数据行：`[language:<base64>]`，解码后为 JSON：
  ///   `{"content":[{"language":0,"lyricContent":[["行1"],["行2"],...]}, ...]}`
  ///
  /// - `language=0`：中文翻译，每行 `lyricContent` 是单元素数组 `[["整行翻译"]]`
  /// - `language=1`：音译/罗马音，每行是多元素数组 `[["yi","er","ta"]]`（一字一音节）
  ///
  /// 返回记录 `(translation, roma)`，任一为空表示无对应数据。
  /// 翻译/罗马音行的 startTime 来自对应 KRC 歌词行。
  static ({String? translation, String? roma}) _extractTranslationFromKrc(
    String krcContent,
  ) {
    try {
      final langMatch = RegExp(r'\[language:([^\]]*)\]').firstMatch(krcContent);
      if (langMatch == null) return (translation: null, roma: null);
      final b64 = langMatch.group(1)!;
      // Base64 padding 修正
      final padding = '=' * ((4 - b64.length % 4) % 4);
      final decoded = utf8.decode(base64.decode(b64 + padding));
      final json = jsonDecode(decoded) as Map<String, dynamic>;
      final contentList = json['content'] as List;

      // 提取 KRC 歌词行的 startTime（所有 language 共用同一套时间戳）
      final lineTimestampRegex = RegExp(r'^\[(\d+),(\d+)\]', multiLine: true);
      final lineMatches = lineTimestampRegex.allMatches(krcContent).toList();

      /// 把指定 entry 的 lyricContent 合成为 LRC 字符串
      String? buildLrcFromEntry(Map<String, dynamic>? entry) {
        if (entry == null) return null;
        final lyricContent = entry['lyricContent'] as List;
        final lines = <String>[];
        for (final line in lyricContent) {
          if (line is List && line.isNotEmpty) {
            // ★ 修复根因 B：多元素数组用空格拼接，而非 line.first
            // 翻译: ["而他的苍老感"] → "而他的苍老感"
            // 罗马音: ["yi","er","ta"] → "yi er ta"
            lines.add(line.map((e) => e.toString()).join(' '));
          } else {
            lines.add('');
          }
        }

        // 按 startTime 合成 LRC
        final sb = StringBuffer();
        final count = lineMatches.length < lines.length
            ? lineMatches.length
            : lines.length;
        for (int i = 0; i < count; i++) {
          final startMs = int.parse(lineMatches[i].group(1)!);
          final text = lines[i].trim();
          if (text.isEmpty) continue;
          final mm = (startMs ~/ 60000).toString().padLeft(2, '0');
          final ss = ((startMs % 60000) ~/ 1000).toString().padLeft(2, '0');
          final xx = ((startMs % 1000) ~/ 10).toString().padLeft(2, '0');
          sb.writeln('[$mm:$ss.$xx]$text');
        }
        final result = sb.toString();
        return result.isEmpty ? null : result;
      }

      // 收集所有条目，按数组结构分类：
      // - 单元素数组（整行）→ 翻译
      // - 多元素数组（按字/词拆分）→ 罗马音/拟声词
      // 不依赖字符特征：汉字拟声词也含 CJK，与真正翻译混淆；
      // 而数组结构（单元素 vs 多元素）与酷狗数据标注一致（见方法上方注释），
      // 且天然兼容"汉字拟声词 + 拉丁罗马音"混杂情况（两者都是多元素数组，归入 roma），
      // 与每个元素是汉字还是拉丁词无关
      Map<String, dynamic>? translationEntry;
      Map<String, dynamic>? romaEntry;
      for (final e in contentList) {
        final entry = e as Map<String, dynamic>;
        final lc = entry['lyricContent'] as List;
        // 任一行是多元素数组 → 按字/词拆分风格 → 拟声词/罗马音
        final isSyllableStyle = lc.any(
          (line) => line is List && line.length > 1,
        );
        if (isSyllableStyle) {
          romaEntry ??= entry;
        } else if (lc.any((line) => line is List && line.isNotEmpty)) {
          // 单元素数组（整行翻译），且非全空条目
          translationEntry ??= entry;
        }
      }

      return (
        translation: buildLrcFromEntry(translationEntry),
        roma: buildLrcFromEntry(romaEntry),
      );
    } catch (_) {
      return (translation: null, roma: null);
    }
  }

  // ==================== Comment ====================

  Future<KugouCommentList?> getComments(
    String hash, {
    String? albumAudioId,
    int page = 1,
    int pagesize = 30,
  }) async {
    // /comment/music 接口需要 mixsongid（即 album_audio_id）
    // hash 作为备选标识，实际评论拉取依赖 mixsongid
    final params = <String, dynamic>{
      'mixsongid': albumAudioId ?? hash,
      'page': page,
      'pagesize': pagesize,
      'show_classify': 1,
      'show_hotword_list': 1,
    };
    final json = await _get(
      KugouEndpoints.commentMusic,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 获取歌曲评论「最热」列表（按点赞数全局降序）。
  ///
  /// [childrenId] 为评论区 id，取 [KugouCommentList.childrenId]（/comment/music
  /// 响应顶层的 childrenid）或评论项的 [KugouComment.specialId]。上游不接受用
  /// mixsongid 代替，缺少它会返回「参数错误」。
  ///
  /// 与 [getComments]（cmtlist，加权混排、与点赞数无关）是两个不同的列表，
  /// 但不返回歌手评论/精彩评论，那两个列表仍需 [getComments]。
  Future<KugouCommentList?> getToplikedComments(
    String childrenId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    if (childrenId.isEmpty) return null;
    final json = await _get(
      KugouEndpoints.commentMusicTopliked,
      queryParameters: {
        'childrenid': childrenId,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouCommentList?> getCommentsByClassify(
    String hash, {
    String? classify,
    int page = 1,
    int pagesize = 20,
  }) async {
    final params = <String, dynamic>{
      'hash': hash,
      'page': page,
      'pagesize': pagesize,
    };
    if (classify != null) params['classify'] = classify;
    final json = await _get(
      KugouEndpoints.commentMusicClassify,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouCommentList?> getCommentsByHotword(
    String hash, {
    String? hotword,
    int page = 1,
  }) async {
    final params = <String, dynamic>{'hash': hash, 'page': page};
    if (hotword != null) params['hotword'] = hotword;
    final json = await _get(
      KugouEndpoints.commentMusicHotword,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 获取楼层评论（楼中楼回复），按时间倒序返回（新的在前）。
  ///
  /// [specialId] 歌曲对应的 special_id（从评论数据中获取）
  /// [tid] 评论 ID
  /// [mixSongId] 歌曲 ID
  /// [code] 评论 code（部分接口返回），同时决定走歌曲还是歌单/专辑的楼层接口
  /// [pagesize] 上游硬上限为 50，传更大的值会被静默截断成 50
  Future<KugouCommentList?> getFloorComments({
    required String specialId,
    required String tid,
    String? mixSongId,
    String? code,
    int page = 1,
    int pagesize = 50,
  }) async {
    if (specialId.isEmpty || tid.isEmpty) return null;
    final params = <String, dynamic>{
      'special_id': specialId,
      'tid': tid,
      'page': page,
      'pagesize': pagesize,
    };
    if (mixSongId != null && mixSongId.isNotEmpty) {
      params['mixsongid'] = mixSongId;
    }
    if (code != null && code.isNotEmpty) {
      params['code'] = code;
    }
    final json = await _get(
      KugouEndpoints.commentFloor,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouCommentList?> getPlaylistComments(
    String specialId, {
    int page = 1,
  }) async {
    final json = await _get(
      KugouEndpoints.commentPlaylist,
      queryParameters: {'id': specialId, 'page': page},
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouCommentList?> getAlbumComments(
    String albumId, {
    int page = 1,
  }) async {
    final json = await _get(
      KugouEndpoints.commentAlbum,
      queryParameters: {'id': albumId, 'page': page},
    );
    if (json == null) return null;
    try {
      return KugouCommentList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  // ---- 评论发送（写接口） ----
  //
  // 三条硬约束（对齐参考实现 KuGouMusicApi 的写侧语义）：
  // 1. 参数一律走 queryParameters——Rust 侧模块读的是扁平 query 键，JSON body 会被
  //    放进 params.body，模块读不到；
  // 2. noCache: true——服务器对 200 响应有 120s 缓存，发送结果不得复用；
  // 3. **绝不自动重试**：发布成功会产生真实公开内容，重试可能重复发布。

  /// 发送歌曲顶层评论（评论池 code = fc4be…，与歌曲弹幕池无关）。
  ///
  /// [mixsongid] 与 [specialId] 至少传一个；只传 [mixsongid] 时服务端会先查一次
  /// 歌曲评论以解析 special_id 与歌曲名称。[name] 通常不必传。
  Future<CommentSendResult> sendSongComment({
    required String content,
    String? mixsongid,
    String? specialId,
    String? name,
  }) async {
    final json = await _post(
      KugouEndpoints.commentMusicSend,
      queryParameters: compactQueryParams({
        'content': content,
        'mixsongid': mixsongid,
        'special_id': specialId,
        'name': name,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  /// 发送楼层回复（底层 `commentsv2/reply`，不是顶层评论的 `commentsv3/add`）。
  ///
  /// [specialId] 为评论资源 `special_child_id`；[tid] 为楼层所属顶层评论 id；
  /// [resourceType] 为 `song` / `album` / `playlist`；回复顶层评论时不要传 [pid]
  /// （服务端按 pid==0 置 `is_t=1`）。
  Future<CommentSendResult> sendFloorReply({
    required String specialId,
    required String tid,
    required String content,
    String resourceType = 'song',
    String? code,
    String? pid,
    String? mixsongid,
    String? name,
    String? replyUserName,
    String? replyContent,
  }) async {
    final json = await _post(
      KugouEndpoints.commentFloorSend,
      queryParameters: compactQueryParams({
        'special_id': specialId,
        'tid': tid,
        'content': content,
        'resource_type': resourceType,
        'code': code,
        'pid': pid,
        'mixsongid': mixsongid,
        'name': name,
        'reply_user_name': replyUserName,
        'reply_content': replyContent,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  /// 发送歌单顶层评论。[id] 为歌单 global_collection_id。
  Future<CommentSendResult> sendPlaylistComment({
    required String id,
    required String content,
    String? name,
  }) async {
    final json = await _post(
      KugouEndpoints.commentPlaylistSend,
      queryParameters: compactQueryParams({
        'id': id,
        'content': content,
        'name': name,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  /// 发送专辑顶层评论。[id] 为专辑 id。
  Future<CommentSendResult> sendAlbumComment({
    required String id,
    required String content,
    String? name,
  }) async {
    final json = await _post(
      KugouEndpoints.commentAlbumSend,
      queryParameters: compactQueryParams({
        'id': id,
        'content': content,
        'name': name,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  /// 删除自己在歌曲、专辑或歌单评论池中的评论（底层 `commentsv2/delcomment`）。
  ///
  /// [cid] 为评论列表返回的评论 id；[specialId] 必须取列表项的 `special_child_id`
  /// （**不要**用发送评论响应里的 `special_id`）；只传 [mixsongid] 时服务端会先
  /// 查一次歌曲评论自动反查 special_id，最可靠。删除楼中楼回复时必须传 [tid]
  /// （所属顶层评论 id）。
  ///
  /// 与发送接口同样的硬约束：不自动重试（删除成功不可撤销）。
  Future<CommentSendResult> deleteComment({
    required String cid,
    String? mixsongid,
    String? specialId,
    String? tid,
    String resourceType = 'song',
    String? code,
  }) async {
    final json = await _post(
      KugouEndpoints.commentMusicDel,
      queryParameters: compactQueryParams({
        'cid': cid,
        'mixsongid': mixsongid,
        'special_id': specialId,
        'tid': tid,
        'resource_type': resourceType,
        'code': code,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  // ==================== Playlist ====================

  Future<KugouPlaylistCategory?> getPlaylist({
    String? categoryId,
    int page = 1,
  }) async {
    final params = <String, dynamic>{'page': page};
    if (categoryId != null) params['category_id'] = categoryId;

    final json = await _get(
      KugouEndpoints.topPlaylist,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      return KugouPlaylistCategory.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouPlaylistBrief>?> getPlaylistDetail(String ids) async {
    final json = await _post(KugouEndpoints.playlistDetail, data: {'ids': ids});
    if (json == null) return null;
    try {
      final data = json['data'];
      if (data is List) {
        return data
            .map((e) => KugouPlaylistBrief.fromJson(e as Map<String, dynamic>))
            .toList();
      }
      return [];
    } catch (e) {
      return null;
    }
  }

  Future<KugouPlaylistSongs?> getPlaylistSongs(
    String globalCollectionId, {
    int page = 1,
    int pagesize = 30,
    bool noCache = false,
  }) async {
    final params = <String, dynamic>{
      'global_collection_id': globalCollectionId,
      'page': page,
      'pagesize': pagesize,
    };
    final json = await _get(
      KugouEndpoints.playlistTrackAll,
      queryParameters: params,
      noCache: noCache,
    );
    if (json == null) return null;
    try {
      return KugouPlaylistSongs.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouPlaylistSongs?> getPlaylistSongsByListid({
    required String listid,
    int page = 1,
    int pagesize = 30,
    bool noCache = false,
  }) async {
    final params = <String, dynamic>{
      'listid': listid,
      'page': page,
      'pagesize': pagesize,
    };
    final json = await _get(
      KugouEndpoints.playlistTrackAllNew,
      queryParameters: params,
      noCache: noCache,
    );
    if (json == null) return null;
    try {
      return KugouPlaylistSongs.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getPlaylistSimilar(String id) async {
    return await _get(
      KugouEndpoints.playlistSimilar,
      queryParameters: {'ids': id},
    );
  }

  Future<Map<String, dynamic>?> getPlaylistEffect() async {
    return await _get(KugouEndpoints.playlistEffect);
  }

  Future<Map<String, dynamic>?> getPlaylistTags() async {
    return await _get(KugouEndpoints.playlistTags);
  }

  // ==================== Sheet (曲谱) ====================

  /// 歌曲曲谱列表（匿名可用）。参数为 album_audio_id（即 MixSongID）。
  /// [instruments] 曲谱类型：1 吉他 / 2 尤克里里 / 3 钢琴 / 4 简谱。
  /// [level] 难度：吉他（1 进阶 / 2 基础 / 0 中级），尤克里里/钢琴（0 基础 / 1 进阶），
  /// 简谱（0 基础）。
  ///
  /// 注意后端读的是 `album_audio_id`（上游 sheet_song.js 的 paramsMap），
  /// 历史实现误传 `id` 导致上游永远查不到数据。
  Future<Map<String, dynamic>?> getSheetSong(
    String albumAudioId, {
    int instruments = 1,
    int level = 0,
  }) async {
    return await _get(
      KugouEndpoints.sheetSong,
      queryParameters: {
        'album_audio_id': albumAudioId,
        'instruments': instruments,
        'level': level,
      },
    );
  }

  /// 曲谱详情（需登录）。返回谱面文件名等元数据，谱面渲染用列表项的
  /// `jump_url`（酷狗官方 H5 渲染页）。
  Future<Map<String, dynamic>?> getSheetDetail(String id) async {
    return await _get(KugouEndpoints.sheetDetail, queryParameters: {'id': id});
  }

  /// 曲谱广场（推荐曲谱，匿名可用）。
  Future<Map<String, dynamic>?> getSheetExplore({
    int page = 1,
    int pagesize = 30,
    int instruments = 1,
    int level = 0,
    int tagid = 0,
  }) async {
    return await _get(
      KugouEndpoints.sheetExplore,
      queryParameters: {
        'page': page,
        'pagesize': pagesize,
        'instruments': instruments,
        'level': level,
        'tagid': tagid,
      },
    );
  }

  /// 曲谱排行榜（匿名可用）。
  Future<Map<String, dynamic>?> getSheetRank({
    int page = 1,
    int pagesize = 30,
    int instruments = 1,
    int level = 0,
  }) async {
    return await _get(
      KugouEndpoints.sheetRank,
      queryParameters: {
        'page': page,
        'pagesize': pagesize,
        'instruments': instruments,
        'level': level,
      },
    );
  }

  /// 曲谱标签（匿名可用），返回的 tagid 传给 [getSheetExplore]。
  Future<Map<String, dynamic>?> getSheetTags() async {
    return await _get(KugouEndpoints.sheetTags);
  }

  // ==================== Theme ====================

  Future<Map<String, dynamic>?> getThemeMusic() async {
    return await _get(KugouEndpoints.themeMusic);
  }

  Future<Map<String, dynamic>?> getThemeMusicDetail(String id) async {
    return await _get(
      KugouEndpoints.themeMusicDetail,
      queryParameters: {'id': id},
    );
  }

  Future<Map<String, dynamic>?> getThemePlaylist() async {
    return await _get(KugouEndpoints.themePlaylist);
  }

  Future<Map<String, dynamic>?> getThemePlaylistTrack(String id) async {
    return await _get(
      KugouEndpoints.themePlaylistTrack,
      queryParameters: {'id': id},
    );
  }

  // ==================== Rank ====================

  Future<KugouRankList?> getRankList({int withsong = 1}) async {
    final json = await _get(
      KugouEndpoints.rankList,
      queryParameters: {'withsong': withsong},
    );
    if (json == null) return null;
    try {
      return KugouRankList.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getRankTop() async {
    return await _get(KugouEndpoints.rankTop);
  }

  Future<Map<String, dynamic>?> getRankVol(String rankId) async {
    return await _get(
      KugouEndpoints.rankVol,
      queryParameters: {'rankid': rankId},
    );
  }

  Future<Map<String, dynamic>?> getRankInfo(String rankId) async {
    return await _get(
      KugouEndpoints.rankInfo,
      queryParameters: {'rankid': rankId},
    );
  }

  Future<List<KugouSongDetail>?> getRankAudio({
    required String rankId,
    int rankCid = 0,
    int page = 1,
    int pagesize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.rankAudio,
      queryParameters: {
        'rankid': rankId,
        'rank_cid': rankCid,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list =
          data['songlist'] ??
          data['list'] ??
          data['songs'] ??
          data['info'] ??
          [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  // ==================== Everyday ====================

  Future<List<KugouSongDetail>?> getRecommendDaily() async {
    final json = await _get(KugouEndpoints.everydayRecommend);
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list =
          data['song_list'] ??
          data['songs'] ??
          data['list'] ??
          data['info'] ??
          [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getEverydayHistory() async {
    return await _get(KugouEndpoints.everydayHistory);
  }

  Future<Map<String, dynamic>?> getEverydayStyleRecommend() async {
    return await _get(KugouEndpoints.everydayStyleRecommend);
  }

  // ==================== Top ====================

  Future<Map<String, dynamic>?> getTopAlbum({int page = 1}) async {
    return await _get(KugouEndpoints.topAlbum, queryParameters: {'page': page});
  }

  /// 新歌速递（/top/song）。[type] 即上游 rank_id（21608 = 新歌速递），
  /// 服务端按 page/pagesize 分页并原样回传上游 JSON。
  ///
  /// 上游响应形态是 `{status, error_code, data: [ <song>... ]}`——**data 本身就是数组**
  /// （EchoMusic 实测确认，与本仓 `/home/discover` 同一套结构），所以直接交给
  /// [parseHomeDiscoverSongs] 的防御式解析，不再在这里另写一条候选链。
  Future<List<KugouSongDetail>?> getTopSong({
    int page = 1,
    int type = 21608,
    int pagesize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.topSong,
      queryParameters: {'page': page, 'type': type, 'pagesize': pagesize},
    );
    if (json == null) return null;
    final songs = parseHomeDiscoverSongs(json);
    if (songs.isEmpty) {
      // ignore: avoid_print
      debugPrint(
        '[topSong] empty keys=${json.keys.toList()} dataType=${json['data'].runtimeType}',
      );
    }
    return songs;
  }

  // ==================== Yueku ====================

  Future<Map<String, dynamic>?> getYueku() async {
    return await _get(KugouEndpoints.yueku);
  }

  Future<Map<String, dynamic>?> getYuekuBanner() async {
    return await _get(KugouEndpoints.yuekuBanner);
  }

  Future<Map<String, dynamic>?> getYuekuFm() async {
    return await _get(KugouEndpoints.yuekuFm);
  }

  // ==================== IP (Edit Picks) ====================

  /// 编辑精选主列表（/top/ip → musicadservice 每日推荐）。
  Future<Map<String, dynamic>?> getIpHome() async {
    return await _get(KugouEndpoints.topIp);
  }

  /// 编辑精选数据（/ip → /openapi/v1/ip/{type}）。
  /// [type] 支持 audios / albums / videos / author_list，非法值回退 audios。
  Future<Map<String, dynamic>?> getIpData(
    String id, {
    String type = 'audios',
    int page = 1,
    int pagesize = 30,
  }) async {
    final safeType =
        ['audios', 'albums', 'videos', 'author_list'].contains(type)
        ? type
        : 'audios';
    return await _get(
      KugouEndpoints.ip,
      queryParameters: {
        'id': id,
        'type': safeType,
        'page': page,
        'pagesize': pagesize,
      },
    );
  }

  Future<Map<String, dynamic>?> getIpDateil() async {
    return await _get(KugouEndpoints.ipDateil);
  }

  /// 编辑精选歌单（/ip/playlist → /ocean/v6/pubsongs/list_info_for_ip）。
  Future<Map<String, dynamic>?> getIpPlaylist(
    String id, {
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.ipPlaylist,
      queryParameters: {'id': id, 'page': page, 'pagesize': pagesize},
    );
  }

  Future<Map<String, dynamic>?> getIpZone() async {
    return await _get(KugouEndpoints.ipZone);
  }

  /// 编辑精选专区详情（/ip/zone/home），query 参数名 `id` 与服务端一致。
  Future<Map<String, dynamic>?> getIpZoneHome(String id) async {
    return await _get(KugouEndpoints.ipZoneHome, queryParameters: {'id': id});
  }

  // ==================== FM (Radio) ====================

  Future<Map<String, dynamic>?> getFmRecommend() async {
    return await _get(KugouEndpoints.fmRecommend);
  }

  Future<Map<String, dynamic>?> getFmClass() async {
    return await _get(KugouEndpoints.fmClass);
  }

  Future<Map<String, dynamic>?> getFmImage() async {
    return await _get(KugouEndpoints.fmImage);
  }

  Future<Map<String, dynamic>?> getFmSongs(
    String fmId, {
    int fmtype = 2,
    int offset = 0,
    int size = 30,
  }) async {
    return await _get(
      KugouEndpoints.fmSongs,
      queryParameters: {
        'fmid': fmId,
        'fmtype': fmtype,
        'offset': offset,
        'size': size,
      },
    );
  }

  // ==================== Personal FM ====================

  /// [noCache] 供「同一游标要下一批」的续播场景使用：本地服务端的 apicache 按
  /// URL 缓存，而 [_onRequest] 只在 noCache 时才加 bypass 头和 t= 戳（登录态在
  /// L183 设的那份 bypass 头会被 L207-209 的 else 分支删掉），否则同参数请求
  /// 会被原样回放，续播拿到的永远是同一批歌。
  ///
  /// [curMark] / [playtime] / [isOverplay] 是反馈参数（上游
  /// POST /v2/personal_recommend）：红心与取消红心要带 [curMark]，播放完成回报
  /// 要带已播秒数 [playtime] 和 [isOverplay]。三者为 null 时**完全不进 query**，
  /// 与不传等价，老调用方不受影响。
  /// `remain_songcnt` 刻意不上送：上游文档写该值大于 4 时服务端不再返回推荐。
  ///
  /// [hashLikeList] 为当前会话已红心歌曲的 hash 列表（最近红心在前）；非空时
  /// 序列化为 JSON 数组放进 `hash_like_list`（Rust `fm.rs` 的 `json_param` 会
  /// 解析数组并按 `-` 拼接后上报上游），供服务端校正推荐与「不喜欢」反馈。
  Future<List<KugouSongDetail>?> getPersonalFm({
    String? mode,
    int? songPoolId,
    String? hash,
    String? songId,
    String? action,
    String? curMark,
    int? playtime,
    bool? isOverplay,
    List<String>? hashLikeList,
    bool noCache = false,
  }) async {
    final params = <String, dynamic>{};
    if (mode != null) params['mode'] = mode;
    if (songPoolId != null) params['song_pool_id'] = songPoolId.toString();
    if (hash != null) params['hash'] = hash;
    if (songId != null) params['songid'] = songId;
    if (action != null) params['action'] = action;
    if (curMark != null) params['cur_mark'] = curMark;
    if (playtime != null) params['playtime'] = playtime.toString();
    if (isOverplay != null) params['is_overplay'] = isOverplay ? '1' : '0';
    if (hashLikeList != null && hashLikeList.isNotEmpty) {
      params['hash_like_list'] = jsonEncode(hashLikeList);
    }

    final json = await _get(
      KugouEndpoints.personalFm,
      queryParameters: params,
      noCache: noCache,
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list =
          data['song_list'] ??
          data['songs'] ??
          data['list'] ??
          data['info'] ??
          [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  /// 私人 FM 行为回报（红心 / 垃圾桶 / 播放完成等），参数与 [getPersonalFm] 同一套
  /// 装配，只是语义上分开：调用方不要把一次反馈当成「换一批列表」。
  ///
  /// **强制 noCache**：[_onRequest] 的 noCache 分支之外会**删掉** x-apicache-bypass
  /// 头（登录态设的那份也一样被删），只有 extra['noCache'] == true 才保留 bypass
  /// 并追加 t= 戳；而本地服务端按 URL 缓存成功响应 120s（rust/src/server.rs 的
  /// apicache）。不带 noCache 的话同参数的反馈会被缓存直接回放，根本到不了上游。
  ///
  /// 返回值原样透传：`garbage` 会带回替换批次，`click_red` 一类调用方直接忽略。
  Future<List<KugouSongDetail>?> reportPersonalFmAction({
    required String action,
    String? mode,
    int? songPoolId,
    String? hash,
    String? songId,
    String? curMark,
    int? playtime,
    bool isOverplay = false,
    List<String>? hashLikeList,
  }) {
    return getPersonalFm(
      mode: mode,
      songPoolId: songPoolId,
      hash: hash,
      songId: songId,
      action: action,
      curMark: curMark,
      playtime: playtime,
      isOverplay: isOverplay,
      hashLikeList: hashLikeList,
      noCache: true,
    );
  }

  // ==================== Home ====================

  /// 首页「刷歌」推荐（/home/discover → POST /homediscoverrec/v1/client/home_discover_rec）。
  ///
  /// 这个接口**没有 page/offset 参数**，唯一的翻页依据是 [todayPlayNum]（今日已播
  /// 歌曲数，服务端拿它排除已推过的歌）。所以「刷到第几」是调用方的责任：把已消费
  /// 的歌曲总数原样传进来，列表才能一直往下走。
  ///
  /// [page] 是给无限滚动预留的探针位（上游文档没有它），为 null 时根本不会出现在
  /// query 里，因此不传与传 null 完全等价。
  ///
  /// [noCache] 的理由与 [getPersonalFm] 相同且更硬：滑动与播放补货每一批的参数都
  /// 不同，apicache 虽按 URL 缓存、命中率不高，但一旦命中就会把同一批歌原样回放，
  /// 表现为「滑到底部反复给同一首歌」。留空则按默认 5 分钟 TTL 走。
  Future<List<KugouSongDetail>?> getHomeDiscover({
    int pagesize = 4,
    int todayPlayNum = 0,
    String recallType = 'song',
    int? page,
    bool noCache = false,
  }) async {
    final params = <String, dynamic>{
      'pagesize': pagesize,
      'today_play_num': todayPlayNum,
      'recall_type': recallType,
    };
    if (page != null) params['page'] = page;

    final json = await _get(
      KugouEndpoints.homeDiscover,
      queryParameters: params,
      noCache: noCache,
    );
    if (json == null) return null;
    return _completeHomeDiscoverDetails(parseHomeDiscoverSongs(json));
  }

  /// 刷歌推荐只给歌手名；按发行编号一次补齐 ID，不用同名搜索猜版本。
  Future<List<KugouSongDetail>> _completeHomeDiscoverDetails(
    List<KugouSongDetail> songs,
  ) async {
    bool missing(String? id) => id == null || id.isEmpty || id == '0';
    final ids = songs
        .where((s) => missing(s.artistId) || missing(s.albumId))
        .map((s) => s.albumAudioId)
        .whereType<String>()
        .where((id) => (int.tryParse(id) ?? 0) > 0)
        .toSet();
    if (ids.isEmpty) return songs;
    final json = await _get(
      KugouEndpoints.krmAudio,
      queryParameters: {
        'album_audio_id': ids.join(','),
        'fields': 'album_info,base,authors.base',
      },
    );
    final data = json?['data'];
    if (data is! List) return songs;
    final details = <String, KugouSongDetail>{};
    for (final entry in data) {
      if (entry is! Map<String, dynamic>) continue;
      try {
        final authors = entry['authors'];
        final detail = KugouSongDetail.fromJson({
          ...entry,
          if (authors is List)
            'authors': [
              for (final author in authors)
                if (author is Map) author['base'] ?? author,
            ],
        });
        final id = detail.albumAudioId;
        if (id != null && ids.contains(id)) details[id] = detail;
      } catch (_) {
        // 单条元数据损坏不能丢掉可播放的推荐。
      }
    }
    return songs.map((song) {
      final detail = details[song.albumAudioId];
      if (detail == null) return song;
      return song.copyWith(
        albumId: missing(song.albumId) ? detail.albumId : null,
        artistId: missing(song.artistId) ? detail.artistId : null,
        // 刷歌推荐只给歌手名：krm 详情里的 authors.base 带齐每位歌手的
        // id + 名，必须一并带回，否则多歌手菜单的第二/三位歌手只能退回
        // 同名搜索（如 Chevy 的搜索首位是 "chevy rockets"，会跳错歌手）。
        artistCredits: detail.artistCredits.isNotEmpty
            ? detail.artistCredits
            : null,
      );
    }).toList();
  }

  // ==================== Scene ====================

  /// 场景音乐列表（/scene/lists → GET /scene/v1/scene/list）。
  Future<Map<String, dynamic>?> getSceneLists() async {
    return await _get(KugouEndpoints.sceneLists);
  }

  /// 场景音乐推荐（/scene/music → POST /genesisapi/v1/scene_music/rec_music）。
  /// 仅供发现页「场景音乐」横滑区块使用。
  Future<Map<String, dynamic>?> getSceneMusic() async {
    return await _get(KugouEndpoints.sceneMusic);
  }

  /// 场景音乐详情：场景下的模块列表（/scene/module?id=scene_id）。
  Future<Map<String, dynamic>?> getSceneModule(String sceneId) async {
    return await _get(
      KugouEndpoints.sceneModule,
      queryParameters: {'id': sceneId},
    );
  }

  /// 场景音乐讨论区（/scene/lists/v2?id=scene_id）。
  /// [sort] 支持 rec（推荐）/ hot（热门）/ new（最新）。
  Future<Map<String, dynamic>?> getSceneListsV2(
    String sceneId, {
    int page = 1,
    int pagesize = 30,
    String sort = 'rec',
  }) async {
    return await _get(
      KugouEndpoints.sceneListsV2,
      queryParameters: {
        'id': sceneId,
        'page': page,
        'pagesize': pagesize,
        'sort': sort,
      },
    );
  }

  /// 场景音乐模块 Tag（/scene/module/info?id=scene_id&module_id=module_id）。
  Future<Map<String, dynamic>?> getSceneModuleInfo({
    required String sceneId,
    required String moduleId,
  }) async {
    return await _get(
      KugouEndpoints.sceneModuleInfo,
      queryParameters: {'id': sceneId, 'module_id': moduleId},
    );
  }

  /// 场景音乐歌单列表（/scene/collection/list?tag_id=tag_id）。
  Future<Map<String, dynamic>?> getSceneCollectionList(
    String tagId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.sceneCollectionList,
      queryParameters: {'tag_id': tagId, 'page': page, 'pagesize': pagesize},
    );
  }

  /// 场景音乐视频列表（/scene/video/list?tag_id=tag_id）。
  Future<Map<String, dynamic>?> getSceneVideoList(
    String tagId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.sceneVideoList,
      queryParameters: {'tag_id': tagId, 'page': page, 'pagesize': pagesize},
    );
  }

  /// 场景音乐音乐列表（/scene/audio/list?id=scene_id&module_id=module_id&tag=tag_id）。
  Future<Map<String, dynamic>?> getSceneAudioList({
    required String sceneId,
    required String moduleId,
    required String tag,
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.sceneAudioList,
      queryParameters: {
        'id': sceneId,
        'module_id': moduleId,
        'tag': tag,
        'page': page,
        'pagesize': pagesize,
      },
    );
  }

  // ==================== Artist ====================

  Future<Map<String, dynamic>?> getSingerList({int page = 1}) async {
    return await _get(
      KugouEndpoints.singerList,
      queryParameters: {'page': page},
    );
  }

  Future<KugouArtistDetail?> getArtistDetail(String artistId) async {
    final json = await _get(
      KugouEndpoints.artistDetail,
      queryParameters: {'id': artistId},
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      return KugouArtistDetail.fromJson(data);
    } catch (e) {
      debugPrint('[ArtistDetail] parse error: $e');
      return null;
    }
  }

  Future<KugouArtistAlbums?> getArtistAlbums(
    String artistId, {
    int page = 1,
    int pagesize = 30,
    String sort = 'hot',
    bool noCache = false,
  }) async {
    // Rust /artist/albums 取的是 q["id"]，传 singerid 会被当成空 author_id
    final query = <String, dynamic>{
      'id': artistId,
      'page': page,
      'pagesize': pagesize,
    };
    if (sort.isNotEmpty) {
      query['sort'] = sort;
    }
    final json = await _get(
      KugouEndpoints.artistAlbums,
      queryParameters: query,
      noCache: noCache,
    );
    if (json == null) {
      // ignore: avoid_print
      debugPrint('[ArtistAlbumDebug] response null, query=$query');
      return null;
    }
    try {
      return KugouArtistAlbums.fromJson(json);
    } catch (e) {
      // ignore: avoid_print
      debugPrint('[ArtistAlbumDebug] parse error: $e');
      return null;
    }
  }

  Future<KugouArtistAudios?> getArtistAudios(
    String artistId, {
    int page = 1,
    int pagesize = 30,
    String sort = 'hot',
    bool noCache = false,
  }) async {
    final query = <String, dynamic>{
      'id': artistId,
      'page': page,
      'pagesize': pagesize,
    };
    if (sort.isNotEmpty) {
      query['sort'] = sort;
    }
    final json = await _get(
      KugouEndpoints.artistAudios,
      queryParameters: query,
      noCache: noCache,
    );
    if (json == null) return null;
    try {
      return KugouArtistAudios.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<KugouArtistVideos?> getArtistVideos(
    String artistId, {
    int page = 1,
    int pagesize = 30,
    String tag = 'all',
    bool noCache = false,
  }) async {
    // Rust /artist/videos 同样只认 q["id"]；tag 缺省 all 时上游 tag_idx 为空
    final query = <String, dynamic>{
      'id': artistId,
      'page': page,
      'pagesize': pagesize,
      'tag': tag,
    };
    final json = await _get(
      KugouEndpoints.artistVideos,
      queryParameters: query,
      noCache: noCache,
    );
    if (json == null) {
      // ignore: avoid_print
      debugPrint('[ArtistMvDebug] response null, query=$query');
      return null;
    }
    try {
      return KugouArtistVideos.fromJson(json);
    } catch (e) {
      // ignore: avoid_print
      debugPrint('[ArtistMvDebug] parse error: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> followArtist(String artistId) async {
    return await _post(
      KugouEndpoints.artistFollow,
      queryParameters: {'id': artistId},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> unfollowArtist(String artistId) async {
    return await _post(
      KugouEndpoints.artistUnfollow,
      queryParameters: {'id': artistId},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getFollowNewsongs() async {
    return await _get(KugouEndpoints.artistFollowNewsongs);
  }

  // ==================== Video / MV ====================

  /// 根据 album_audio_id/MixSongID 获取歌曲对应的 MV。
  /// 对应服务端 `/kmr/audio/mv`，上游 openapi.kugou.com。
  /// 注意：服务端模块从 query 参数读取 album_audio_id（见 server.js:458），
  /// 故客户端必须用 GET + query 传递，不能用 POST body。
  /// 返回 [MvInfo]，[MvInfo.hasMv] 为 false 表示该歌曲无 MV。
  Future<MvInfo?> getMvByAlbumAudioId(
    String albumAudioId, {
    String fields = '',
  }) async {
    if (albumAudioId.isEmpty) return null;
    final json = await _get(
      KugouEndpoints.kmrAudioMv,
      queryParameters: {'album_audio_id': albumAudioId, 'fields': fields},
    );
    if (json == null) {
      debugPrint(
        '[getMvByAlbumAudioId] response null for album_audio_id=$albumAudioId',
      );
      return null;
    }
    debugPrint('[getMvByAlbumAudioId] response: $json');
    try {
      // 真实响应：{ data: [[ {video_id, mv_name, ...}, ... ]], status, err_code }
      // data 是二维数组：外层按 album_audio_id 分组，内层是该歌曲的多个 MV 版本。
      final data = json['data'];
      if (data is List && data.isNotEmpty) {
        final first = data.first;
        // 二维数组：first 是 [ {mv1}, {mv2}, ... ]
        if (first is List && first.isNotEmpty) {
          final mv = first.first;
          if (mv is Map<String, dynamic>) {
            return MvInfo.fromJson(mv);
          }
          return null;
        }
        // 一维数组兜底：first 是 {mv1}
        if (first is Map<String, dynamic>) {
          return MvInfo.fromJson(first);
        }
        return null;
      }
      if (data is Map<String, dynamic>) {
        return MvInfo.fromJson(data);
      }
      return MvInfo.fromJson(json);
    } catch (e) {
      debugPrint('[getMvByAlbumAudioId] parse error: $e');
      return null;
    }
  }

  /// 获取视频详情（含多清晰度 hash）。
  /// 对应服务端 `/video/detail`，上游 kmr.service.kugou.com。
  /// show_resolution=1 在服务端模块内硬编码（video_detail.js:21），客户端无需传。
  /// 服务端从 query 读取 id，故客户端用 GET + query。
  Future<MvDetail?> getVideoDetail(String mvId) async {
    if (mvId.isEmpty) return null;
    final json = await _get(
      KugouEndpoints.videoDetail,
      queryParameters: {'id': mvId},
    );
    if (json == null) return null;
    try {
      // 响应结构：{ data: [ {video_id, title, sv:[...], ...} ] } 或 { data: {...} }
      final data = json['data'];
      if (data is List && data.isNotEmpty) {
        final first = data.first;
        if (first is Map<String, dynamic>) {
          return MvDetail.fromJson(first, mvId);
        }
        return null;
      }
      if (data is Map<String, dynamic>) {
        return MvDetail.fromJson(data, mvId);
      }
      return MvDetail.fromJson(json, mvId);
    } catch (e) {
      debugPrint('[getVideoDetail] parse error: $e');
      return null;
    }
  }

  /// 根据 视频 hash 获取视频播放地址。
  /// 对应服务端 `/video/url`（GET），上游 trackermv.kugou.com。
  Future<String?> getVideoUrl(String hash) async {
    if (hash.isEmpty) return null;
    final json = await _get(
      KugouEndpoints.videoUrl,
      queryParameters: {'hash': hash},
    );
    if (json == null) return null;
    try {
      // 真实响应：{ data: { "<hash_lower>": { downurl, backupdownurl, filesize } } }
      // 注意：MV 视频 CDN（如 fsmvpc.tx.kugou.com）仅支持 HTTP，不支持 HTTPS，
      // 不能做 http→https 转换（会 Source error）。明文由 network_security_config
      // 按域名精确放行，故这里保持返回原始 downurl。
      final data = json['data'];
      if (data is Map<String, dynamic>) {
        // 优先用 hash 小写匹配 key
        final key = hash.toLowerCase();
        final entry = data[key];
        if (entry is Map<String, dynamic>) {
          return entry['downurl'] as String?;
        }
        // 兜底：取第一个 entry
        if (data.values.isNotEmpty) {
          final first = data.values.first;
          if (first is Map<String, dynamic>) {
            return first['downurl'] as String?;
          }
        }
      }
      return null;
    } catch (e) {
      debugPrint('[getVideoUrl] parse error: $e');
      return null;
    }
  }

  // ============ MV 音频兜底（对齐 EchoMusic stores/player/mvAudio.ts） ============

  /// 解析 `/kmr/audio/mv` 响应为 MV 候选列表（纯函数，便于单测）。
  ///
  /// 响应结构：`data` 为二维数组，`data[0]` 是该歌曲的多个 MV 版本记录。
  /// 兼容一维数组 / 单对象形态。片源来自记录内 `h265`/`h264`/`mkv` 编码映射。
  static List<MvCandidate> parseMvCandidates(Map<String, dynamic> json) {
    int? pi(dynamic v) {
      if (v is num) return v.toInt();
      if (v is String && v.trim().isNotEmpty) return int.tryParse(v.trim());
      return null;
    }

    String? ps(dynamic v) {
      if (v is String) {
        final t = v.trim();
        return t.isEmpty ? null : t;
      }
      if (v is num) return v.toString();
      return null;
    }

    final data = json['data'];
    final List<dynamic> records;
    if (data is List && data.isNotEmpty) {
      final first = data.first;
      records = first is List ? first : data;
    } else if (data is Map) {
      records = <dynamic>[data];
    } else {
      // 无 data / data 非容器：视为无 MV（对齐 EchoMusic resolveMvRecords）
      return const <MvCandidate>[];
    }

    final result = <MvCandidate>[];
    for (final raw in records) {
      if (raw is! Map) continue;
      final record = raw.cast<String, dynamic>();
      // duration：>1000 视为毫秒，归一为秒；其余按秒
      final rawDuration = pi(record['duration']);
      final durationSeconds = rawDuration == null || rawDuration <= 0
          ? 0
          : (rawDuration > 1000 ? rawDuration ~/ 1000 : rawDuration);
      result.add(
        MvCandidate(
          videoId: ps(record['video_id'] ?? record['id']) ?? '',
          hash: ps(record['hash']),
          durationSeconds: durationSeconds,
          recommend: pi(record['is_recommend']) == 1,
          isPublish: pi(record['is_publish']),
          isUgc: pi(record['is_ugc']),
          isShort: pi(record['is_short']),
          isOther: pi(record['is_other']),
          status: pi(record['__status']),
          sources: _parseMvSources(record),
        ),
      );
    }
    return result;
  }

  /// 从单条 MV 记录收集片源（`h265`/`h264`/`mkv` 三个编码映射）。
  static List<MvSource> _parseMvSources(Map<String, dynamic> record) {
    const qualityOrder = <List<String>>[
      ['fhd', '1080P'],
      ['hd', '720P'],
      ['qhd', '540P'],
      ['sd', '432P'],
      ['ld', '270P'],
    ];
    const codecs = <List<String>>[
      ['h265', 'H.265'],
      ['h264', 'H.264'],
      ['mkv', 'MKV'],
    ];
    final sources = <MvSource>[];
    final seen = <String>{};
    for (final codec in codecs) {
      final map = record[codec[0]];
      if (map is! Map) continue;
      final codecMap = map.cast<String, dynamic>();
      for (final q in qualityOrder) {
        final rawHash = codecMap['${q[0]}_hash'];
        final hash = (rawHash is String ? rawHash.trim() : '');
        if (hash.isEmpty) continue;
        if (!seen.add(hash.toLowerCase())) continue;
        final rawSize = codecMap['${q[0]}_filesize'];
        sources.add(
          MvSource(
            hash: hash,
            label: q[1],
            codec: codec[1],
            size: rawSize is num
                ? rawSize.toInt()
                : int.tryParse(rawSize?.toString() ?? ''),
          ),
        );
      }
    }
    return sources;
  }

  /// 从候选列表中挑出最佳「曲库 MV」（纯函数）。
  ///
  /// 过滤规则对齐 EchoMusic `pickCatalogMv`：官方发布、明确非 UGC / 非平台短视频 /
  /// 非其他版本、时长 > 0、有片源；再按 `recommend` 降序取首个。
  static MvCandidate? pickCatalogMv(List<MvCandidate> candidates) {
    final eligible = candidates
        .where(
          (c) =>
              c.isPublish == 1 &&
              c.isUgc != null &&
              c.isUgc == 0 &&
              c.isShort != null &&
              c.isShort == 0 &&
              c.isOther != null &&
              c.isOther == 0 &&
              (c.status == null || c.status == 1) &&
              c.durationSeconds > 0 &&
              c.hasSources,
        )
        .toList();
    if (eligible.isEmpty) return null;
    eligible.sort(
      (a, b) => (b.recommend ? 1 : 0) - (a.recommend ? 1 : 0),
    );
    return eligible.first;
  }

  /// 按 album_audio_id 查询歌曲关联的 MV 候选列表。
  ///
  /// 与 [getMvByAlbumAudioId] 不同：本方法保留整份列表与筛选所需标记、
  /// 并请求含片源 hash 的 fields。失败返回空列表，不改动既有方法行为。
  Future<List<MvCandidate>> getMvCandidates(
    String albumAudioId, {
    String fields = 'mkv,tags,h264,h265,authors',
  }) async {
    if (albumAudioId.isEmpty) return const [];
    final json = await _get(
      KugouEndpoints.kmrAudioMv,
      queryParameters: {'album_audio_id': albumAudioId, 'fields': fields},
    );
    if (json == null) return const [];
    try {
      return parseMvCandidates(json);
    } catch (e) {
      debugPrint('[getMvCandidates] parse error: $e');
      return const [];
    }
  }

  /// 从 `/video/url` 响应中提取全部可用播放地址（纯函数，便于单测）。
  ///
  /// 收集口径对齐 EchoMusic `extractVideoUrl`：`downurl` / `url` / `play_url` /
  /// `backupdownurl`（数组），仅保留 `http(s)` 开头的条目，按 hash 小写命中 key
  /// （缺失时回落 `data` 首项）。
  static List<String> extractVideoUrls(Map<String, dynamic> json, String hash) {
    final data = json['data'];
    if (data is! Map) return const [];
    final map = data.cast<String, dynamic>();
    final entry =
        map[hash.toLowerCase()] ?? (map.values.isNotEmpty ? map.values.first : null);
    if (entry is! Map) return const [];
    final record = entry.cast<String, dynamic>();
    final urls = <String>[];
    void add(dynamic v) {
      if (v is! String) return;
      final t = v.trim();
      if ((t.startsWith('http://') || t.startsWith('https://')) &&
          !urls.contains(t)) {
        urls.add(t);
      }
    }

    add(record['downurl']);
    add(record['url']);
    add(record['play_url']);
    final backups = record['backupdownurl'];
    if (backups is List) {
      for (final b in backups) {
        add(b);
      }
    }
    return urls;
  }

  /// 根据视频 hash 获取全部可用播放地址（主 + 备用）。
  ///
  /// 收集口径见 [extractVideoUrls]。保持原始 http —— MV CDN 不支持 https
  /// （见 [getVideoUrl] 注释）。
  Future<List<String>> getVideoUrls(String hash) async {
    if (hash.isEmpty) return const [];
    final json = await _get(
      KugouEndpoints.videoUrl,
      queryParameters: {'hash': hash},
    );
    if (json == null) return const [];
    try {
      return extractVideoUrls(json, hash);
    } catch (e) {
      debugPrint('[getVideoUrls] parse error: $e');
      return const [];
    }
  }

  /// 解析某歌曲（按 album_audio_id）的 MV 音频播放地址列表。
  ///
  /// 流程对齐 EchoMusic `resolveMvAudioSource`：查询 MV 列表 → 挑最佳曲库 MV →
  /// 片源按编码族去重（各取较小者）、整体按体积升序取最多 3 个 → 并发请求
  /// `/video/url` → 按顺序汇总 URL（去重）。无可用 MV 或全部取址失败返回空列表。
  Future<List<String>> resolveMvAudioUrls(String albumAudioId) async {
    final candidates = await getMvCandidates(albumAudioId);
    final mv = pickCatalogMv(candidates);
    if (mv == null) return const [];

    // 体积未知/为 0 的片源视为「很大」，排到最后（对齐 EchoMusic `size || Infinity`）。
    int sizeKey(MvSource s) =>
        (s.size == null || s.size == 0) ? 0x7fffffff : s.size!;
    final ordered = [...mv.sources]..sort((a, b) => sizeKey(a) - sizeKey(b));
    final byCodec = <String, MvSource>{};
    for (final source in ordered) {
      byCodec.putIfAbsent(source.codec, () => source);
    }
    final picked = byCodec.values.take(3).toList();

    final results = await Future.wait(
      picked.map((s) async {
        try {
          return await getVideoUrls(s.hash);
        } catch (_) {
          return <String>[];
        }
      }),
    );

    final urls = <String>[];
    for (final group in results) {
      for (final url in group) {
        if (!urls.contains(url)) urls.add(url);
      }
    }
    return urls;
  }

  /// 获取 MV 弹幕原始响应。
  ///
  /// [videoId] 与 [hash] 至少一个非空（Rust 侧会校验并返回 400）。
  /// 失败返回 null —— 弹幕不得影响播放。
  Future<Map<String, dynamic>?> getVideoBarrage({
    String? videoId,
    String? hash,
    String? name,
    int page = 1,
    int pagesize = 100,
  }) async {
    final params = <String, dynamic>{'page': page, 'pagesize': pagesize};
    if (videoId != null && videoId.isNotEmpty) {
      params['video_id'] = videoId;
    } else if (hash != null && hash.isNotEmpty) {
      params['hash'] = hash;
    } else {
      return null;
    }
    if (name != null && name.isNotEmpty) params['name'] = name;
    return _get(KugouEndpoints.videoBarrage, queryParameters: params);
  }

  /// 发送 MV 弹幕。
  ///
  /// **调用方不得自动重试** —— 发布成功即产生真实公开内容，重试会重复发布。
  /// [videoId] 与 [hash] 至少一个非空。
  ///
  /// 返回上游响应 Map；业务错误时本项目约定为 HTTP 502 但保留上游 JSON，
  /// 因此调用方需检查 `status` / `err_code` 而不是只看返回是否为 null。
  /// 判据（`status == 1 || err_code == 0` 视为成功）在本机**未经真实发布验证**。
  Future<Map<String, dynamic>?> sendVideoBarrage({
    required String content,
    String? videoId,
    String? hash,
    String? name,
    String? pid,
  }) async {
    final params = <String, dynamic>{'content': content};
    if (videoId != null && videoId.isNotEmpty) {
      params['video_id'] = videoId;
    } else if (hash != null && hash.isNotEmpty) {
      params['hash'] = hash;
    } else {
      return null;
    }
    if (name != null && name.isNotEmpty) params['name'] = name;
    if (pid != null && pid.isNotEmpty) params['pid'] = pid;
    return _post(KugouEndpoints.videoBarrageSend, queryParameters: params);
  }

  /// 获取歌曲弹幕原始响应。
  ///
  /// 弹幕池 code 是 `articulossong`，与 [KugouEndpoints.commentMusic] 的普通歌曲
  /// 评论池不是同一个池，参数口径也不同（本接口按 `hash` 查）。
  /// [pagesize] 默认 50 —— 实测上游硬上限 50（请求 100 也只回 50 条），
  /// 需要更多只能靠 [page] 翻页，见 `fetchSongBarragePages`。
  /// 实测条目数组在**顶层 `list`**（不在 data 里），`status=1`/`err_code=0`/`msg="success"`，
  /// `childrenid` 是 JSON 数字；空池为 `count=0` + `list=[]` + `childrenid=""`。
  /// 取数不需登录。失败返回 null —— 弹幕不得影响播放。
  Future<Map<String, dynamic>?> getSongBarrage({
    required String hash,
    String? specialId,
    String? name,
    String? mixsongid,
    int page = 1,
    int pagesize = 50,
  }) async {
    if (hash.isEmpty) return null;
    return _get(
      KugouEndpoints.songBarrage,
      queryParameters: compactQueryParams({
        'hash': hash,
        'special_id': specialId,
        'name': name,
        'mixsongid': mixsongid,
        'page': page,
        'pagesize': pagesize,
      }),
    );
  }

  /// 发送歌曲弹幕。
  ///
  /// 三条硬约束同「评论发送（写接口）」段：参数走 query、`noCache: true`、
  /// **调用方不得自动重试** —— 发布成功即产生真实公开内容，重试会重复发布。
  /// 需登录（未登录请由调用方先拦截，见 [isLoggedIn]）。
  ///
  /// 成功判据 `status == 1 && error_code == 0` 在本机**未经真实发布验证**。
  Future<CommentSendResult> sendSongDanmaku({
    required String content,
    required String hash,
    String? name,
    String? mixsongid,
  }) async {
    if (hash.isEmpty) {
      return CommentSendResult.failure('缺少歌曲 hash');
    }
    final json = await _post(
      KugouEndpoints.songBarrageSend,
      queryParameters: compactQueryParams({
        'content': content,
        'hash': hash,
        'name': name,
        'mixsongid': mixsongid,
      }),
      noCache: true,
    );
    return CommentSendResult.fromJson(json);
  }

  /// 获取视频权限信息。
  /// 对应服务端 `/video/privilege`，上游 media.store.kugou.com。
  /// 服务端从 query 读取 hash，故客户端用 GET + query。
  Future<Map<String, dynamic>?> getVideoPrivilege(String hash) async {
    if (hash.isEmpty) return null;
    return await _get(
      KugouEndpoints.videoPrivilege,
      queryParameters: {'hash': hash},
    );
  }

  // ==================== Login ====================

  Future<Map<String, dynamic>?> loginByCellphone(
    String mobile,
    String code, {
    String? userid,
  }) async {
    final params = <String, dynamic>{'mobile': mobile, 'code': code};
    if (userid != null) params['userid'] = userid;
    // 使用 _getAllowNonOk：Rust 服务端把多账号响应（error_code=34175）
    // 包装成 HTTP 502，但 body 里带 data.info_list 账号列表，需读取。
    return await _getAllowNonOk(
      KugouEndpoints.loginCellphone,
      queryParameters: params,
    );
  }

  Future<Map<String, dynamic>?> loginByUsername(
    String username,
    String password,
  ) async {
    return await _get(
      KugouEndpoints.login,
      queryParameters: {'username': username, 'password': password},
    );
  }

  Future<KugouQrKey?> getLoginQrKey() async {
    final json = await _get(
      KugouEndpoints.loginQrKey,
      queryParameters: {
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      return KugouQrKey.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  Future<KugouQrCreate?> createLoginQr(String key) async {
    final json = await _get(
      KugouEndpoints.loginQrCreate,
      queryParameters: {
        'key': key,
        'qrimg': 'true',
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      return KugouQrCreate.fromJson(data);
    } catch (e) {
      return null;
    }
  }

  Future<KugouQrCheck?> checkLoginQr(String key) async {
    final json = await _get(
      KugouEndpoints.loginQrCheck,
      queryParameters: {
        'key': key,
        'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
      },
    );
    if (json == null) return null;
    try {
      return KugouQrCheck.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> refreshLogin({
    String? token,
    String? userid,
  }) async {
    final params = <String, dynamic>{};
    if (token != null) params['token'] = token;
    if (userid != null) params['userid'] = userid;
    return await _get(KugouEndpoints.loginToken, queryParameters: params);
  }

  // 发送手机验证码
  Future<Map<String, dynamic>?> sendLoginCaptcha(String mobile) async {
    return await _get(
      KugouEndpoints.captchaSent,
      queryParameters: {'mobile': mobile},
    );
  }

  // 开放平台登录 (微信 code 换取酷狗 token)
  Future<Map<String, dynamic>?> loginByOpenplat(String code) async {
    return await _get(
      KugouEndpoints.loginOpenplat,
      queryParameters: {'code': code},
    );
  }

  // 微信扫码 - 生成 uuid + 二维码
  Future<Map<String, dynamic>?> createLoginWx() async {
    return await _getAllowNonOk(KugouEndpoints.loginWxCreate, noCache: true);
  }

  // 微信扫码 - 轮询状态
  // noCache：Rust 侧对 /login/wx/check 已强制 bypass，这里再带一次避免任何
  // 中间层（apicache 之外的代理/缓存）复用旧状态；timestamp 防上游缓存。
  Future<Map<String, dynamic>?> checkLoginWx(String uuid) async {
    if (uuid.isEmpty) return null;
    return await _getAllowNonOk(
      KugouEndpoints.loginWxCheck,
      queryParameters: {
        'uuid': uuid,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
      noCache: true,
    );
  }

  // QQ 扫码 - 生成二维码 + 会话（qrsig / ptqrtoken / pt_login_sig / ...）
  Future<Map<String, dynamic>?> createLoginQqQr() async {
    return await _getAllowNonOk(KugouEndpoints.loginQqQrCreate, noCache: true);
  }

  // QQ 扫码 - 轮询状态。会话字段必须原样回传（缺一上游即回参数错误）。
  Future<Map<String, dynamic>?> checkLoginQqQr(
    Map<String, dynamic> session,
  ) async {
    if (session.isEmpty) return null;
    return await _getAllowNonOk(
      KugouEndpoints.loginQqQrCheck,
      queryParameters: {
        ...session,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
      },
      noCache: true,
    );
  }

  Future<bool> _tryRefreshToken() async {
    if (_token == null || _userid == null) return false;
    try {
      final result = await refreshLogin(token: _token, userid: _userid);
      if (result == null) {
        return false;
      }
      final status = result['status'];
      final data = result['data'] as Map<String, dynamic>?;
      if (status == 1 && data != null) {
        final newToken = data['token']?.toString();
        final newUserid = data['userid']?.toString();
        final newVipToken = data['vip_token']?.toString();
        if (newToken != null && newUserid != null) {
          await setLoginCookies(newToken, newUserid, vipToken: newVipToken);
          return true;
        }
      }
      return false;
    } catch (e) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> sendCaptcha(String mobile) async {
    return await _get(
      KugouEndpoints.captchaSent,
      queryParameters: {'mobile': mobile},
    );
  }

  // ==================== User ====================

  Future<KugouUserDetail?> getUserDetail() async {
    // 使用 noCache：Rust 端 apicache key 不含 token，切账号后
    // /user/detail 会命中旧账号的缓存，返回错误昵称/头像。
    // 用 _getAllowNonOk：Rust 端偶发把上游业务错误包装为 HTTP 502，
    // 但 body 里仍带 data 用户信息；若用 _get 会抛 badResponse 丢数据。
    final json = await _getAllowNonOk(KugouEndpoints.userDetail, noCache: true);
    if (json == null) return null;
    // 业务失败（如 token 失效/未登录，error_code=20010）时返回 null，
    // 避免误判为「成功但无昵称」（此前会返回 nickname=null 的对象）。
    if (!isBizOk(json)) return null;
    try {
      final detail = KugouUserDetail.fromJson(json);
      // ignore: avoid_print
      debugPrint(
        '[USER_DETAIL] userid=${detail.userid} nickname=${detail.nickname} raw=${json['data']}',
      );
      return detail;
    } catch (e) {
      // ignore: avoid_print
      debugPrint('[USER_DETAIL] parse error: $e json=$json');
      return null;
    }
  }

  /// 校验当前登录 token 是否仍有效（复用 /user/detail，精确判断业务状态）。
  /// 返回 true=有效；false=已过期/无效/请求失败（保守视为无效）。
  Future<bool> checkTokenValid() async {
    final json = await _getAllowNonOk(KugouEndpoints.userDetail, noCache: true);
    if (json == null) return false;
    if (!isBizOk(json)) return false;
    final data = json['data'];
    return data is Map && data.isNotEmpty;
  }

  /// 三态判定当前 token 是否「确定已过期」，供后台定时检查使用。
  /// 返回 true=明确过期（error_code 20017/20018 或 status=2）；
  /// false=有效；null=无网络或未知业务结果，一律不弹窗，避免误弹。
  ///
  /// 与普通 [checkTokenValid] 的区别：后者把请求失败也保守算作无效，
  /// 无法满足「只有确定过期才提示一次」的要求。
  Future<bool?> checkTokenExpired() async {
    final json = await _getAllowNonOk(KugouEndpoints.userDetail, noCache: true);
    return classifyTokenExpiry(json);
  }

  /// 纯逻辑：根据 /user/detail 响应判定是否「确定已过期」。
  /// true=明确过期（20017/20018 或 status=2）；false=有效；
  /// null=网络失败(json=null)或其它未知业务结果，不弹窗。
  static bool? classifyTokenExpiry(Map<String, dynamic>? json) {
    if (json == null) return null;

    final errorCode = json['error_code'];
    final code = errorCode is num
        ? errorCode.toInt().toString()
        : errorCode is String
            ? errorCode
            : null;
    if (code == '20017' || code == '20018') return true;

    final status = json['status'];
    if ((status is num && status == 2) || status == '2') return true;

    if (!isBizOk(json)) return null; // 其他业务错误：未知，不误弹
    final data = json['data'];
    if (data is Map && data.isNotEmpty) return false; // 有效
    return null;
  }

  /// 判断用户态接口响应的业务状态是否成功。
  /// 成功判定：error_code 为 0 或缺失，且 status 为 1 或缺失。
  static bool isBizOk(Map<String, dynamic> json) {
    final errorCode = json['error_code'];
    if (errorCode is num && errorCode != 0) return false;
    final status = json['status'];
    if (status is num && status != 1) return false;
    return true;
  }

  /// 获取当前账号的登录设备列表（/login/device，Rust `login.rs::handle_device`）。
  /// noCache：设备会话随时变化，且 apicache key 不含 token，不能跨账号复用缓存。
  /// 返回解析后的快照（设备列表已按本机优先、活跃时间降序排列）；
  /// 请求失败返回 null，业务失败（token 失效等）返回 ok=false 的快照，
  /// 调用方据此区分「空列表」与「失败」。
  Future<KugouLoginDeviceSnapshot?> getLoginDevices() async {
    final json = await _getAllowNonOk(
      KugouEndpoints.loginDevice,
      noCache: true,
    );
    if (json == null) return null;
    try {
      return KugouLoginDeviceSnapshot.fromJson(json);
    } catch (e) {
      // ignore: avoid_print
      debugPrint('[LOGIN_DEVICE] parse error: $e');
      return null;
    }
  }

  /// 把指定设备踢下线（/login/device/kick，Rust `login.rs::handle_device_kick`）。
  /// 四元组取自设备列表项（mid/t/appid/ver 原样字符串回传）；
  /// token/userid/dfid 由拦截器与 Rust 端 cookie 兜底自动携带。
  /// 返回完整响应 body，调用方用 KugouApiClient.isBizOk 判定成败。
  Future<Map<String, dynamic>?> kickLoginDevice({
    required String tMid,
    required String t,
    required String tAppid,
    required String tClientver,
  }) {
    return _getAllowNonOk(
      KugouEndpoints.loginDeviceKick,
      queryParameters: {
        't_mid': tMid,
        't': t,
        't_appid': tAppid,
        't_clientver': tClientver,
      },
      noCache: true,
    );
  }

  /// 编辑内容黑名单（/blacklist，Rust `blacklist.rs::handle_edit`）。
  /// 添加/移除黑名单中的歌曲或歌手（黑名单内容不出现在猜你喜欢、每日推荐等推荐场景）。
  /// 歌曲传 hash（FileHash，建议附 mixsongid/name），歌手传 singerid/name；
  /// [isDelete] 为 true 时移除；[items] 为批量条目 JSON 串（传入时忽略单条参数）；
  /// [moduleId] 为场景标识 KG-TID，默认 473（黑名单管理）。
  /// 返回完整响应 body（含 status/error_code），调用方用 KugouApiClient.isBizOk 判定成败。
  Future<Map<String, dynamic>?> editBlacklist({
    String? hash,
    String? mixsongid,
    String? singerid,
    String? name,
    String label = 'song',
    bool isDelete = false,
    String? items,
    String? moduleId,
  }) {
    return _getAllowNonOk(
      KugouEndpoints.blacklist,
      queryParameters: {
        if (hash != null) 'hash': hash.toLowerCase(),
        if (mixsongid != null) 'mixsongid': mixsongid,
        if (singerid != null) 'singerid': singerid,
        if (name != null) 'name': name,
        'label': label,
        if (isDelete) 'isDelete': '1',
        if (items != null) 'items': items,
        if (moduleId != null) 'moduleId': moduleId,
      },
      noCache: true,
    );
  }

  /// 获取内容黑名单列表（/blacklist/list，Rust `blacklist.rs::handle_list`）。
  /// [label]：song（歌曲，默认）或 singer（歌手）；[pagesize] 服务端上限 500。
  /// 返回完整响应 body（data.items / data.total），调用方用 KugouBlacklistSnapshot 解析。
  Future<Map<String, dynamic>?> getBlacklistList({
    String label = 'song',
    int page = 1,
    int pagesize = 30,
    String? moduleId,
  }) {
    return _getAllowNonOk(
      KugouEndpoints.blacklistList,
      queryParameters: {
        'label': label,
        'page': page,
        'pagesize': pagesize,
        if (moduleId != null) 'moduleId': moduleId,
      },
      noCache: true,
    );
  }

  /// 修改个人资料（/user/update，Rust `user.rs::handle_update`）。
  /// 仅提交非 null 字段；signature/birthday/tags 传空串表示清空对应资料。
  /// 返回完整响应 body（含 status/error_code/msg），调用方用 KugouApiClient.isBizOk 判定成败。
  Future<Map<String, dynamic>?> updateUserProfile({
    String? nickname,
    int? sex,
    String? birthday,
    String? signature,
    String? province,
    String? city,
    String? memo,
    String? tags,
  }) {
    final data = <String, dynamic>{
      'nickname': ?nickname,
      'sex': ?sex,
      'birthday': ?birthday,
      'signature': ?signature,
      'province': ?province,
      'city': ?city,
      'memo': ?memo,
      'tags': ?tags,
    };
    return _post(KugouEndpoints.userUpdate, data: data, noCache: true);
  }

  /// 修改头像（/user/update/avatar，Rust `user.rs::handle_update_avatar`）。
  /// 服务端内部先 multipart 传酷狗图床、再把文件名写进资料 photo 字段，
  /// 成功响应额外带 photo（图床文件名）与 pic（完整头像 URL）。
  /// 注意头像为异步审核制，写入成功不代表立即生效。
  Future<Map<String, dynamic>?> updateUserAvatar(
    Uint8List bytes, {
    String filename = 'avatar.jpg',
  }) {
    return _post(
      KugouEndpoints.userUpdateAvatar,
      data: {'imgFile': base64Encode(bytes), 'filename': filename},
      noCache: true,
    );
  }

  /// 获取听歌偏好（/user/preference，Rust `user_preference.rs::handle_get`）。
  /// 未登录 / 业务失败（error_code!=0，如 20010 未登录）返回 null。
  /// noCache：偏好按账号隔离，避免 apicache 命中上一账号（缓存 key 不含 token）。
  Future<KugouUserPreference?> getUserPreference() async {
    final json = await _getAllowNonOk(
      KugouEndpoints.userPreference,
      noCache: true,
    );
    if (json == null) return null;
    if (!isBizOk(json)) return null;
    try {
      return KugouUserPreference.fromJson(json);
    } catch (e) {
      // ignore: avoid_print
      debugPrint('[USER_PREF] parse error: $e json=$json');
      return null;
    }
  }

  /// 更新听歌偏好（/user/preference/update，Rust `user_preference.rs::handle_update`）。
  /// 仅提交非 null 字段；mode/gender/age 直接传 id，lang/style/song_lang 传
  /// JSON 字符串（如 '{"1":100}'）；传空串表示清除对应项。
  /// 返回完整响应 body（含 status/error_code/msg），调用方用 KugouApiClient.isBizOk 判定成败。
  Future<Map<String, dynamic>?> updateUserPreference({
    String? mode,
    String? gender,
    String? age,
    String? lang,
    String? style,
    String? songLang,
  }) {
    final data = <String, dynamic>{
      'mode': ?mode,
      'gender': ?gender,
      'age': ?age,
      'lang': ?lang,
      'style': ?style,
      'song_lang': ?songLang,
    };
    return _post(KugouEndpoints.userPreferenceUpdate, data: data, noCache: true);
  }

  Future<KugouUserVipDetail?> getUserVipDetail() async {
    // noCache=true：VIP 到期时间等是账号隔离且需实时展示的数据，
    // 避免 Rust apicache 命中上一账号（切换账号后不更新）的旧缓存。
    final json = await _get(KugouEndpoints.userVipDetail, noCache: true);
    if (json == null) return null;
    try {
      return KugouUserVipDetail.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 查询/上报听歌等级信息（v2/lite 协议）。
  /// [dSec]/[diffSec] 同时传入时进入上报模式（同步本地累计时长）；都为空时为查询。
  /// noCache 默认 true：避免 Rust apicache 命中旧值（等级/时长需要实时）。
  Future<Map<String, dynamic>?> getGradeInfo({
    int? dSec,
    int? diffSec,
    bool noCache = true,
  }) async {
    final params = <String, dynamic>{};
    if (dSec != null) params['d_sec'] = dSec;
    if (diffSec != null) params['diff_sec'] = diffSec;
    return await _get(
      KugouEndpoints.userGradeInfo,
      queryParameters: params,
      noCache: noCache,
    );
  }

  Future<Map<String, dynamic>?> getUserPlaylist({
    int page = 1,
    int pagesize = 30,
    int? type, // 0=歌单, 1=专辑
    bool noCache = false,
  }) async {
    final params = <String, dynamic>{
      'page': page,
      'pagesize': pagesize,
      if (isLoggedIn && userid != null) 'userid': userid!,
    };
    if (type != null) params['type'] = type;
    final result = await _get(
      KugouEndpoints.userPlaylist,
      queryParameters: params,
      noCache: noCache,
    );
    // 顺手记下 total_ver 作为写接口（/playlist/sort|pic|update）的乐观锁，
    // 避免每次写前都先拉一遍列表。只在拿到非 0 值时更新，防止失败响应把它抹掉。
    final totalVer = parseUserPlaylistTotalVer(result);
    if (totalVer > 0) lastKnownPlaylistTotalVer = totalVer;
    return result;
  }

  /// 收藏页完整同步，避免过滤掉专辑后列表不满一屏而永远触发不了滚动分页。
  Future<Map<String, dynamic>?> getAllUserPlaylists({bool noCache = false}) =>
      _userDataWithRetry(
        '收藏歌单列表',
        () => loadFavoritePages(
          pageSize: 30,
          listKeys: const ['info', 'list'],
          fetch: (page) =>
              getUserPlaylist(page: page, pagesize: 30, noCache: noCache),
          identity: (row) => '${row['type']}:${row['source']}:'
              '${row['global_collection_id'] ?? row['listid'] ?? row['id'] ?? jsonEncode(row)}',
        ),
      );

  Future<Map<String, dynamic>?> getUserFollow({
    bool noCache = false,
    int? page,
    int? pagesize,
  }) async {
    return await _get(KugouEndpoints.userFollow, noCache: noCache,
      queryParameters: {
        if (page != null) 'page': page,
        if (pagesize != null) 'pagesize': pagesize,
      },
    );
  }

  Future<Map<String, dynamic>?> getAllUserFollow({bool noCache = false}) =>
      loadFavoritePages(
        pageSize: 100,
        listKeys: const ['lists', 'info', 'list', 'fans'],
        fetch: (page) => getUserFollow(page: page, pagesize: 100, noCache: noCache),
        identity: (row) => '${row['singerid'] ?? row['singer_id'] ?? row['userid'] ?? row['id'] ?? jsonEncode(row)}',
      );

  Future<Map<String, dynamic>?> getUserFollowMessage(
    String userId, {
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.userFollowMessage,
      queryParameters: {'id': userId, 'pagesize': pagesize},
    );
  }

  Future<Map<String, dynamic>?> getUserCloudUrl(
    String hash, {
    String? albumId,
    String? name,
    String? albumAudioId,
  }) async {
    final params = <String, dynamic>{'hash': hash};
    if (albumId != null) params['album_id'] = albumId;
    if (name != null) params['name'] = name;
    if (albumAudioId != null) params['album_audio_id'] = albumAudioId;
    return await _get(KugouEndpoints.userCloudUrl, queryParameters: params);
  }

  /// 获取用户上传到酷狗云盘的音乐列表。
  /// 返回原始 JSON，由调用方解析（云盘列表字段与标准歌单不同）。
  /// [noCache] 为 true 时绕过服务端 apicache（上传成功后刷新列表用）。
  Future<Map<String, dynamic>?> getUserCloud({
    int page = 1,
    int pagesize = 30,
    bool noCache = false,
  }) async {
    return await _userDataWithRetry(
      '云盘列表(page=$page)',
      () => _get(
        KugouEndpoints.userCloud,
        queryParameters: {'page': page, 'pagesize': pagesize},
        noCache: noCache,
      ),
    );
  }

  /// 获取用户已购单曲列表（需登录）。返回原始 JSON，由调用方自适应解析。
  Future<Map<String, dynamic>?> getUserPurchasedSongs({
    int page = 1,
    int pagesize = 50,
    bool noCache = false,
  }) async {
    return await _get(
      KugouEndpoints.userPurchasedSongs,
      queryParameters: {'page': page, 'pagesize': pagesize},
      noCache: noCache,
    );
  }

  /// 获取用户已购专辑列表（需登录）。返回原始 JSON，由调用方自适应解析。
  Future<Map<String, dynamic>?> getUserPurchasedAlbums({
    int page = 1,
    int pagesize = 15,
    bool noCache = false,
  }) async {
    return await _get(
      KugouEndpoints.userPurchasedAlbums,
      queryParameters: {'page': page, 'pagesize': pagesize},
      noCache: noCache,
    );
  }

  /// 上传本地音乐文件到酷狗云盘。
  ///
  /// [body] 为文件完整二进制（octet-stream）；本地服务器端负责：
  /// 计算文件 MD5（作为 filename/hash）、分片上传（4MB/片）、
  /// 秒传判断与「添加到云盘」的 AES/RSA 加密签名。
  ///
  /// [filename] 可选，缺省时由服务端按文件内容自动计算 MD5；
  /// [extendname] 文件扩展名（如 mp3/flac，不带点）；
  /// [name] 上传后显示的歌名（缺省时服务端按 `作者 - MD5.ext` 生成）；
  /// [authorName] 歌手名；[bitrate] 码率等级（缺省 4）；
  /// [timelen] 时长（毫秒，可选）；[audioId]/[albumAudioId] 可选 ID 透传。
  ///
  /// [matchUpload] 为 true 时服务端在上传前按文件 MD5 调 KMR 曲库匹配，
  /// 命中则把云盘文件关联到官方歌曲（响应含 matchInfo）。
  ///
  /// [onProgress]/[onStage] 非空时走流式协议：本地服务器边分片上传边以
  /// NDJSON 推送进度（uploaded/total 为字节），任一回调非空即启用；
  /// 两者皆为 null 时保持旧的整块响应行为（兼容旧 .so）。
  /// 失败/中断返回 null 或含 status:0 的 Map（与旧契约一致）。
  Future<Map<String, dynamic>?> uploadCloudSong(
    Uint8List body, {
    String? filename,
    String extendname = 'mp3',
    String? name,
    String? authorName,
    int bitrate = 4,
    int? timelen,
    int? audioId,
    int? albumAudioId,
    bool matchUpload = false,
    void Function(int uploaded, int total)? onProgress,
    void Function(String stage)? onStage,
  }) async {
    final params = <String, dynamic>{
      'extendname': extendname,
      'bitrate': bitrate,
    };
    if (filename != null && filename.isNotEmpty) {
      params['filename'] = filename.toLowerCase();
    }
    if (name != null && name.isNotEmpty) params['name'] = name;
    if (authorName != null && authorName.isNotEmpty) {
      params['author_name'] = authorName;
    }
    if (timelen != null) params['timelen'] = timelen;
    if (audioId != null) params['audio_id'] = audioId;
    if (albumAudioId != null) params['album_audio_id'] = albumAudioId;
    if (matchUpload) params['match'] = '1';
    if (onProgress != null || onStage != null) {
      return await _postBinaryStreamed(
        KugouEndpoints.userCloudUpload,
        body: body,
        queryParameters: params,
        onProgress: onProgress,
        onStage: onStage,
      );
    }
    return await _postBinary(
      KugouEndpoints.userCloudUpload,
      body: body,
      queryParameters: params,
    );
  }

  /// 流式二进制 POST（云盘上传 NDJSON 进度协议专用）。
  ///
  /// 服务端在分片上传过程中逐行推送：
  ///   {"type":"stage","name":"matching|finalizing"}
  ///   {"type":"progress","uploaded":N,"total":M}
  ///   {"type":"result","data":{...}}   ← 恒为最后一行
  /// 行与行之间 stall 超过 120s 视为上传挂死（每收到一行即重置）；
  /// 整个 body 无换行时按旧协议（单个 JSON）解析，兼容旧 .so。
  Future<Map<String, dynamic>?> _postBinaryStreamed(
    String path, {
    required Uint8List body,
    Map<String, dynamic>? queryParameters,
    void Function(int uploaded, int total)? onProgress,
    void Function(String stage)? onStage,
  }) async {
    http.Client? client;
    try {
      var url = '${KugouEndpoints.baseUrl}$path';
      if (queryParameters != null && queryParameters.isNotEmpty) {
        final qs = queryParameters.entries
            .map(
              (e) =>
                  '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value.toString())}',
            )
            .join('&');
        url = '$url?$qs';
      }
      final headers = <String, String>{
        'Content-Type': 'application/octet-stream',
        'x-apicache-bypass': '1',
      };
      if (_token != null && _userid != null) {
        final cookieParts = <String>['token=$_token', 'userid=$_userid'];
        if (_dfid != null) cookieParts.add('dfid=$_dfid');
        headers['cookie'] = cookieParts.join(';');
        headers['Authorization'] = cookieParts.join(';');
      }

      client = http.Client();
      final request = http.Request('POST', Uri.parse(url))
        ..headers.addAll(headers)
        ..bodyBytes = body;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 60), onTimeout: () {
        throw Exception('上传请求无响应（响应头超时）');
      });

      // 非 200：错误响应是整块 JSON（授权/初始化失败等），与旧契约一致
      if (response.statusCode != 200) {
        final text = await response.stream.bytesToString();
        try {
          final json = jsonDecode(text);
          if (json is Map<String, dynamic>) return json;
        } catch (_) {}
        debugPrint('[API _postBinaryStreamed] Non-JSON error: ${response.statusCode}');
        return null;
      }

      Map<String, dynamic>? result;
      final lines = utf8.decoder
          .bind(response.stream)
          .transform(const LineSplitter())
          // 行间 stall 超时：4MB 分片在 60KB/s 上行约 70s，取 120s 兜底；
          // 每收到任意一行（进度/阶段/结果）都会重置该计时。
          .timeout(
            const Duration(seconds: 120),
            onTimeout: (sink) =>
                sink.addError(Exception('上传响应中断（120s 无进度）')),
          );
      await for (final raw in lines) {
        final line = raw.trim();
        if (line.isEmpty) continue;
        Map<String, dynamic>? obj;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) obj = decoded;
        } catch (_) {}
        if (obj == null) continue;
        switch (obj['type']) {
          case 'progress':
            onProgress?.call(
              (obj['uploaded'] as num?)?.toInt() ?? 0,
              (obj['total'] as num?)?.toInt() ?? 0,
            );
            // progress 行可携带子阶段标记（如秒传 stage:"instant"）
            final stageField = obj['stage'];
            if (stageField is String && stageField.isNotEmpty) {
              onStage?.call(stageField);
            }
          case 'stage':
            onStage?.call(obj['name']?.toString() ?? '');
          case 'result':
            final data = obj['data'];
            if (data is Map<String, dynamic>) result = data;
          default:
            // 兼容旧 .so：整块 JSON（无 type、含 status）
            if (obj.containsKey('status')) result = obj;
        }
      }
      if (result == null) {
        debugPrint('[API _postBinaryStreamed] 流提前结束且无 result 行');
      }
      return result;
    } catch (e) {
      debugPrint('[API _postBinaryStreamed] Error: $e');
      return null;
    } finally {
      client?.close();
    }
  }

  /// 删除云盘音乐（支持单首与批量）。
  /// [hashes] 歌曲 hash；[fileids] 云盘文件 ID（列表接口返回的 kv_id）；
  /// [albumAudioIds] 专辑音频 ID，与 [fileids] 一一对应。
  /// 三者至少传一个；服务端支持逗号分隔多值（数组会 join 成逗号串）。
  Future<Map<String, dynamic>?> deleteCloudSongs({
    List<String>? hashes,
    List<String>? fileids,
    List<String>? albumAudioIds,
  }) async {
    final params = <String, dynamic>{};
    if (hashes != null && hashes.isNotEmpty) {
      params['hashes'] = hashes.join(',');
    }
    if (fileids != null && fileids.isNotEmpty) {
      params['fileids'] = fileids.join(',');
    }
    if (albumAudioIds != null && albumAudioIds.isNotEmpty) {
      params['album_audio_ids'] = albumAudioIds.join(',');
    }
    return await _get(
      KugouEndpoints.userCloudDel,
      queryParameters: params,
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getUserVideoCollect({
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.userVideoCollect,
      queryParameters: {'page': page, 'pagesize': pagesize},
    );
  }

  Future<Map<String, dynamic>?> getUserVideoLove({int pagesize = 30}) async {
    return await _get(
      KugouEndpoints.userVideoLove,
      queryParameters: {'pagesize': pagesize},
    );
  }

  Future<Map<String, dynamic>?> getUserListen({int type = 0}) async {
    return await _get(
      KugouEndpoints.userListen,
      queryParameters: {'type': type},
    );
  }

  /// 获取用户最近听歌历史。
  ///
  /// [bp] 翻页游标：上一次响应里取出的游标值原样回传（第一次不传）。
  Future<Map<String, dynamic>?> getUserHistory({String? bp}) async {
    return await _get(
      KugouEndpoints.userHistory,
      queryParameters: bp == null || bp.isEmpty ? null : {'bp': bp},
    );
  }

  /// 获取用户最近听歌历史（概念版「听歌历史云同步」拉取，`/youth/playhistory/get`）。
  ///
  /// 与 [getUserHistory]（旧版 `/user/history`）是不同网关与协议，和
  /// [uploadYouthPlayHistory] 组成完整双向同步。登录态由 Rust 从 Cookie 取，
  /// 概念版固定身份与签名在 Rust 侧完成；`type`（默认 1）也由 Rust 补齐。
  ///
  /// [bp] 为断点游标：首次不传；之后传上一次响应 `data.bp` 原样回传。
  /// 读操作也带 `noCache`：无 `bp` 的第一页若不绕过缓存，刚上传的记录可能看不到。
  Future<Map<String, dynamic>?> getYouthHistory({String? bp}) async {
    return await _get(
      KugouEndpoints.youthPlayhistoryGet,
      queryParameters: bp == null || bp.isEmpty ? null : {'bp': bp},
      noCache: true,
    );
  }

  /// 获取用户听歌历史排行。
  ///
  /// [type] 0 = 最近一周前 120 首，1 = 全部累计前 120 首
  Future<Map<String, dynamic>?> getUserListenRanking({int type = 0}) async {
    return await _get(
      KugouEndpoints.userListen,
      queryParameters: {'type': type},
    );
  }

  /// 提交听歌历史到云端（支持跨设备同步）。
  ///
  /// [mxid] 专辑音乐 id（album_audio_id 或 MixSongID）
  /// [playCount] 当前播放次数（pc），可选 —— 上游保持 max(服务器, 传入)，不会回退
  /// [ot] 播放时间（**秒级**时间戳），可选 —— 缺省取当前时间；重试补传时传
  /// 原始播放时间（历史记录的是「什么时候播的」，不是重试时间）
  ///
  /// **本地 query 参数名是 `time` 而不是 `ot`**：与上游 KuGouMusicApi 的
  /// `module/playhistory_upload.js`（`params.time`）及本地 Rust 中继
  /// （`extras.rs::handle_playhistory_upload` 同样读 `time`）一致；
  /// 文档里的 `ot` 是上游 **body 字段**名，本地层不识别，发 `ot` 会被回落成
  /// 「上传时刻」——秒传路径无感，但补传重试会丢失真实播放时间。
  ///
  /// 写操作带 `noCache` 绕过本地 apicache：time 为秒级每次不同，缓存天然难命中，
  /// 但同秒内重复触发（快速切歌）仍可能撞上，绕过更稳。
  Future<Map<String, dynamic>?> uploadPlayHistory(
    String mxid, {
    int? playCount,
    int? ot,
  }) async {
    final params = <String, dynamic>{
      'mxid': mxid,
      'time': ot ?? DateTime.now().millisecondsSinceEpoch ~/ 1000, // 秒级时间戳
    };
    if (playCount != null) params['pc'] = playCount;
    return await _get(
      KugouEndpoints.playhistoryUpload,
      queryParameters: params,
      noCache: true,
    );
  }

  /// 提交听歌历史到概念版云端（`/youth/playhistory/upload`，概念版「听歌历史云同步」）。
  ///
  /// 与 [uploadPlayHistory]（旧版 `/playhistory/upload`）走不同网关与协议：
  /// - 本地 query：`mxid`（必填，MixSongID）、`ot`（**秒级**操作时间戳）、
  ///   `pc`（可选，播放次数）；`op`（1=新增）、`type`（1=概念版手机端）由
  ///   Rust 按原版默认值补齐，不必显式传；
  /// - 注意参数名是 `ot` 而不是旧接口的 `time`（两套本地中继各认各的）；
  /// - 登录态（userid/token）由 Rust 从请求 Cookie 取，固定概念版身份与签名
  ///   也在 Rust `concept::request` 完成；
  /// - 写操作带 `noCache`（Rust 端 `/youth/playhistory/upload` 另有 apicache 旁路）。
  Future<Map<String, dynamic>?> uploadYouthPlayHistory(
    String mxid, {
    int? playCount,
    int? ot,
  }) async {
    final params = <String, dynamic>{
      'mxid': mxid,
      'ot': ot ?? DateTime.now().millisecondsSinceEpoch ~/ 1000, // 秒级时间戳
    };
    if (playCount != null) params['pc'] = playCount;
    return await _get(
      KugouEndpoints.youthPlayhistoryUpload,
      queryParameters: params,
      noCache: true,
    );
  }

  /// CSCC 真实播放事件上报（`/user/listen/report`）。
  ///
  /// 对应 Rust `listen_report.rs` 的三段式协议。**接口不做重试**：上游超时也可能
  /// 已记账，重试会造成重复上报，故内部只用 `noCache` 保证不命中本地缓存。
  ///
  /// [event] `start` / `end`
  /// [mixsongid] 必填，歌曲 mixsongid（= `Song.albumAudioId`）
  /// [duration] `end` 必填，实际播放毫秒数（已扣除暂停与拖动）
  /// [state] `end` 的播放结束状态，默认「完整播放」
  /// [deviceModel]/[systemVersion] 可选，缺省由 Rust 按项目 dev 配置兜底
  /// [timestamp] 必填变化值，避免命中 Rust apicache（POST 也需放 URL query）
  Future<Map<String, dynamic>?> reportListenEvent({
    required String event,
    required String mixsongid,
    int? duration,
    String? state,
    String? deviceModel,
    String? systemVersion,
    int? screenWidth,
    int? screenHeight,
  }) async {
    final params = <String, dynamic>{
      'event': event,
      'mixsongid': mixsongid,
      // CSCC 与等级接口一样有响应缓存，必须带变化的时间戳绕过（POST 亦然）
      'timestamp': DateTime.now().millisecondsSinceEpoch.toString(),
    };
    if (duration != null) params['duration'] = duration;
    if (state != null) params['state'] = state;
    if (deviceModel != null) params['device_model'] = deviceModel;
    if (systemVersion != null) params['system_version'] = systemVersion;
    if (screenWidth != null) params['screen_width'] = screenWidth;
    if (screenHeight != null) params['screen_height'] = screenHeight;
    return await _get(
      KugouEndpoints.userListenReport,
      queryParameters: params,
      noCache: true,
    );
  }

  // ==================== Playlist Management ====================

  /// 最近一次 `/user/playlist` 成功返回的歌单总版本号（`total_ver`）。
  ///
  /// 云端把 `total_ver` 当乐观锁：`/playlist/sort`、`/playlist/pic`、
  /// `/playlist/update` 都必填，过期会被上游拒绝。刷新歌单列表时顺手记下，
  /// 写操作直接用，避免每次写都先拉一遍列表。取不到时为 0（对齐 JS
  /// `Number(x || 0)`）。
  int lastKnownPlaylistTotalVer = 0;

  /// 从 `/user/playlist` 响应里解析 `total_ver`（兼容 data 段与顶层两种位置）。
  static int parseUserPlaylistTotalVer(Map<String, dynamic>? json) {
    if (json == null) return 0;
    final data = json['data'];
    if (data is Map) {
      for (final key in const ['total_ver', 'list_ver']) {
        final v = data[key];
        final n = v is num ? v.toInt() : int.tryParse('$v');
        if (n != null && n > 0) return n;
      }
    }
    for (final key in const ['total_ver', 'list_ver']) {
      final v = json[key];
      final n = v is num ? v.toInt() : int.tryParse('$v');
      if (n != null && n > 0) return n;
    }
    return 0;
  }

  Future<Map<String, dynamic>?> createPlaylist(
    String name, {
    int type = 0,
    int source = 1,
    int isPri = 0,
    String? listCreateUserid,
    String? listCreateListid,
    String? globalCollectionId,
  }) async {
    String userid = listCreateUserid ?? _userid ?? '0';
    // 默认 '0'：新建自有歌单时上游自分配 listid。注意 gid 兜底解析出来的
    // 序号只在**收藏他人歌单**（type=1）时才是有效 list_create_listid，
    // 新建场景把 gid 中段序号当 listid 会造出引用错位的空壳歌单
    // （MCP 实测：create 返回的 gid 内嵌序号被当 listid 用，加歌报"上游无响应"）。
    String listid = listCreateListid ?? '0';

    if (globalCollectionId != null && globalCollectionId.isNotEmpty) {
      final parts = globalCollectionId.split('_');
      if (parts.length >= 4) {
        userid = parts[2];
        listid = parts[3];
      }
    }

    final params = <String, dynamic>{
      'name': name,
      'type': type,
      'source': source,
      'is_pri': isPri,
      'list_create_userid': userid,
      'list_create_listid': listid,
    };
    // 收藏歌单时需要传入 list_create_gid
    if (globalCollectionId != null && globalCollectionId.isNotEmpty) {
      params['list_create_gid'] = globalCollectionId;
    }
    // 写接口：绕过本地 apicache（其 key 不含 token，且写后要立刻看到新列表）
    return await _get(
      KugouEndpoints.playlistAdd,
      queryParameters: params,
      noCache: true,
    );
  }

  /// 收藏专辑
  Future<Map<String, dynamic>?> collectAlbum(
    String name, {
    required String artistId,
    required String albumId,
  }) async {
    final params = <String, dynamic>{
      'name': name,
      'type': 1,
      'source': 2,
      'list_create_userid': artistId,
      'list_create_listid': albumId,
      'list_create_gid': '',
    };
    return await _get(
      KugouEndpoints.playlistAdd,
      queryParameters: params,
      noCache: true,
    );
  }

  /// 删除自建歌单 / 取消收藏歌单。
  ///
  /// [type] 语义在删除类端点里是 **1 = 自建、0 = 收藏**（与 [updatePlaylistInfo]
  /// / [setPlaylistCover] 的 0 = 自建、1 = 收藏**相反**，
  /// 见 `module/playlist_del.js` 与 `module/playlist_update.js`)。
  Future<Map<String, dynamic>?> deletePlaylist(
    String listid, {
    int type = 1,
  }) async {
    return await _get(
      KugouEndpoints.playlistDel,
      queryParameters: {'listid': listid, 'type': type},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> addPlaylistTracks(
    String listid,
    String data,
  ) async {
    return await _get(
      KugouEndpoints.playlistTracksAdd,
      queryParameters: {'listid': listid, 'data': data},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> deletePlaylistTracks(
    String listid,
    String fileids,
  ) async {
    return await _get(
      KugouEndpoints.playlistTracksDel,
      queryParameters: {'listid': listid, 'fileids': fileids},
      noCache: true,
    );
  }

  Future<track_order.PlaylistTrackOrder> getPlaylistTrackOrder(String listid) {
    final account = userid;
    Future<Map<String, dynamic>> metadata() async {
      if (!isLoggedIn || userid != account) {
        throw StateError('请登录后重新打开排序');
      }
      final result = await getAllUserPlaylists(noCache: true);
      if (userid != account) throw StateError('登录账号已变化，请重新打开排序');
      final data = result?['data'];
      final rows = data is Map ? (data['info'] ?? data['list']) : null;
      if (rows is List) {
        for (final row in rows) {
          if (row is Map &&
              '${row['listid']}' == listid &&
              '${row['type']}' == '0' &&
              '${row['source']}' != '2') {
            return Map<String, dynamic>.from(row);
          }
        }
      }
      throw StateError('无法读取自建歌单，请刷新后重试');
    }
    return track_order.loadPlaylistTrackOrder(
      listId: listid,
      accountId: account,
      metadata: metadata,
      fetchPage: (page) => _get(
        KugouEndpoints.playlistTrackAllNew,
        queryParameters: {'listid': listid, 'page': page, 'pagesize': 200},
        noCache: true,
      ),
    );
  }

  /// 保存前检查版本，保存后独立回读，只有云端顺序一致才报告成功。
  Future<track_order.PlaylistTrackOrder> savePlaylistTrackOrder(
    track_order.PlaylistTrackOrder original,
    List<Song> reordered,
  ) async {
    final payload = track_order.buildPlaylistTrackOrder(
      original.songs, reordered,
    );
    if (!isLoggedIn || original.accountId != userid) {
      throw StateError('登录账号已变化，请重新打开排序');
    }
    final current = await getPlaylistTrackOrder(original.listId);
    if (current.accountId != original.accountId ||
        userid != original.accountId ||
        (original.version != null && current.version != original.version) ||
        !track_order.samePlaylistTrackOrder(current.songs, original.songs)) {
      throw StateError('歌单已在其他设备更新，请取消排序并刷新歌单后重试');
    }
    final result = await _post(
      KugouEndpoints.playlistTracksSort,
      data: {
        'listid': original.listId,
        'list_ver': current.version,
        'type': 0,
        'data': payload,
      },
      noCache: true,
    );
    if (!track_order.playlistOrderWriteSucceeded(result)) {
      throw StateError('云端保存未确认成功，请取消并刷新歌单后重试');
    }
    final verified = await getPlaylistTrackOrder(original.listId);
    if (!track_order.samePlaylistTrackOrder(verified.songs, reordered)) {
      throw StateError('云端回读顺序不一致，请取消并刷新歌单');
    }
    return verified;
  }

  /// 对「我的歌单」列表排序（[data] 形如 `listid|type|sort,...`）。
  ///
  /// [totalVer] 取自 `/user/playlist` 的 `total_ver`（见
  /// [lastKnownPlaylistTotalVer]）；data 内逐条的 type 仍是 0 = 自建、1 = 收藏。
  /// 排序成功会使云端 `total_ver` 递增（响应 `data.total_ver` 为新值），
  /// 成功后回写乐观锁，避免紧随的 `/playlist/pic|update` 带过期版本被拒。
  Future<Map<String, dynamic>?> sortPlaylists(
    String data, {
    int totalVer = 0,
  }) async {
    final result = await _get(
      KugouEndpoints.playlistSort,
      queryParameters: {'total_ver': totalVer, 'data': data},
      noCache: true,
    );
    if (result != null &&
        (result['status'] == 1 || result['error_code'] == 0)) {
      final ver = parseUserPlaylistTotalVer(result);
      if (ver > 0) lastKnownPlaylistTotalVer = ver;
    }
    return result;
  }

  /// 修改歌单封面为**系统内置封面**（[data] 形如 `listid|type|pic,...`）。
  ///
  /// pic 支持完整 URL（`https://imge.kugou.com/stdmusic/{size}/xxx.jpg`）或
  /// 云端相对路径（`stdmusic/xxx.jpg`），Rust 侧会自动取末段补前缀。
  /// **自定义封面请走 [uploadPlaylistCover] + [updatePlaylistInfo] 的 pic 参数。**
  Future<Map<String, dynamic>?> setPlaylistCover(
    String data, {
    int totalVer = 0,
    int type = 0,
  }) async {
    return await _get(
      KugouEndpoints.playlistPic,
      queryParameters: {'total_ver': totalVer, 'type': type, 'data': data},
      noCache: true,
    );
  }

  /// 上传歌单自定义封面，成功返回 `{status: 1, FileName: '...jpg'}`。
  ///
  /// [filePath] 是**设备本地文件路径**，Rust 侧直接读原始字节上传图床
  /// （不走 base64，避免大图多一次编解码）。拿到 FileName 后必须再调
  /// [updatePlaylistInfo] 传 `pic: 'custom/<FileName>'` 才会真正生效。
  Future<Map<String, dynamic>?> uploadPlaylistCover(
    String filePath, {
    String type = 'custom',
    String extendName = '.jpg',
  }) async {
    return await _post(
      KugouEndpoints.playlistPicUpload,
      data: {'file': filePath, 'type': type, 'extendName': extendName},
      noCache: true,
    );
  }

  /// 修改「我的歌单」的名称 / 排序 / 标签 / 简介 / 自定义封面。
  ///
  /// [type] **0 = 自建/我喜欢，1 = 收藏**（与删除类端点相反）。
  /// [name] 与 [pic] 传 null 表示**不改动**该项（不是清空）；`tags`/`intro`
  /// 传空串才是清空。[totalVer] 见 [lastKnownPlaylistTotalVer]。
  /// [pic] 自定义封面格式为 `custom/<FileName>`（由 [uploadPlaylistCover] 返回）。
  /// [isPri] / [sort] 为歌单当前隐私态与排序位，原样回传（v4 协议官方恒发），
  /// 避免保存时擅自改公开或置顶。
  Future<Map<String, dynamic>?> updatePlaylistInfo({
    required String listid,
    required int totalVer,
    int type = 0,
    String? name,
    int sort = 0,
    String? tags,
    String? intro,
    String? pic,
    bool? isPri,
  }) async {
    final params = <String, dynamic>{
      'listid': listid,
      'total_ver': totalVer,
      'type': type,
      'sort': sort,
      'tags': tags ?? '',
      'intro': intro ?? '',
    };
    // 缺省不下发：上游把空 name 当成「改名成空」，是不可逆的静默损坏
    if (name != null && name.isNotEmpty) params['name'] = name;
    if (pic != null && pic.isNotEmpty) params['pic'] = pic;
    if (isPri != null) params['is_pri'] = isPri ? 1 : 0;
    final result = await _get(
      KugouEndpoints.playlistUpdate,
      queryParameters: params,
      noCache: true,
    );
    // v4 modify_list 成功后返回新的列表级 total_ver（乐观锁已 +1）。
    // 顺手更新缓存，避免紧接着的第二次编辑用过期的 version 被拒。
    final newVer = result?['data']?['total_ver'];
    if (newVer is int && newVer > 0) lastKnownPlaylistTotalVer = newVer;
    return result;
  }

  // ==================== Youth Channel ====================
  //
  // 频道订阅状态会随用户操作变化，且 Rust apicache 的 key 不含登录态，
  // 所有频道接口统一 noCache 绕过本地 120s 缓存，避免订阅/取消订阅后
  // 仍拿到旧列表或旧订阅状态。

  Future<Map<String, dynamic>?> getYouthChannels() async {
    return await _get(KugouEndpoints.youthChannelAll, noCache: true);
  }

  Future<Map<String, dynamic>?> getYouthChannelDetail(String channelId) async {
    return await _get(
      KugouEndpoints.youthChannelDetail,
      queryParameters: {'global_collection_id': channelId},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getYouthChannelAmway(String channelId) async {
    return await _get(
      KugouEndpoints.youthChannelAmway,
      queryParameters: {'global_collection_id': channelId},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getYouthChannelSimilar(String channelId) async {
    return await _get(
      KugouEndpoints.youthChannelSimilar,
      queryParameters: {'channel_id': channelId},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> subscribeYouthChannel(
    String channelId, {
    int t = 1,
  }) async {
    return await _get(
      KugouEndpoints.youthChannelSub,
      queryParameters: {'global_collection_id': channelId, 't': t},
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getYouthChannelSong(
    String channelId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.youthChannelSong,
      queryParameters: {
        'global_collection_id': channelId,
        'page': page,
        'pagesize': pagesize,
      },
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getYouthChannelSongDetail(
    String channelId,
    String fileid,
  ) async {
    return await _get(
      KugouEndpoints.youthChannelSongDetail,
      queryParameters: {'global_collection_id': channelId, 'fileid': fileid},
      noCache: true,
    );
  }

  // ==================== Long Audio ====================

  Future<Map<String, dynamic>?> getLongaudioDaily() async {
    return await _get(KugouEndpoints.longaudioDailyRecommend);
  }

  Future<Map<String, dynamic>?> getLongaudioRank() async {
    return await _get(KugouEndpoints.longaudioRankRecommend);
  }

  Future<Map<String, dynamic>?> getLongaudioVip() async {
    return await _get(KugouEndpoints.longaudioVipRecommend);
  }

  Future<Map<String, dynamic>?> getLongaudioWeek() async {
    return await _get(KugouEndpoints.longaudioWeekRecommend);
  }

  Future<Map<String, dynamic>?> getLongaudioAlbumDetail(String albumId) async {
    return await _get(
      KugouEndpoints.longaudioAlbumDetail,
      queryParameters: {'album_id': albumId},
    );
  }

  Future<Map<String, dynamic>?> getLongaudioAlbumAudios(
    String albumId, {
    int page = 1,
    int pageSize = 30,
  }) async {
    return await _get(
      KugouEndpoints.longaudioAlbumAudios,
      queryParameters: {
        'album_id': albumId,
        'page': page,
        'pagesize': pageSize,
      },
    );
  }

  Future<Map<String, dynamic>?> getLongaudioSearch(String keyword) async {
    return await _get(
      KugouEndpoints.longaudioSearch,
      queryParameters: {'keyword': keyword},
    );
  }

  /// 免费听书库/分类榜单列表（Rust 转发 /longaudio/v1/album/list）。
  /// [tagId] 分类（906=有声小说…）、[sort] 排序、[gender] 0不限/1男/2女、
  /// [status] 0全部/1连载/2完结、[page]/[pageSize] 分页（上游固定 free=1）。
  Future<Map<String, dynamic>?> getLongaudioAlbumList({
    int tagId = 906,
    int sort = 0,
    int gender = 0,
    int status = 0,
    int page = 1,
    int pageSize = 20,
  }) async {
    return await _get(
      KugouEndpoints.longaudioAlbumList,
      queryParameters: {
        'tag_id': tagId,
        'sort': sort,
        'gender': gender,
        'status': status,
        'page': page,
        'page_size': pageSize,
      },
    );
  }

  /// 听书分类标签树（Rust 转发 /v3/list_audiobook_tags）。
  /// 响应 data[0] 为有声小说(906)，其 son[] 为 24 个子分类。
  Future<Map<String, dynamic>?> getLongaudioTagList() async {
    return await _get(KugouEndpoints.longaudioTagList);
  }

  // ==================== Other ====================

  Future<Map<String, dynamic>?> getBrush({int page = 1}) async {
    return await _get(KugouEndpoints.brush, queryParameters: {'page': page});
  }

  /// 根据专辑音乐 id（album_audio_id/MixSongID，可多个逗号分隔）获取 AI 推荐歌曲。
  ///
  /// 服务端 `/ai/recommend` 从 query 读取 `album_audio_id`（见 rust extras.rs::handle_ai_recommend）。
  Future<List<KugouSongDetail>?> getAiRecommend(String albumAudioId) async {
    final json = await _get(
      KugouEndpoints.aiRecommend,
      queryParameters: {'album_audio_id': albumAudioId},
    );
    if (json == null) return null;
    try {
      // /recommend 返回 data 可能是歌曲数组，也可能是嵌套列表字段，防御性解析
      final data = json['data'];
      List<dynamic> list;
      if (data is List) {
        list = data;
      } else if (data is Map<String, dynamic>) {
        list =
            (data['song_list'] ??
                    data['songs'] ??
                    data['list'] ??
                    data['info'] ??
                    [])
                as List<dynamic>;
      } else {
        list = [];
      }
      return list
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      debugPrint('[API getAiRecommend] parse error: $e');
      return null;
    }
  }

  Future<Map<String, dynamic>?> getServerNow() async {
    return await _get(KugouEndpoints.serverNow);
  }

  // ==================== 概念版新增端点（clientver 11621） ====================
  //
  // 这些接口由 Rust 端以概念版固定身份（appid=3116 / clientver=11621、概念版盐签名）
  // 完成签名与请求，Dart 侧只负责透传参数与解析，不做任何签名。
  // 说明与字段契约见 docs/skills/kugou-api-compat/references/。

  /// AI 免费听页面配置（`busi_vip`/首页默认 Tab 等）。只读，游客可调。
  Future<Map<String, dynamic>?> getAiFreeConfig() async {
    return await _get(KugouEndpoints.aiFreeConfig);
  }

  /// AI 免费听场景列表（`data.scenes[]`：scene_id/scene_name/tagid/icon）。
  /// 注意：红心Radio / 小众Radio 的 `tagid` 是负值，走 [getAiFreeRadioSong]。
  Future<Map<String, dynamic>?> getAiFreeScene() async {
    return await _get(KugouEndpoints.aiFreeScene);
  }

  /// AI 免费听「做同款」输入框提示文案（data.copywriting_list）。
  Future<Map<String, dynamic>?> getAiFreeCopywriting() async {
    return await _get(KugouEndpoints.aiFreeCopywriting);
  }

  /// AI 免费听页面主列表 / 发现页卡片（source=2 主列表，source=1 卡片子请求）。
  ///
  /// 列表**不含播放地址**，只有 audio_info 等元数据；普通歌曲仍需 [getSongUrl] 取地址。
  Future<Map<String, dynamic>?> getAiFreeRecommend({
    int page = 1,
    int pageSize = 6,
    int source = 2,
  }) async {
    return await _post(
      KugouEndpoints.aiFreeRecommend,
      data: {'page': page, 'pagesize': pageSize, 'source': source},
      noCache: true,
    );
  }

  /// AI 免费听场景取歌（`tagid` 必须是正整数，取自 [getAiFreeScene]）。
  Future<Map<String, dynamic>?> getAiFreeSceneSong({
    required int tagid,
    int pageSize = 5,
  }) async {
    return await _post(
      KugouEndpoints.aiFreeSceneSong,
      data: {'tagid': tagid, 'pagesize': pageSize},
      noCache: true,
    );
  }

  /// 红心Radio / 小众Radio 取歌（复用私人 FM 协议）。
  ///
  /// `mode=normal` 红心、`mode=small` 小众；`action=play` 时需要带上一首的
  /// hash/songid/playtime 与本地剩余数，服务端据此决定是否补歌。
  Future<Map<String, dynamic>?> getAiFreeRadioSong({
    String mode = 'normal',
    String action = 'login',
    int remainSongcnt = 0,
    String? hash,
    int? songid,
    int? playtime,
    bool overplay = false,
    String? curMark,
  }) async {
    return await _post(
      KugouEndpoints.aiFreeRadioSong,
      data: {
        'mode': mode,
        'action': action,
        'remain_songcnt': remainSongcnt,
        if (hash != null) 'hash': hash,
        if (songid != null) 'songid': songid,
        if (playtime != null) 'playtime': playtime,
        if (overplay) 'is_overplay': true,
        if (curMark != null) 'cur_mark': curMark,
      },
      noCache: true,
    );
  }

  /// 旧 AI 推荐入口（与 [getAiFreeRecommend] 同一上游接口，默认每页 30 条）。
  Future<Map<String, dynamic>?> getAiRecommendSong({
    int page = 1,
    int pageSize = 30,
    int source = 2,
  }) async {
    return await _post(
      KugouEndpoints.aiRecommendSong,
      data: {'page': page, 'pagesize': pageSize, 'source': source},
      noCache: true,
    );
  }

  /// 概念版发现页推荐卡片批量代理。
  ///
  /// - 不传 [cards] 时取客户端完整卡片清单（无 [sourceMixsong] 会自动剔除 3007）；
  /// - [full] 为 true 时按客户端行为循环补拉，直到卡片取全（顶层代理每轮最多回 3 张）；
  /// - [parse] 为 true 时把每个子响应的 body 字符串解析成对象。
  Future<Map<String, dynamic>?> getDiscoveryCards({
    String? cards,
    bool full = false,
    bool parse = false,
    String? sourceMixsong,
    String? tagid,
    int? page,
    String endpoint = 'youth_recommend',
  }) async {
    final json = await _post(
      KugouEndpoints.discoveryCardRecommend,
      queryParameters: {
        if (cards != null) 'cards': cards,
        if (full) 'full': '1',
        if (parse) 'parse': '1',
        if (sourceMixsong != null) 'source_mixsong': sourceMixsong,
        if (tagid != null) 'tagid': tagid,
        if (page != null) 'page': page,
        'endpoint': endpoint,
      },
      noCache: true,
    );
    return json;
  }

  /// 发现页单卡片（3001/3004/3005/3006/3007/3014/3032/3101-3107）。
  Future<Map<String, dynamic>?> getDiscoveryCardSingle({
    required int cardId,
    int? pageSize,
    String? sourceMixsong,
    String? tagid,
    int? page,
  }) async {
    return await _get(
      KugouEndpoints.discoveryCardSingle,
      queryParameters: {
        'card_id': cardId,
        if (pageSize != null) 'pagesize': pageSize,
        if (sourceMixsong != null) 'source_mixsong': sourceMixsong,
        if (tagid != null) 'tagid': tagid,
        if (page != null) 'page': page,
      },
    );
  }

  /// 发现页「频道推荐」卡片（card 3104）。
  Future<Map<String, dynamic>?> getDiscoveryCardChannel({
    String biIndex = '0',
    String label = '',
  }) async {
    return await _get(
      KugouEndpoints.discoveryCardChannel,
      queryParameters: {'bi_index': biIndex, 'label': label},
    );
  }

  /// 发现页「概念实验室」卡片（card 3106）。
  Future<Map<String, dynamic>?> getDiscoveryCardLab() async {
    return await _get(KugouEndpoints.discoveryCardLab);
  }

  /// 发现页「长音频推荐」卡片（card 3105）。[albumPlaylist] 为本地专辑播放历史。
  Future<Map<String, dynamic>?> getDiscoveryCardLongaudio({
    List<Map<String, dynamic>> albumPlaylist = const [],
  }) async {
    return await _post(
      KugouEndpoints.discoveryCardLongaudio,
      data: {'album_playlist': albumPlaylist},
      noCache: true,
    );
  }

  /// 发现页「曲风盲盒·随机心动」卡片（card 3103）。
  Future<Map<String, dynamic>?> getDiscoveryCardTag({
    String tagid = '',
    String sourceMixsong = '',
  }) async {
    return await _post(
      KugouEndpoints.discoveryCardTag,
      data: {'tagid': tagid, 'source_mixsong': sourceMixsong},
      noCache: true,
    );
  }

  /// 概念新歌速递（每批 50 条，无页码）。
  ///
  /// 续拉：把上一批响应的 `data.session`（或上一批首曲 songid）传给 [sinceId]，
  /// [history] 传上一批已展示的 songid 列表可让服务端去重。
  Future<Map<String, dynamic>?> getNewsongRecommend({
    int refreshType = 1,
    int sinceId = 0,
    String? session,
    List<String>? history,
    int needSubscribed = 1,
  }) async {
    return await _post(
      KugouEndpoints.newsongRecommend,
      data: {
        'refresh_type': refreshType,
        'since_id': sinceId,
        'need_subscribed': needSubscribed,
        if (session != null) 'session': session,
        if (history != null) 'history': history,
      },
      noCache: true,
    );
  }

  /// 音效详情（`/get/mode/info`，需传真实 `model_id`，0 会被上游判参数不合法）。
  Future<Map<String, dynamic>?> getModeInfo({
    required int modelId,
    int page = 1,
    int pageSize = 30,
  }) async {
    return await _get(
      KugouEndpoints.effectModeInfo,
      queryParameters: {
        'model_id': modelId,
        'page': page,
        'pagesize': pageSize,
      },
    );
  }

  /// 汽车品牌音效品牌列表。
  Future<Map<String, dynamic>?> getEffectCarBrand() async {
    return await _get(KugouEndpoints.effectCarBrand);
  }

  /// 汽车品牌音效列表（classify 固定 5）。
  Future<Map<String, dynamic>?> getEffectCarBrandLists({
    int page = 1,
    int pageSize = 30,
    int relId = 0,
  }) async {
    return await _get(
      KugouEndpoints.effectCarBrandLists,
      queryParameters: {'page': page, 'pagesize': pageSize, 'rel_id': relId},
    );
  }

  /// 歌手单曲（新版，每条带 `authors` 作者列表，支持多歌手合唱曲；`pageSize` 上限 100）。
  ///
  /// 上游 `openapi/kmr/v2/audio_group/author`（Rust `/artist/audios/new`）：
  /// 返回结构与旧版同属 kmr 播放组，统一解析为 [KugouArtistAudios]。
  Future<KugouArtistAudios?> getArtistAudiosNew({
    required String id,
    String sort = 'new',
    int page = 1,
    int pageSize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.artistAudiosNew,
      queryParameters: {
        'id': id,
        'sort': sort,
        'page': page,
        'pagesize': pageSize,
      },
    );
    if (json == null) return null;
    try {
      return KugouArtistAudios.fromJson(json);
    } catch (e) {
      debugPrint('[ArtistAudiosNew] parse error: $e');
      return null;
    }
  }

  /// 听书搜索（标准版综合搜索，按 `data.lists` 返回章节，可按 AlbumID 聚合专辑）。
  Future<Map<String, dynamic>?> searchLongaudioV2({
    required String keywords,
    int page = 1,
    int pageSize = 30,
  }) async {
    return await _get(
      KugouEndpoints.longaudioSearchV2,
      queryParameters: {
        'keywords': keywords,
        'page': page,
        'pagesize': pageSize,
      },
    );
  }

  Future<Map<String, dynamic>?> getAlbumInfo(String albumId) async {
    return await _get(
      KugouEndpoints.albumInfo,
      queryParameters: {'album_id': albumId},
    );
  }

  Future<KugouAlbumDetail?> getAlbumDetail(String albumId) async {
    final json = await _get(
      KugouEndpoints.albumDetail,
      queryParameters: {'album_id': albumId},
    );
    if (json == null) return null;
    try {
      // 响应格式有多种可能：
      // 1. {status:0, data:{info:[...], ...}}  → 标准格式，data 是 Map
      // 2. {status:0, data:{album_id:..., intro:...}} → data 直接是专辑信息 Map
      // 3. {status:1, data:[]} → 查询失败，data 是空 List（如专辑下架）
      // 4. {status:0, data:[{album_id:..., intro:...}]} → data 是 List 包专辑信息
      final rawData = json['data'];
      Map<String, dynamic> albumData;
      if (rawData is Map<String, dynamic>) {
        // 情况 1/2：data 是 Map
        final info = rawData['info'];
        if (info is List && info.isNotEmpty) {
          albumData = info.first as Map<String, dynamic>;
        } else {
          albumData = rawData;
        }
      } else if (rawData is List && rawData.isNotEmpty) {
        // 情况 4：data 是 List，取第一个元素
        final first = rawData.first;
        if (first is Map<String, dynamic>) {
          albumData = first;
        } else {
          return null;
        }
      } else {
        // 情况 3：data 是空 List 或其他类型，专辑不可用
        return null;
      }
      return KugouAlbumDetail.fromJson(albumData);
    } catch (e) {
      return null;
    }
  }

  /// 专辑动态封面元信息。
  ///
  /// `/album/dycover` 由 Rust 以标准版身份（appid=1005/clientver=20489）转发到
  /// kmrcdn；专辑无动态封面时返回 null（上游该条目为 `{}`，属正常情况不报错）。
  Future<DyCoverInfo?> getAlbumDyCover(
    String albumAudioId, {
    String? albumId,
  }) async {
    final json = await getAlbumDyCoverRaw(albumAudioId, albumId: albumId);
    if (json == null) return null;
    try {
      return DyCoverInfo.fromResponse(json, albumAudioId: albumAudioId);
    } catch (e) {
      debugPrint('[API getAlbumDyCover] parse error: $e');
      return null;
    }
  }

  /// 专辑动态封面的**原始响应**。
  ///
  /// 与 [getAlbumDyCover] 的区别在于 null 的语义：本方法返回 null 表示**请求失败**
  /// （回环服务器未就绪 / 上游不可达 / 非 200），而 [getAlbumDyCover] 返回 null 还可能是
  /// 「该专辑确实没有动态封面」。
  ///
  /// 动态封面门控依赖这个区分：只有「确定无封面」才允许写负缓存，否则一次瞬时失败
  /// 会让该专辑整个会话都不再显示动态封面（静默且无法自愈）。
  Future<Map<String, dynamic>?> getAlbumDyCoverRaw(
    String albumAudioId, {
    String? albumId,
  }) async {
    if (albumAudioId.trim().isEmpty) return null;
    return _get(
      KugouEndpoints.albumDyCover,
      queryParameters: {
        'album_audio_id': albumAudioId,
        if (albumId != null && albumId.isNotEmpty) 'album_id': albumId,
      },
    );
  }

  Future<KugouAlbumSongs?> getAlbumSongs(
    String albumId, {
    int page = 1,
    int pagesize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.albumSongs,
      queryParameters: {
        'album_id': albumId,
        'page': page,
        'pagesize': pagesize,
      },
    );
    if (json == null) return null;
    try {
      return KugouAlbumSongs.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// 分页读取专辑完整歌曲列表。专辑歌曲接口默认只返回 30 首；收藏专辑也必须
  /// 使用 album_id 分页，不能用歌单接口的返回条数推断专辑是否完整。
  Future<KugouAlbumSongs?> getAlbumSongsAll(String albumId) async {
    const pageSize = 30;
    const maxPages = 1000;
    // total 异常为 0（服务端未返回）时的兜底页数上限，防止请求风暴。
    const noTotalMaxPages = 50;
    final songs = <KugouSongDetail>[];
    var total = 0;
    for (var page = 1; page <= maxPages; page++) {
      final result = await getAlbumSongs(
        albumId,
        page: page,
        pagesize: pageSize,
      );
      if (result == null) return null;
      if (page == 1) total = result.total;
      songs.addAll(result.songs);
      if ((total > 0 && songs.length >= total) ||
          result.songs.length < pageSize) {
        break;
      }
      // total≤0 时无法用 total 判断结尾，靠连续满页推断；
      // 超过兜底上限就停，避免无限翻页。
      if (total <= 0 && page >= noTotalMaxPages) break;
    }
    return KugouAlbumSongs(songs: songs, total: total);
  }

  Future<List<KugouSongDetail>?> getPlaylistTrackAll({
    required String id,
    int page = 1,
    int pagesize = 30,
  }) async {
    final params = <String, dynamic>{
      'global_collection_id': id,
      'page': page,
      'pagesize': pagesize,
    };
    final json = await _get(
      KugouEndpoints.playlistTrackAll,
      queryParameters: params,
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list = data['list'] ?? data['songs'] ?? data['info'] ?? [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouSongDetail>?> getPlaylistTrackAllNew({
    required String listid,
    int page = 1,
    int pagesize = 30,
  }) async {
    final json = await _get(
      KugouEndpoints.playlistTrackAllNew,
      queryParameters: {'listid': listid, 'page': page, 'pagesize': pagesize},
    );
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list = data['list'] ?? data['songs'] ?? data['info'] ?? [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<List<KugouSongDetail>?> getLastestSongsListen() async {
    final json = await _get(KugouEndpoints.lastestSongsListen);
    if (json == null) return null;
    try {
      final data = json['data'] as Map<String, dynamic>? ?? json;
      final list = data['list'] ?? data['songs'] ?? data['info'] ?? [];
      return (list as List<dynamic>)
          .map((e) => KugouSongDetail.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getYouthListenSong() async {
    return await _get(KugouEndpoints.youthListenSong);
  }

  Future<Map<String, dynamic>?> getYouthUserSong(String userId) async {
    return await _get(
      KugouEndpoints.youthUserSong,
      queryParameters: {'userid': userId},
    );
  }

  Future<Map<String, dynamic>?> getYouthDynamic() async {
    return await _get(KugouEndpoints.youthDynamic);
  }

  Future<Map<String, dynamic>?> getYouthDynamicRecent() async {
    return await _get(KugouEndpoints.youthDynamicRecent);
  }

  Future<Map<String, dynamic>?> getPrivilegeLite(
    String hash, {
    String? albumId,
  }) async {
    return await _get(
      KugouEndpoints.privilegeLite,
      queryParameters: {
        'hash': hash,
        if (albumId != null && albumId.isNotEmpty) 'album_id': albumId,
      },
    );
  }

  Future<Map<String, dynamic>?> getAlbumShop(String albumId) async {
    return await _get(
      KugouEndpoints.albumShop,
      queryParameters: {'album_id': albumId},
    );
  }

  Future<Map<String, dynamic>?> getArtistLists(String artistId) async {
    return await _get(
      KugouEndpoints.artistLists,
      queryParameters: {'singerid': artistId},
    );
  }

  Future<Map<String, dynamic>?> getArtistHonour(String artistId) async {
    return await _get(
      KugouEndpoints.artistHonour,
      queryParameters: {'singerid': artistId},
    );
  }

  Future<Map<String, dynamic>?> getPcDiantai() async {
    return await _get(KugouEndpoints.pcDiantai);
  }

  Future<Map<String, dynamic>?> getImages(
    String hash, {
    bool noCache = false,
  }) async {
    return await _get(
      KugouEndpoints.images,
      queryParameters: {'hash': hash},
      noCache: noCache,
    );
  }

  Future<Map<String, dynamic>?> getImagesAudio(String hash) async {
    return await _get(
      KugouEndpoints.imagesAudio,
      queryParameters: {'hash': hash},
    );
  }

  Future<Map<String, dynamic>?> getKrmAudio(String hash) async {
    return await _get(KugouEndpoints.krmAudio, queryParameters: {'hash': hash});
  }

  /// 按 `album_audio_id` 拉取歌曲的歌手署名（id + 名，`authors.base`）。
  ///
  /// 上游 `/krm/audio?fields=base,authors.base`：`authors[].base` 带
  /// `author_id`/`author_name`（注意按 hash 查拿不到作者，必须传
  /// `album_audio_id`）。用于缺失 `artistCredits` 的旧缓存 / 本地匹配等场景
  /// 精确解析歌手 id，避免退回同名搜索误配。
  Future<List<SongArtistCredit>> getKrmAudioAuthorCredits(
    String albumAudioId,
  ) async {
    if (albumAudioId.isEmpty) return const [];
    final json = await _get(
      KugouEndpoints.krmAudio,
      queryParameters: {
        'album_audio_id': albumAudioId,
        'fields': 'base,authors.base',
      },
    );
    try {
      final data = json?['data'];
      if (data is! List) return const [];
      for (final entry in data) {
        if (entry is! Map) continue;
        final authors = entry['authors'];
        if (authors is! List) continue;
        final credits = <SongArtistCredit>[];
        for (final author in authors) {
          if (author is! Map) continue;
          final base = author['base'];
          final map = base is Map ? base : author;
          final id = (map['author_id'] ?? '').toString().trim();
          final name = (map['author_name'] ?? '').toString().trim();
          if (id.isEmpty && name.isEmpty) continue;
          credits.add(SongArtistCredit(id: id, name: name));
        }
        if (credits.isNotEmpty) return credits;
      }
    } catch (_) {
      // 单条脏数据按无署名处理，交给上层兜底。
    }
    return const [];
  }

  Future<Map<String, dynamic>?> getKmrAudioMv(String hash) async {
    return await _get(
      KugouEndpoints.kmrAudioMv,
      queryParameters: {'hash': hash},
    );
  }

  /// 伴奏匹配（上游 optimal_matching_accompany_2_listen.do）：返回这首歌的最佳伴奏曲目。
  /// [mixId] 即 MixSongID（album_audio_id）；[fileName] 为 "歌手 - 歌名" 匹配提示，可空。
  Future<KugouAccompany?> getAudioAccompany({
    required String hash,
    required String mixId,
    String fileName = '',
  }) async {
    final json = await _get(
      KugouEndpoints.audioAccompany,
      queryParameters: {
        'hash': hash,
        'mixId': mixId,
        'fileName': fileName,
      },
    );
    if (json == null) return null;
    try {
      return KugouAccompany.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  /// K 歌数量（get_total_opus_num_v02.do）：这首歌在酷狗 K 歌曲库的作品总数，
  /// 入参取自 [getAudioAccompany] 的返回（songid/singername/hash）。
  Future<KugouAudioKtvTotal?> getAudioKtvTotal({
    required String songId,
    required String singerName,
    required String songHash,
  }) async {
    final json = await _get(
      KugouEndpoints.audioKtvTotal,
      queryParameters: {
        'songId': songId,
        'singerName': singerName,
        'songHash': songHash,
      },
    );
    if (json == null) return null;
    try {
      return KugouAudioKtvTotal.fromJson(json);
    } catch (e) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> getYouthVip() async {
    return await _get(KugouEndpoints.youthVip);
  }

  /// 解析一次广告领取响应的结果（纯函数，便于单测）。
  /// 与 kgcheckin main.js 判定一致：status==1 成功；error_code==30002 次数用光；其余失败。
  static AdClaimOutcome parseAdClaimOutcome(Map<String, dynamic>? resp) {
    if (resp == null) return AdClaimOutcome.failure;
    if (resp['status'] == 1) return AdClaimOutcome.success;
    if (resp['error_code'] == 30002) return AdClaimOutcome.quotaDone;
    return AdClaimOutcome.failure;
  }

  /// 听歌上报领取 VIP（/youth/listen/song → /youth/v2/report/listen_song）。
  /// error_code 130012 = 今日已领取。
  Future<Map<String, dynamic>?> listenSong() {
    return _post(KugouEndpoints.youthListenSong);
  }

  /// 广告播放上报领取 VIP（/youth/vip → /youth/v1/ad/play_report）。
  /// error_code 30002 = 今日次数已用光。
  Future<Map<String, dynamic>?> claimAdVip() {
    return _post(KugouEndpoints.youthVip);
  }

  Future<Map<String, dynamic>?> getYouthUnionVip() async {
    return await _get(KugouEndpoints.youthUnionVip);
  }

  /// 领取每日畅听会员（基础签到）
  ///
  /// 保持 POST 方式（与云服务器兼容性最好）。
  /// 传 receive_day 作为 body，云服务器 module 会读取 params.body.receive_day。
  Future<Map<String, dynamic>?> claimDayVip(String receiveDay) async {
    return await _userDataWithRetry(
      '签到领取畅听VIP',
      () => _post(
        KugouEndpoints.youthDayVip,
        data: {'receive_day': receiveDay},
      ),
    );
  }

  /// 升级每日概念会员（概念版双签到第二步）
  ///
  /// 保持 POST 方式。云服务器 app.use 接受所有方法，
  /// module 代码与 EchoMusic 后端（MakcRe/KuGouMusicApi）完全一致。
  Future<Map<String, dynamic>?> upgradeDayVip() async {
    return await _userDataWithRetry(
      '签到升级概念版',
      () => _post(KugouEndpoints.youthDayVipUpgrade),
    );
  }

  /// 获取验证码格式（/get/verify/info）。
  /// 签到/登录等接口返回 error_code=20028 时，响应中一般带 eventid（ssaCode），
  /// 用该 eventid 查询验证类型（v_type=23 腾讯滑块 / 32 短信）与 txappid。
  Future<Map<String, dynamic>?> getVerifyInfo(String eventid) async {
    return await _get(
      KugouEndpoints.getVerifyInfo,
      queryParameters: {'eventid': eventid},
      noCache: true,
    );
  }

  /// 提交验证码完成二次验证（/verify/user/info）。
  /// sid/edt 由本地 Rust 服务器自动生成（行为指纹模拟），前端无需传。
  Future<Map<String, dynamic>?> verifyUserInfo({
    required String eventid,
    required int vType,
    required String verifycode,
  }) async {
    return await _get(
      KugouEndpoints.verifyUserInfo,
      queryParameters: {
        'eventid': eventid,
        'v_type': vType,
        'verifycode': verifycode,
      },
      noCache: true,
    );
  }

  Future<Map<String, dynamic>?> getYouthMonthVipRecord({String? month}) async {
    final query = <String, dynamic>{};
    if (month != null && month.isNotEmpty) {
      query['month'] = month;
    }
    return await _get(
      KugouEndpoints.youthMonthVipRecord,
      queryParameters: query.isNotEmpty ? query : null,
    );
  }

  /// 听歌识曲：发送 PCM 音频数据识别歌曲
  Future<Map<String, dynamic>?> audioMatch(Uint8List pcmData) async {
    return await _postBinary(
      KugouEndpoints.audioMatch,
      body: pcmData,
      queryParameters: {'timestamp': DateTime.now().millisecondsSinceEpoch},
    );
  }

  // ==================== 社区音效 (get/model) ====================

  /// 获取社区音效列表（/get/model → ocean/v6/sound/list）。
  ///
  /// [sort] 排序方式：2=默认，3=最热，4=最新；[pagesize] 每页数量，默认 30。
  /// 响应 `{ status: 1, data: [ {id, name, classify, tag_name, sound, intro, ...} ] }`，
  /// classify=2 为官方蝰蛇音效，classify=3 为社区音效。
  Future<Map<String, dynamic>?> getSoundModel({
    int sort = 2,
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.soundModel,
      queryParameters: {'sort': sort, 'page': page, 'pagesize': pagesize},
    );
  }

  /// 耳机品牌列表。
  Future<Map<String, dynamic>?> getEffectBrands({
    int sort = 1,
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.effectBrand,
      queryParameters: {'sort': sort, 'page': page, 'pagesize': pagesize},
    );
  }

  /// 指定耳机品牌的型号/音效列表。
  Future<Map<String, dynamic>?> getEffectBrandDetail({
    required int brandId,
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.effectBrandDetail,
      queryParameters: {
        'brand_id': brandId,
        'page': page,
        'pagesize': pagesize,
      },
    );
  }

  /// 通用耳机/当前设备匹配音效。
  Future<Map<String, dynamic>?> getEffectMatch() async {
    return await _get(KugouEndpoints.effectMatch);
  }

  /// 明星定制音效列表。
  Future<Map<String, dynamic>?> getArtistEffects({
    int page = 1,
    int pagesize = 30,
  }) async {
    return await _get(
      KugouEndpoints.effectArtist,
      queryParameters: {'page': page, 'pagesize': pagesize},
    );
  }

  // ==================== 外部歌单导入 (import/playlist) ====================
  // HTTP 服务模式存在响应缓存，每次调用附加变化的 timestamp 查询参数。

  Map<String, dynamic> _importTs() => {
    'timestamp': DateTime.now().millisecondsSinceEpoch,
  };

  /// 链接导入：operation=add_task、task_type=0、url=外部歌单链接。
  Future<Map<String, dynamic>?> importPlaylistByUrl(String url) async {
    return await _post(
      KugouEndpoints.importPlaylist,
      data: {'operation': 'add_task', 'task_type': 0, 'url': url},
      queryParameters: _importTs(),
      noCache: true,
    );
  }

  /// 截图导入第一步：逐张上传截图（同一次导入使用相同 [taskSn]）。
  /// [imgBase64] 允许带 `data:image/xxx;base64,` 前缀，服务端会剥离。
  Future<Map<String, dynamic>?> importPlaylistSubmitImg({
    required String taskSn,
    required String imgBase64,
  }) async {
    return await _post(
      KugouEndpoints.importPlaylist,
      data: {
        'operation': 'submit_img',
        'task_sn': taskSn,
        'img_base64': imgBase64,
      },
      queryParameters: _importTs(),
      noCache: true,
    );
  }

  /// 截图导入第二步：截图上传完毕后创建云端导入任务。
  /// [taskSn] 需与 submit_img 一致；[listid] 目标歌单 ID（0 表示新建），
  /// [listName] 新建歌单名称。
  Future<Map<String, dynamic>?> importPlaylistByImages({
    required String taskSn,
    required String listid,
    String? listName,
  }) async {
    final data = <String, dynamic>{
      'operation': 'add_task',
      'task_type': 1,
      'task_sn': taskSn,
      'listid': listid,
    };
    if (listName != null && listName.isNotEmpty) {
      data['list_name'] = listName;
    }
    return await _post(
      KugouEndpoints.importPlaylist,
      data: data,
      queryParameters: _importTs(),
      noCache: true,
    );
  }

  /// 查询导入任务数量：operation=task_count，[classify] 默认 1。
  Future<Map<String, dynamic>?> importPlaylistTaskCount({
    int classify = 1,
  }) async {
    return await _post(
      KugouEndpoints.importPlaylist,
      data: {'operation': 'task_count', 'classify': classify},
      queryParameters: _importTs(),
      noCache: true,
    );
  }

  /// 查询导入任务状态：operation=query_task_status、ids=[任务 ID]。
  /// 状态 3=成功、>=10=失败、其余=处理中。
  Future<Map<String, dynamic>?> importPlaylistQueryTaskStatus(
    List<int> ids,
  ) async {
    return await _post(
      KugouEndpoints.importPlaylist,
      data: {'operation': 'query_task_status', 'ids': ids},
      queryParameters: _importTs(),
      noCache: true,
    );
  }

  /// 查询导入结果：operation=query_task。
  /// 注意 [listid] 是导入后的歌单 ID，不是任务 ID。
  Future<Map<String, dynamic>?> importPlaylistQueryTask({
    required String listid,
    int page = 1,
    int pagesize = 30,
    bool showMissed = true,
  }) async {
    return await _post(
      KugouEndpoints.importPlaylist,
      data: {
        'operation': 'query_task',
        'listid': listid,
        'page': page,
        'pagesize': pagesize,
        'show_missed': showMissed ? 1 : 0,
      },
      queryParameters: _importTs(),
      noCache: true,
    );
  }
}
