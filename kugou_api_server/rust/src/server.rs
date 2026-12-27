//! HTTP server replicating `server.js` + `util/apicache.js` middleware chain.
//!
//! Middleware order (matching Express):
//!  1. CORS (+ OPTIONS 204)
//!  2. cookie parse + platform-cookie injection
//!  3. body parse (json / urlencoded / octet-stream)
//!  4. apicache (2 minutes, only status 200 cached)
//!  5. module route dispatch

use crate::cache::{CacheEntry, CACHE};
use crate::device::DeviceConfig;
use crate::modules::{Ctx, ModuleFn};
use crate::request::{BodyValue, ModuleResponse};
use crate::util::{json_stringify, percent_decode, percent_decode_preserve_plus};
use serde_json::{json, Map, Value};
use std::io::Read;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};
use tiny_http::{Header, Method, Request, Response, Server};

/// apicache '2 minutes' = 120000 ms.
const CACHE_DURATION: f64 = 120.0;
const CACHE_DURATION_MS: u64 = 120_000;
/// 有界请求线程数；动态封面长流共享总额，但单独限额以留出普通API容量。
const MAX_ACTIVE_REQUESTS: usize = 32;
const MAX_ACTIVE_MEDIA_STREAMS: usize = 2;
const MAX_ACTIVE_UPLOADS: usize = 1;
const MAX_JSON_BODY_BYTES: usize = 4 * 1024 * 1024;
const MAX_GENERIC_BODY_BYTES: usize = 1024 * 1024;
const MAX_BINARY_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_CLOUD_UPLOAD_BYTES: usize = 128 * 1024 * 1024;

struct RunningServer {
    generation: u64,
    port: u16,
    stop: Arc<AtomicBool>,
    server: Arc<Server>,
    listener_thread: JoinHandle<()>,
}

#[derive(Default)]
struct ServerState {
    generation: u64,
    active: Option<RunningServer>,
}

static SERVER_STATE: OnceLock<Mutex<ServerState>> = OnceLock::new();
static ACTIVE_REQUESTS: AtomicUsize = AtomicUsize::new(0);
static ACTIVE_MEDIA_STREAMS: AtomicUsize = AtomicUsize::new(0);
static ACTIVE_UPLOADS: AtomicUsize = AtomicUsize::new(0);

struct UploadGuard;

impl UploadGuard {
    fn try_acquire() -> Option<Self> {
        increment_if_below(&ACTIVE_UPLOADS, MAX_ACTIVE_UPLOADS).then(|| Self)
    }
}

impl Drop for UploadGuard {
    fn drop(&mut self) {
        ACTIVE_UPLOADS.fetch_sub(1, Ordering::AcqRel);
    }
}

struct ActiveRequestGuard<'a> {
    active_requests: &'a AtomicUsize,
    active_media_streams: Option<&'a AtomicUsize>,
}

impl ActiveRequestGuard<'static> {
    fn enter(is_media_stream: bool) -> Option<Self> {
        Self::enter_with(
            &ACTIVE_REQUESTS,
            &ACTIVE_MEDIA_STREAMS,
            is_media_stream,
            MAX_ACTIVE_REQUESTS,
            MAX_ACTIVE_MEDIA_STREAMS,
        )
    }
}

impl<'a> ActiveRequestGuard<'a> {
    fn enter_with(
        active_requests: &'a AtomicUsize,
        active_media_streams: &'a AtomicUsize,
        is_media_stream: bool,
        max_requests: usize,
        max_media_streams: usize,
    ) -> Option<Self> {
        if !increment_if_below(active_requests, max_requests) {
            return None;
        }
        if is_media_stream && !increment_if_below(active_media_streams, max_media_streams) {
            active_requests.fetch_sub(1, Ordering::AcqRel);
            return None;
        }
        Some(Self {
            active_requests,
            active_media_streams: is_media_stream.then_some(active_media_streams),
        })
    }
}

impl Drop for ActiveRequestGuard<'_> {
    fn drop(&mut self) {
        self.active_requests.fetch_sub(1, Ordering::AcqRel);
        if let Some(counter) = self.active_media_streams {
            counter.fetch_sub(1, Ordering::AcqRel);
        }
    }
}

fn increment_if_below(counter: &AtomicUsize, limit: usize) -> bool {
    let mut current = counter.load(Ordering::Acquire);
    loop {
        if current >= limit {
            return false;
        }
        match counter.compare_exchange_weak(
            current,
            current + 1,
            Ordering::AcqRel,
            Ordering::Acquire,
        ) {
            Ok(_) => return true,
            Err(actual) => current = actual,
        }
    }
}

fn request_body_limit(path: &str, content_type: &str) -> usize {
    if path == "/user/cloud/upload" && content_type.contains("application/octet-stream") {
        MAX_CLOUD_UPLOAD_BYTES
    } else if content_type.contains("application/octet-stream") {
        MAX_BINARY_BODY_BYTES
    } else if content_type.contains("application/json")
        || content_type.contains("application/x-www-form-urlencoded")
    {
        MAX_JSON_BODY_BYTES
    } else {
        MAX_GENERIC_BODY_BYTES
    }
}

fn body_exceeds_declared_limit(
    headers: &std::collections::HashMap<String, String>,
    limit: usize,
) -> bool {
    headers
        .get("content-length")
        .and_then(|value| value.trim().parse::<u64>().ok())
        .is_some_and(|length| length > limit as u64)
}

fn read_bounded_body(reader: impl Read, limit: usize) -> std::io::Result<Vec<u8>> {
    let mut body = Vec::new();
    reader.take(limit as u64 + 1).read_to_end(&mut body)?;
    if body.len() > limit {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            "request body exceeds configured limit",
        ));
    }
    Ok(body)
}

fn server_state() -> MutexGuard<'static, ServerState> {
    SERVER_STATE
        .get_or_init(|| Mutex::new(ServerState::default()))
        .lock()
        .unwrap_or_else(|error| error.into_inner())
}

/// data_dir（持久化 device_info.json），start() 时写入。
static DATA_DIR: OnceLock<String> = OnceLock::new();

/// P0: 路由表全局缓存。原先每个请求都重新 `register` 165+ 次 push，
/// 改为启动后构建一次，全请求共享（路由是静态注册，不会变化）。
static ROUTES: OnceLock<Vec<(&'static str, ModuleFn)>> = OnceLock::new();

fn routes() -> &'static Vec<(&'static str, ModuleFn)> {
    ROUTES.get_or_init(|| {
        let mut routes: Vec<(&'static str, ModuleFn)> = Vec::new();
        crate::modules::register(&mut routes);
        routes
    })
}

/// Device identity cookies must be stable across process restarts, otherwise
/// every app launch (which restarts this local server) presents a brand-new
/// device upstream and the account accumulates device entries + trips risk
/// control. Delegate to the persisted DeviceConfig (device_info.json) instead
/// of generating a fresh random value each process start.
fn session_guid() -> String {
    DeviceConfig::instance().get_guid()
}

fn session_mid() -> String {
    DeviceConfig::instance().get_mid()
}

fn session_dev() -> String {
    DeviceConfig::instance().get_server_dev().to_uppercase()
}

/// 確認現有服務可連線的時限。
const PROBE_TIMEOUT: Duration = Duration::from_secs(1);
/// 等待 listener 執行緒結束的時限；逾時就放手，不讓啟停流程永久卡住。
const LISTENER_EXIT_TIMEOUT: Duration = Duration::from_secs(2);

/// 執行緒還活著不代表仍能接受連線，以實際連線為準。
fn accepts_connections(port: u16) -> bool {
    let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port));
    std::net::TcpStream::connect_timeout(&addr, PROBE_TIMEOUT).is_ok()
}

/// 在時限內關停一個服務。逾時的執行緒留在背景自行結束，不影響新服務改綁其他埠號。
fn shut_down(running: RunningServer) {
    let RunningServer {
        port,
        stop,
        server,
        listener_thread,
        ..
    } = running;
    stop.store(true, Ordering::SeqCst);
    server.unblock();
    let deadline = Instant::now() + LISTENER_EXIT_TIMEOUT;
    while !listener_thread.is_finished() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(5));
    }
    if !listener_thread.is_finished() {
        log::warn!("[server] listener on port {port} did not exit in time; detaching it");
    } else if listener_thread.join().is_err() {
        log::warn!("[server] listener on port {port} panicked during stop");
    }
}

/// Start the HTTP server on 127.0.0.1.
///
/// - `port == 0`：随机挑选 [10000, 60000] 内的端口（避开系统保留端口与常用
///   服务端口）。若被占用则等待 1s 换下一个，最多尝试 10 次。
/// - `port != 0`：固定端口，单次尝试（失败立即返回 None）。
///
/// 返回 Some(实际端口) 表示启动成功（或已在运行），None 表示失败。
pub fn start(port: u16, data_dir: String) -> Option<u16> {
    let mut state = server_state();
    if let Some(active) = state.active.as_ref() {
        if active.generation == state.generation
            && !active.stop.load(Ordering::SeqCst)
            && !active.listener_thread.is_finished()
            && accepts_connections(active.port)
        {
            return Some(active.port);
        }
    }
    if let Some(stale) = state.active.take() {
        shut_down(stale);
    }
    let _ = DATA_DIR.set(data_dir.clone());
    let _ = DeviceConfig::instance().load_cached(&data_dir);

    let max_attempts: u32 = if port == 0 { 10 } else { 1 };
    let mut attempts: u32 = 0;
    let (server, chosen) = loop {
        let candidate = if port == 0 { random_port() } else { port };
        match Server::http(("127.0.0.1", candidate)) {
            Ok(s) => break (s, candidate),
            Err(_) => {
                attempts += 1;
                if attempts >= max_attempts {
                    return None;
                }
                std::thread::sleep(Duration::from_secs(1));
            }
        }
    };

    let server = Arc::new(server);
    let stop = Arc::new(AtomicBool::new(false));
    let loop_stop = Arc::clone(&stop);
    let loop_server = Arc::clone(&server);
    let listener_thread = match std::thread::Builder::new()
        .name("kugou-http-listener".into())
        .spawn(move || run_loop(loop_server, data_dir, loop_stop))
    {
        Ok(handle) => handle,
        Err(error) => {
            eprintln!("[server] listener thread spawn failed: {error}");
            return None;
        }
    };
    state.generation = state.generation.wrapping_add(1);
    state.active = Some(RunningServer {
        generation: state.generation,
        port: chosen,
        stop,
        server,
        listener_thread,
    });
    Some(chosen)
}

/// 随机端口，范围 [10000, 60000]，避开系统保留端口（<1024）与常见开发服务端口。
fn random_port() -> u16 {
    10000 + (rand::random::<u32>() % 50_001) as u16
}

pub fn stop() {
    // 只在取出服務時持鎖：關停要等執行緒結束，期間不能擋住 start / is_running。
    let active = {
        let mut state = server_state();
        state.generation = state.generation.wrapping_add(1);
        state.active.take()
    };
    if let Some(active) = active {
        shut_down(active);
    }
}

pub fn is_running() -> bool {
    let state = server_state();
    state.active.as_ref().is_some_and(|active| {
        active.generation == state.generation
            && !active.stop.load(Ordering::SeqCst)
            && !active.listener_thread.is_finished()
    })
}

pub fn get_port() -> u16 {
    let state = server_state();
    state
        .active
        .as_ref()
        .filter(|active| active.generation == state.generation)
        .map(|active| active.port)
        .unwrap_or(0)
}

/// 当前所有服务代次中仍在处理的请求数。旧代请求完成前继续占用计数。
pub fn active_request_count() -> usize {
    ACTIVE_REQUESTS.load(Ordering::Acquire)
}

fn run_loop(server: Arc<Server>, data_dir: String, stop: Arc<AtomicBool>) {
    while !stop.load(Ordering::SeqCst) {
        match server.recv() {
            Ok(request) => {
                if stop.load(Ordering::SeqCst) {
                    let _ = request.respond(Response::empty(503));
                    break;
                }
                // 每个请求独立线程处理：云盘上传等耗时请求（分片串行可达数十秒）
                // 不再阻塞其他请求（如列表刷新、搜索），避免串行排队造成"卡住"。
                // 全局状态（CACHE/DeviceConfig/session 常量）均持锁或 OnceLock，并发安全。
                // P0: 减小线程栈（默认 2MB → 256KB），100 并发从 ~200MB 降到 ~25MB。
                let is_media_stream =
                    request.url().split('?').next() == Some("/album/dycover/media");
                let Some(request_guard) = ActiveRequestGuard::enter(is_media_stream) else {
                    let mut response = Response::from_data(
                        br#"{"error":"local_server_busy","retryable":true}"#.to_vec(),
                    )
                    .with_status_code(503);
                    if let Ok(header) =
                        make_header("Content-Type", "application/json; charset=utf-8")
                    {
                        response = response.with_header(header);
                    }
                    let _ = request.respond(response);
                    continue;
                };
                let dd = data_dir.clone();
                if let Err(e) = std::thread::Builder::new()
                    .name("req".into())
                    .stack_size(256 * 1024)
                    .spawn(move || {
                        let _request_guard = request_guard;
                        if let Err(e) = handle_request(request, &dd) {
                            eprintln!("[server] handler error: {}", e);
                        }
                    })
                {
                    eprintln!("[server] spawn handler thread failed: {}", e);
                }
            }
            Err(_) => {
                if stop.load(Ordering::SeqCst) {
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
        }
    }
}

struct Req {
    /// originalUrl = path + query.
    original_url: String,
    headers: std::collections::HashMap<String, String>,
}

fn handle_request(mut request: Request, _data_dir: &str) -> Result<(), String> {
    let method = request.method().clone();
    let url = request.url().to_string();
    let (path, _query_part) = match url.find('?') {
        Some(i) => (url[..i].to_string(), url[i + 1..].to_string()),
        None => (url.clone(), String::new()),
    };

    let mut headers: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for h in request.headers() {
        let k = h.field.as_str().to_string().to_ascii_lowercase();
        let v = h.value.as_str().to_string();
        headers.entry(k).or_insert(v);
    }

    // ---- CORS middleware ----
    let cors_target = path != "/" && !path.contains('.');
    let mut cors_headers: Vec<(String, String)> = Vec::new();
    if cors_target {
        let origin = headers
            .get("origin")
            .cloned()
            .unwrap_or_else(|| "*".to_string());
        cors_headers.push(("Access-Control-Allow-Credentials".into(), "true".into()));
        cors_headers.push(("Access-Control-Allow-Origin".into(), origin));
        cors_headers.push((
            "Access-Control-Allow-Headers".into(),
            "Authorization,X-Requested-With,Content-Type,Cache-Control".into(),
        ));
        cors_headers.push((
            "Access-Control-Allow-Methods".into(),
            "PUT,POST,GET,DELETE,OPTIONS".into(),
        ));
        cors_headers.push(("Content-Type".into(), "application/json; charset=utf-8".into()));
    }
    if method == Method::Options {
        let mut resp = Response::empty(204);
        for (k, v) in &cors_headers {
            resp = resp.with_header(make_header(k, v)?);
        }
        request.respond(resp).map_err(|e| e.to_string())?;
        return Ok(());
    }

    // ---- audio proxy disabled (safety) ----
    if url.starts_with("/audio/proxy") {
        let body = json_stringify(&json!({
            "error": "Audio proxy is disabled. Use the URL from /song/url directly.",
            "reason": "Server traffic limit exceeded. Clients must play audio directly from CDN.",
        }));
        let mut resp = Response::from_data(body.into_bytes()).with_status_code(403);
        for (k, v) in &cors_headers {
            resp = resp.with_header(make_header(k, v)?);
        }
        request.respond(resp).map_err(|e| e.to_string())?;
        return Ok(());
    }

    // ---- 专辑动态封面媒体代理（仅回环；流式转发，不缓冲、不进 apicache、不落盘）----
    // 必须在 apicache 与模块 dispatch 之前特判：
    // ① 模块框架把响应整块缓冲（Response::from_data）后还会写入 120s 内存缓存，
    //    10MB 级 mp4 走模块表会造成内存尖峰与无意义的缓存占用；
    // ② 媒体需要流式转发（Response::new + reader），模块返回类型不支持。
    // 安全：仅接受 album_audio_id（服务端自行解析 CDN 直链），不接受任意 URL，
    // 故不构成通用转发/SSRF 面；服务器本身只监听 127.0.0.1。
    // 并发：run_loop 每请求独立线程，长时流式不会阻塞其它 API 请求。
    if path == "/album/dycover/media" {
        return crate::modules::dycover::handle_media_proxy(request, &url);
    }

    // ---- body parse (route-aware hard limit; chunked/unknown bodies are bounded too) ----
    let ct = headers
        .get("content-type")
        .cloned()
        .unwrap_or_default()
        .to_ascii_lowercase();
    let is_cloud_upload = path == "/user/cloud/upload" && ct.contains("application/octet-stream");
    let body_limit = request_body_limit(&path, &ct);
    let _upload_guard = if is_cloud_upload {
        let Some(guard) = UploadGuard::try_acquire() else {
            let mut response = Response::from_data(
                br#"{"error":"upload_busy","retryable":true}"#.to_vec(),
            )
            .with_status_code(503);
            for (k, v) in &cors_headers {
                response = response.with_header(make_header(k, v)?);
            }
            request.respond(response).map_err(|e| e.to_string())?;
            return Ok(());
        };
        Some(guard)
    } else {
        None
    };
    if body_exceeds_declared_limit(&headers, body_limit) {
        let mut response = Response::from_data(
            br#"{"error":"request_body_too_large","retryable":false}"#.to_vec(),
        )
        .with_status_code(413);
        for (k, v) in &cors_headers {
            response = response.with_header(make_header(k, v)?);
        }
        request.respond(response).map_err(|e| e.to_string())?;
        return Ok(());
    }
    let body_bytes = match read_bounded_body(request.as_reader(), body_limit) {
        Ok(body) => body,
        Err(error) if error.kind() == std::io::ErrorKind::InvalidData => {
            let mut response = Response::from_data(
                br#"{"error":"request_body_too_large","retryable":false}"#.to_vec(),
            )
            .with_status_code(413);
            for (k, v) in &cors_headers {
                response = response.with_header(make_header(k, v)?);
            }
            request.respond(response).map_err(|e| e.to_string())?;
            return Ok(());
        }
        Err(error) => return Err(format!("read request body: {error}")),
    };
    let body_value: Option<Value> = if ct.contains("application/json") {
        match parse_json_body(&body_bytes) {
            Ok(v) => Some(v),
            Err(e) => {
                let mut resp = Response::from_data(e.into_bytes()).with_status_code(400);
                resp = resp.with_header(
                    make_header("Content-Type", "text/plain; charset=utf-8").unwrap(),
                );
                for (k, v) in &cors_headers {
                    resp = resp.with_header(make_header(k, v)?);
                }
                request.respond(resp).map_err(|e| e.to_string())?;
                return Ok(());
            }
        }
    } else if ct.contains("application/x-www-form-urlencoded") {
        Some(parse_qs_body(&body_bytes))
    } else {
        None
    };
    let body_is_buffer = ct.contains("application/octet-stream");

    // ---- apicache: check hit before dispatching ----
    let hostname = headers
        .get("host")
        .map(|h| h.split(':').next().unwrap_or(h).to_string())
        .unwrap_or_else(|| "127.0.0.1".to_string());
    let cache_key = format!("{}{}", hostname, url);
    let bypass = headers.get("x-apicache-bypass").is_some()
        || headers.get("x-apicache-force-fetch").is_some()
        // 登录轮询端点：响应就是「此刻的扫码状态」，缓存 120s 会让前端每轮都
        // 拿到同一个旧状态（实测酷狗/微信/QQ 三条链路都有此问题）。客户端虽然
        // 也会带 x-apicache-bypass，但这里做服务端兜底，避免任何调用方漏带。
        || matches!(
            path.as_str(),
            "/login/qr/check" | "/login/wx/check" | "/login/qq/qr/check"
        )
        // 伴奏对齐：结果完全取决于请求体里的两路 PCM，但 apicache 的 key 只有
        // `host + url`（不含 body），URL 又是恒定的 → 第一次算出的偏移会被复用
        // 给之后所有歌曲。真机实测：四首不同的歌返回完全相同的
        // offset/conf/bpm 四元组（-79/0.777/131.8/131.8 重复出现），
        // 表现为"有的歌永远对不齐"。这类"输入在 body 里"的接口必须绕过缓存。
        || matches!(path.as_str(), "/accompaniment/align")
        // 概念版有状态端点：apicache 的 key 只有 `host + url`（不含 body），
        // 这些接口的语义全在请求体里（上传批次 / 私人FM 的 action / 榜单分页 / 新歌去重历史），
        // 一旦命中缓存就会静默丢上报或永远拿到同一批结果。
        || matches!(
            path.as_str(),
            "/youth/playhistory/upload"
                | "/youth/listen/level/rank"
                | "/ai/free/radio/song"
                | "/newsong/recommend"
        );

    if !bypass {
        if let Some(entry) = CACHE.get_or_init(crate::cache::Cache::new).get(&cache_key) {
            let remaining = (CACHE_DURATION - (crate::cache::now_epoch_secs() - entry.timestamp))
                .max(0.0);
            let cache_control = format!("max-age={:.0}", remaining);
            // entry 为 Arc<CacheEntry>：此处唯一一次 data 拷贝（tiny_http 写 socket 需要所有权）
            let mut resp =
                Response::from_data(entry.data.clone()).with_status_code(entry.status);
            for (k, v) in &cors_headers {
                resp = resp.with_header(make_header(k, v)?);
            }
            for (k, v) in &entry.headers {
                if k.eq_ignore_ascii_case("cache-control") {
                    continue;
                }
                resp = resp.with_header(make_header(k, v)?);
            }
            resp = resp.with_header(make_header("cache-control", &cache_control)?);
            request.respond(resp).map_err(|e| e.to_string())?;
            return Ok(());
        }
    }

    // ---- cookie parse (Express middleware) ----
    let mut cookies: Map<String, Value> = Map::new();
    if let Some(cookie_header) = headers.get("cookie") {
        parse_express_cookies(cookie_header, &mut cookies);
    }

    // platform-cookie injection
    let cookie_suffix = "; PATH=/";
    let mut set_cookies: Vec<String> = Vec::new();
    ensure_cookie(
        &mut cookies,
        "KUGOU_API_PLATFORM",
        "undefined",
        cookie_suffix,
        &mut set_cookies,
    );
    ensure_cookie(
        &mut cookies,
        "KUGOU_API_MID",
        &session_mid(),
        cookie_suffix,
        &mut set_cookies,
    );
    ensure_cookie(
        &mut cookies,
        "KUGOU_API_GUID",
        &session_guid(),
        cookie_suffix,
        &mut set_cookies,
    );
    ensure_cookie(
        &mut cookies,
        "KUGOU_API_DEV",
        &session_dev(),
        cookie_suffix,
        &mut set_cookies,
    );
    // 持久化 dfid 兜底：新建/删除歌单等写操作依赖 dfid cookie；若客户端
    // 丢失 dfid 或写请求先于 register 到达，dfid 会降级为 "-" 被上游风控拒。
    // 已知 dfid 时随每个响应回填，与其它平台 cookie 一致，确保写请求稳定持
    // 有真实 dfid（与 device_info.json 相同，不会因冷启动变化）。
    let persisted_dfid = DeviceConfig::instance().get_dfid();
    if !persisted_dfid.is_empty() && persisted_dfid != "-" {
        ensure_cookie(
            &mut cookies,
            "dfid",
            &persisted_dfid,
            cookie_suffix,
            &mut set_cookies,
        );
    }
    ensure_cookie(
        &mut cookies,
        "KUGOU_API_MAC",
        "02:00:00:00:00:00",
        cookie_suffix,
        &mut set_cookies,
    );

    // ---- build query object ----
    let req = Req {
        original_url: url.clone(),
        headers,
    };
    let binary_body: Option<Arc<[u8]>> = body_is_buffer.then(|| Arc::from(body_bytes));

    let query = build_query(&req, &cookies, &body_value, body_is_buffer);
    let no_cookie = query_truthy(&query, "noCookie");

    // ---- module dispatch ----
    // P0: 复用全局缓存的路由表（OnceLock 启动时构建一次），避免每请求重建 165+ 项
    for (route, module_fn) in routes() {
        if prefix_match(route, &path) {
            let ctx = Ctx {
                ip: String::new(),
                body_bytes: binary_body.clone(),
            };
            let result = module_fn(&query, &ctx);
            return respond_module(request, result, &cors_headers, &mut set_cookies, no_cookie, &cache_key, bypass, *route == "/register/dev");
        }
    }

    // 404 fallback (Express default "Cannot GET /path")
    let body = format!("Cannot {} {}", method_name(&method), path);
    let mut resp = Response::from_data(body.into_bytes()).with_status_code(404);
    resp = resp.with_header(make_header("Content-Type", "text/html; charset=utf-8")?);
    for (k, v) in &cors_headers {
        resp = resp.with_header(make_header(k, v)?);
    }
    request.respond(resp).map_err(|e| e.to_string())?;
    Ok(())
}

fn respond_module(
    request: Request,
    result: Result<ModuleResponse, ModuleResponse>,
    cors_headers: &[(String, String)],
    set_cookies: &mut Vec<String>,
    no_cookie: bool,
    cache_key: &str,
    bypass: bool,
    is_register_dev: bool,
) -> Result<(), String> {
    let mut mr = result.unwrap_or_else(|e| e);
    let status = mr.status;

    if is_register_dev && status == 200 {
        persist_registered_device(&mr.body);
    }

    let mut headers: Vec<(String, String)> = Vec::new();
    for (k, v) in cors_headers {
        headers.push((k.clone(), v.clone()));
    }
    for c in set_cookies.iter() {
        headers.push(("Set-Cookie".to_string(), c.clone()));
    }
    if !no_cookie {
        for c in &mr.cookie {
            headers.push(("Set-Cookie".to_string(), format!("{}; PATH=/", c)));
        }
    }
    for (k, v) in &mr.headers {
        headers.push((k.clone(), v.clone()));
    }

    // ---- 流式响应体（云盘上传 NDJSON 进度流）----
    // 不缓冲、不进 apicache（进度类响应无缓存意义且体积不可预知）、
    // 不带 max-age。data_length=None → tiny_http 走 chunked 边读边发
    //（同 /album/dycover/media 的流式转发）。respond 会阻塞到流结束，
    // 因此本请求的 ActiveRequestGuard/UploadGuard 仍覆盖整个上传生命周期。
    if matches!(mr.body, BodyValue::Stream(_)) {
        // 仅在确为流式体时才取走 reader；普通 Json/Bytes 体绝不触碰
        //（mem::replace 必须放在 matches! 守卫之内，否则会把真实响应覆盖成 null）。
        let reader = match std::mem::replace(&mut mr.body, BodyValue::Json(json!(null))) {
            BodyValue::Stream(r) => r,
            _ => unreachable!("guarded by matches! above"),
        };
        headers.push(("cache-control".to_string(), "no-store".to_string()));
        let mut tiny_headers: Vec<tiny_http::Header> = Vec::with_capacity(headers.len());
        for (k, v) in &headers {
            tiny_headers.push(make_header(k, v)?);
        }
        // data_length=None → tiny_http 用 chunked 编码边读边发（同 /album/dycover/media）
        let resp = Response::new(tiny_http::StatusCode(status), tiny_headers, reader, None, None);
        return request.respond(resp).map_err(|e| e.to_string());
    }

    if status == 200 {
        headers.push(("cache-control".to_string(), "max-age=120".to_string()));
    } else {
        headers.push((
            "cache-control".to_string(),
            "no-cache, no-store, must-revalidate".to_string(),
        ));
    }

    let body = mr.body.to_bytes();

    if status == 200 && !bypass {
        let entry = CacheEntry {
            status,
            headers: headers.clone(),
            data: body.clone(),
            timestamp: crate::cache::now_epoch_secs(),
            expire: Instant::now() + Duration::from_millis(CACHE_DURATION_MS),
        };
        CACHE.get_or_init(crate::cache::Cache::new).put(cache_key.to_string(), entry);
    }

    let mut resp = Response::from_data(body).with_status_code(status);
    for (k, v) in &headers {
        resp = resp.with_header(make_header(k, v)?);
    }
    request.respond(resp).map_err(|e| e.to_string())
}

fn make_header(k: &str, v: &str) -> Result<Header, String> {
    Header::from_bytes(k.as_bytes(), v.as_bytes()).map_err(|_| format!("bad header {}:{}", k, v))
}

/// /register/dev 成功后（status==1），把 dfid/mid 写入 DeviceConfig 并持久化
/// device_info.json（等价 server.js registerDeviceAndGetDfid）。
fn persist_registered_device(body: &BodyValue) {
    let j = body.to_json();
    if j.get("status").and_then(Value::as_i64) != Some(1) {
        return;
    }
    let data = j.get("data");
    let dfid = data
        .and_then(|d| d.get("dfid"))
        .and_then(Value::as_str)
        .unwrap_or("");
    if dfid.is_empty() {
        return;
    }
    let mid = data.and_then(|d| d.get("mid")).and_then(Value::as_str);
    let dev = DeviceConfig::instance();
    dev.set_dfid(dfid);
    if let Some(m) = mid {
        if !m.is_empty() {
            dev.set_mid(m);
        }
    }
    if let Some(dir) = DATA_DIR.get() {
        dev.save(dir, dfid, mid);
    }
}

/// Express `app.use('/route')` prefix matching: path == route or path starts with route + '/'.
fn prefix_match(route: &str, path: &str) -> bool {
    if path == route {
        return true;
    }
    path.len() > route.len()
        && path.starts_with(route)
        && path.as_bytes().get(route.len()) == Some(&b'/')
}

fn method_name(m: &Method) -> &str {
    match m {
        Method::Get => "GET",
        Method::Post => "POST",
        Method::Put => "PUT",
        Method::Delete => "DELETE",
        Method::Head => "HEAD",
        Method::Options => "OPTIONS",
        Method::Patch => "PATCH",
        _ => "GET",
    }
}

fn query_truthy(q: &Value, key: &str) -> bool {
    match q.get(key) {
        None | Some(Value::Null) => false,
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => !s.is_empty(),
        Some(_) => true,
    }
}

/// Express cookie parser middleware: split on ';', first '=', decode, trim.
fn parse_express_cookies(cookie: &str, out: &mut Map<String, Value>) {
    for pair in cookie.split(';') {
        let pair = pair.trim();
        if pair.is_empty() {
            continue;
        }
        if let Some(crack) = pair.find('=') {
            if crack < 1 || crack == pair.len() - 1 {
                continue;
            }
            let key = percent_decode_preserve_plus(&pair[..crack]).trim().to_string();
            let val = percent_decode_preserve_plus(&pair[crack + 1..]).trim().to_string();
            out.insert(key, json!(val));
        }
    }
}

fn ensure_cookie(
    cookies: &mut Map<String, Value>,
    key: &str,
    value: &str,
    suffix: &str,
    out: &mut Vec<String>,
) {
    if !cookies.contains_key(key) {
        cookies.insert(key.to_string(), json!(value));
        out.push(format!("{}={}{}", key, value, suffix));
    }
}

/// util/util.js cookieToJson: split ';', each part split('='), obj[arr[0]] = arr[1].
fn cookie_to_json(s: &str) -> Value {
    let mut obj = Map::new();
    for part in s.split(';') {
        let mut arr = part.splitn(2, '=');
        let k = arr.next().unwrap_or("").trim();
        let v = arr.next().unwrap_or("");
        obj.insert(k.to_string(), json!(v));
    }
    Value::Object(obj)
}

/// qs-style query parse (Express default 'extended'). Handles flat keys,
/// `cookie[...]` nesting and repeated keys → arrays.
fn parse_query(s: &str) -> Value {
    let mut root = Map::new();
    for pair in s.split('&') {
        if pair.is_empty() {
            continue;
        }
        let (raw_key, raw_val) = match pair.split_once('=') {
            Some((k, v)) => (k, v),
            None => (pair, ""),
        };
        // 查询参数中的 + 表示空格；真实加号由 %2B 编码，解码后仍保留。
        let val = percent_decode(raw_val);
        if raw_key.ends_with(']') {
            // cookie[token] / cookie[] / cookie[token][x]
            let open = raw_key.find('[');
            if let Some(open) = open {
                let base = &raw_key[..open];
                let base = percent_decode_preserve_plus(base);
                let inner = &raw_key[open..];
                let mut target = root
                    .get(&base)
                    .cloned()
                    .unwrap_or_else(|| json!({}));
                insert_nested(&mut target, inner, &val);
                root.insert(base, target);
                continue;
            }
        }
        let key = percent_decode_preserve_plus(raw_key);
        insert_flat(&mut root, key, json!(val));
    }
    Value::Object(root)
}

fn insert_nested(target: &mut Value, path: &str, val: &str) {
    // path like "[token]" or "[]" or "[token][x]"
    let trimmed = path
        .strip_prefix('[')
        .and_then(|s| s.strip_suffix(']'))
        .unwrap_or(path);
    if trimmed.is_empty() {
        // [] → append to array
        let arr = target.as_array_mut();
        match arr {
            Some(a) => a.push(json!(val)),
            None => {
                *target = json!([val]);
            }
        }
        return;
    }
    let obj = target.as_object_mut();
    match obj {
        Some(m) => {
            if let Some(existing) = m.get_mut(trimmed) {
                match existing {
                    Value::String(_) | Value::Number(_) | Value::Bool(_) => {
                        m.insert(trimmed.to_string(), json!(val));
                    }
                    _ => {
                        m.insert(trimmed.to_string(), json!(val));
                    }
                }
            } else {
                m.insert(trimmed.to_string(), json!(val));
            }
        }
        None => {
            let mut m = Map::new();
            m.insert(trimmed.to_string(), json!(val));
            *target = Value::Object(m);
        }
    }
}

fn insert_flat(root: &mut Map<String, Value>, key: String, val: Value) {
    match root.get(&key) {
        Some(Value::Array(a)) => {
            let mut a = a.clone();
            a.push(val);
            root.insert(key, Value::Array(a));
        }
        Some(_) => {
            let prev = root.get(&key).cloned().unwrap_or(Value::Null);
            root.insert(key, Value::Array(vec![prev, val]));
        }
        None => {
            root.insert(key, val);
        }
    }
}

fn parse_json_body(body: &[u8]) -> Result<Value, String> {
    let text = String::from_utf8_lossy(body);
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Ok(json!({}));
    }
    serde_json::from_str::<Value>(trimmed).map_err(|e| format!("{}", e))
}

fn parse_qs_body(body: &[u8]) -> Value {
    let text = String::from_utf8_lossy(body);
    parse_query(&text)
}

/// Build the merged `query` object (server.js Step 2-4).
fn build_query(
    req: &Req,
    cookies: &Map<String, Value>,
    body_value: &Option<Value>,
    body_is_buffer: bool,
) -> Value {
    let (_, query_part) = match req.original_url.find('?') {
        Some(i) => (&req.original_url[..i], &req.original_url[i + 1..]),
        None => (&req.original_url[..], ""),
    };
    let mut req_query = parse_query(query_part);

    // cookieToJson(decode(item.cookie)) for query and body string cookies
    if let Some(obj) = req_query.as_object_mut() {
        if let Some(Value::String(cs)) = obj.get("cookie").cloned() {
            let decoded = percent_decode_preserve_plus(&cs);
            obj.insert("cookie".to_string(), cookie_to_json(&decoded));
        }
    }
    let mut body_query = body_value.clone();
    if let Some(Value::Object(obj)) = body_query.as_mut() {
        if let Some(Value::String(cs)) = obj.get("cookie").cloned() {
            let decoded = percent_decode_preserve_plus(&cs);
            obj.insert("cookie".to_string(), cookie_to_json(&decoded));
        }
    }

    // merged cookie = Object.assign({}, req.cookies, cookieParam)
    let mut merged: Map<String, Value> = cookies.clone();
    if let Some(Value::Object(param)) = req_query.get("cookie") {
        for (k, v) in param {
            merged.insert(k.clone(), v.clone());
        }
    }

    let mut query = Map::new();
    query.insert("cookie".to_string(), Value::Object(merged));

    if let Some(params) = req_query.as_object() {
        for (k, v) in params {
            if k == "cookie" {
                continue;
            }
            query.insert(k.clone(), v.clone());
        }
    }

    if !body_is_buffer {
        if let Some(bv) = body_value {
            query.insert("body".to_string(), bv.clone());
        }
    }

    // Authorization → cookie merge
    if let Some(auth) = req.headers.get("authorization") {
        let auth_cookie = cookie_to_json(auth);
        if let Some(ac) = auth_cookie.as_object() {
            let mut cookie = query.get("cookie").cloned().unwrap_or_else(|| json!({}));
            if let Some(cm) = cookie.as_object_mut() {
                for (k, v) in ac {
                    cm.insert(k.clone(), v.clone());
                }
            }
            query.insert("cookie".to_string(), cookie);
        }
    }

    Value::Object(query)
}

#[cfg(test)]
mod request_capacity_tests {
    use super::*;
    use std::collections::HashMap;

    #[test]
    fn request_bodies_use_route_specific_limits_and_bounded_reads() {
        assert_eq!(
            request_body_limit("/user/cloud/upload", "application/octet-stream"),
            MAX_CLOUD_UPLOAD_BYTES
        );
        assert_eq!(
            request_body_limit("/audio/match", "application/octet-stream"),
            MAX_BINARY_BODY_BYTES
        );
        assert_eq!(
            request_body_limit("/playlist/add", "application/json"),
            MAX_JSON_BODY_BYTES
        );
        assert_eq!(
            request_body_limit("/other", "text/plain"),
            MAX_GENERIC_BODY_BYTES
        );

        assert_eq!(read_bounded_body(&b"1234"[..], 4).unwrap(), b"1234");
        assert_eq!(
            read_bounded_body(&b"12345"[..], 4).unwrap_err().kind(),
            std::io::ErrorKind::InvalidData
        );
    }

    #[test]
    fn declared_oversized_request_is_rejected_before_body_read() {
        let headers = HashMap::from([("content-length".to_string(), "5".to_string())]);
        assert!(body_exceeds_declared_limit(&headers, 4));
        assert!(!body_exceeds_declared_limit(&headers, 5));
        assert!(!body_exceeds_declared_limit(&HashMap::new(), 4));
    }

    #[test]
    fn cloud_upload_permit_is_exclusive_and_released_on_drop() {
        let first = UploadGuard::try_acquire().expect("first upload is admitted");
        assert!(UploadGuard::try_acquire().is_none());
        drop(first);
        assert!(UploadGuard::try_acquire().is_some());
    }

    #[test]
    fn request_permits_bound_total_work_and_reserve_api_capacity() {
        let requests = AtomicUsize::new(0);
        let media = AtomicUsize::new(0);

        let stream = ActiveRequestGuard::enter_with(&requests, &media, true, 3, 1).unwrap();
        assert!(ActiveRequestGuard::enter_with(&requests, &media, true, 3, 1).is_none());
        assert_eq!(requests.load(Ordering::Acquire), 1);
        assert_eq!(media.load(Ordering::Acquire), 1);

        let api_one = ActiveRequestGuard::enter_with(&requests, &media, false, 3, 1).unwrap();
        let api_two = ActiveRequestGuard::enter_with(&requests, &media, false, 3, 1).unwrap();
        assert!(ActiveRequestGuard::enter_with(&requests, &media, false, 3, 1).is_none());
        assert_eq!(requests.load(Ordering::Acquire), 3);

        drop(stream);
        assert_eq!(requests.load(Ordering::Acquire), 2);
        assert_eq!(media.load(Ordering::Acquire), 0);
        let replacement_stream =
            ActiveRequestGuard::enter_with(&requests, &media, true, 3, 1).unwrap();

        drop(api_one);
        drop(api_two);
        drop(replacement_stream);
        assert_eq!(requests.load(Ordering::Acquire), 0);
        assert_eq!(media.load(Ordering::Acquire), 0);
    }

    #[test]
    fn mixed_concurrent_load_never_exceeds_request_or_media_budgets() {
        use std::sync::Barrier;
        use std::thread;

        const REQUEST_LIMIT: usize = 6;
        const MEDIA_LIMIT: usize = 2;
        const WORKERS: usize = 16;
        const ITERATIONS: usize = 600;

        let requests = AtomicUsize::new(0);
        let media = AtomicUsize::new(0);
        let peak_requests = AtomicUsize::new(0);
        let peak_media = AtomicUsize::new(0);
        let start = Arc::new(Barrier::new(WORKERS));
        let request_counter = &requests;
        let media_counter = &media;
        let request_peak = &peak_requests;
        let media_peak = &peak_media;

        thread::scope(|scope| {
            for worker in 0..WORKERS {
                let start = Arc::clone(&start);
                let is_media = worker % 2 == 0;
                scope.spawn(move || {
                    start.wait();
                    for _ in 0..ITERATIONS {
                        if let Some(_permit) = ActiveRequestGuard::enter_with(
                            request_counter,
                            media_counter,
                            is_media,
                            REQUEST_LIMIT,
                            MEDIA_LIMIT,
                        ) {
                            let active_requests = request_counter.load(Ordering::Acquire);
                            let active_media = media_counter.load(Ordering::Acquire);
                            request_peak.fetch_max(active_requests, Ordering::AcqRel);
                            media_peak.fetch_max(active_media, Ordering::AcqRel);
                            assert!(active_requests <= REQUEST_LIMIT);
                            assert!(active_media <= MEDIA_LIMIT);
                            thread::yield_now();
                        } else {
                            thread::yield_now();
                        }
                    }
                });
            }
        });

        assert!(peak_requests.load(Ordering::Acquire) > 1);
        assert!(peak_requests.load(Ordering::Acquire) <= REQUEST_LIMIT);
        assert!(peak_media.load(Ordering::Acquire) > 0);
        assert!(peak_media.load(Ordering::Acquire) <= MEDIA_LIMIT);
        assert_eq!(requests.load(Ordering::Acquire), 0);
        assert_eq!(media.load(Ordering::Acquire), 0);
    }
}

#[cfg(test)]
mod lifecycle_tests {
    use super::*;
    use std::sync::mpsc;

    /// 模擬失聯的服務：listener 執行緒不會結束，記錄的埠號也連不上。
    fn install_unresponsive_server() -> (u16, mpsc::Sender<()>) {
        let closed = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = closed.local_addr().unwrap().port();
        drop(closed);
        let (release, blocked) = mpsc::channel::<()>();
        let mut state = server_state();
        state.generation = state.generation.wrapping_add(1);
        state.active = Some(RunningServer {
            generation: state.generation,
            port,
            stop: Arc::new(AtomicBool::new(false)),
            server: Arc::new(Server::http("127.0.0.1:0").unwrap()),
            listener_thread: std::thread::spawn(move || {
                let _ = blocked.recv();
            }),
        });
        (port, release)
    }

    // 共用同一份全域狀態，兩個情境放在同一個測試內依序執行。
    #[test]
    fn unresponsive_server_is_replaced_and_stop_is_bounded() {
        let data_dir = std::env::temp_dir().to_string_lossy().into_owned();

        let (dead_port, _release) = install_unresponsive_server();
        let port = start(0, data_dir.clone()).expect("a new server starts");
        assert_ne!(port, dead_port);
        assert!(accepts_connections(port));
        assert_eq!(start(0, data_dir), Some(port), "a healthy server is reused");
        stop();
        assert!(!is_running());

        let (_, _release) = install_unresponsive_server();
        let started = Instant::now();
        stop();
        assert!(started.elapsed() < Duration::from_secs(6));
        assert!(!is_running());
    }
}
