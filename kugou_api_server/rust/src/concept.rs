//! 概念版（酷狗概念版 5.3.21 / clientver 11621）固定身份契约。
//!
//! 上游对应实现：
//!  - `util/discovery_cards.js`：`CONCEPT_APPID` / `CONCEPT_CLIENTVER` / 卡片协议常量
//!  - `util/helper.js::signatureConceptAndroidParams`：概念版固定盐签名
//!  - `module/_ai_free_listen_common.js`：AI 免费听公共 query 形态（只带 6 个参数）
//!  - `module/personal_fm.js::buildUInfo`：`u_info` 加密字段
//!
//! 身份要点（真机抓包 + 实网复现，改动前请重新核对上游）：
//!  - 概念版端点族固定 `appid=3116` / `clientver=11621`，**与会话里的 platform 环境无关**；
//!  - 签名盐与本地 lite 默认盐一致（`helper::ROUTE`），算法同为
//!    `MD5(盐 + 排序后 k=v 串 + 请求体 + 盐)`，故直接复用 `encrypt_type("android")`；
//!  - 这些端点只认「客户端实际发送的那几个 query」，默认参数（dfid/mid/uuid/appid/
//!    clientver/clienttime/token/userid）必须由调用方按上游原样补齐后再签名，
//!    因此一律 `clear_default_params(true)`。

use crate::modules::{c_str, q_num, q_str, Ctx};
use crate::request::{ModuleResponse, RequestOptions};
use serde_json::{json, Map, Value};

/// 概念版客户端 appid（util/discovery_cards.js::CONCEPT_APPID）。
pub const APPID: &str = "3116";
/// 概念版客户端版本号：5.3.21 实测值，**高于** 本地 lite 默认的 11440，
/// 部分概念版端点对低版本静默返回空数据，不得回退成 11440。
pub const CLIENTVER: &str = "11621";
pub const PLATFORM: &str = "android";
pub const AREA_CODE: &str = "1";

/// `u_info` 的 AES-256-CBC key/iv（取自 App libj.so 静态表，按 UTF-8 取字节，
/// **不要**当 hex 解码）。等价上游 `module/personal_fm.js::U_INFO_KEY/U_INFO_IV`。
const U_INFO_KEY: &str = "269b560a2955ee7c8aeeeefaafe136da";
const U_INFO_IV: &str = "6a74a4b145d6a017";

/// 概念版 UA：`Android16-1070-<clientver>-130-0-<协议名>`。
/// 协议名只影响上游日志归属，不参与签名。
pub fn ua(protocol: &str) -> String {
    format!("Android16-1070-{}-130-0-{}", CLIENTVER, protocol)
}

/// 设备凭据。取值顺序与上游一致：query 参数 → cookie → 兜底值。
pub struct Cred {
    pub dfid: String,
    pub mid: String,
    pub userid: String,
    pub token: String,
}

/// `params?.x || cookie.x || default`，但保留「空串即缺省」的 JS 语义。
fn param_or_cookie(q: &Value, key: &str, default: &str) -> String {
    let p = q_str(q, key, "");
    if !p.is_empty() {
        return p;
    }
    let c = c_str(q, key);
    if c.is_empty() {
        default.to_string()
    } else {
        c
    }
}

pub fn cred(q: &Value) -> Cred {
    Cred {
        dfid: param_or_cookie(q, "dfid", "-"),
        // 上游：`cookie.KUGOU_API_MID || cookie.mid`
        mid: {
            let m = c_str(q, "KUGOU_API_MID");
            if m.is_empty() {
                param_or_cookie(q, "mid", "-")
            } else {
                m
            }
        },
        userid: param_or_cookie(q, "userid", "0"),
        token: {
            let t = q_str(q, "token", "");
            if t.is_empty() {
                c_str(q, "token")
            } else {
                t
            }
        },
    }
}

/// 秒级 clienttime（概念版端点族的 query 全部使用秒级）。
pub fn client_time_secs() -> i64 {
    crate::cache::now_epoch_secs() as i64
}

/// AI 免费听 / 发现页卡片族的公共 query：只有 dfid/mid/uuid/appid/clientver/clienttime
/// 六个参数（登录态只体现在 Cookie 与请求体，个别接口另有 extra 参数）。
pub fn base_query(q: &Value, clienttime: i64) -> Map<String, Value> {
    let c = cred(q);
    let mut m = Map::new();
    m.insert("dfid".into(), json!(c.dfid));
    m.insert("mid".into(), json!(c.mid));
    m.insert("uuid".into(), json!("-"));
    m.insert("appid".into(), json!(APPID));
    m.insert("clientver".into(), json!(CLIENTVER));
    m.insert("clienttime".into(), json!(clienttime));
    m
}

/// `u_info`：AES-256-CBC/PKCS7(`{"token":token}`) → hex。
/// 无 token 时返回空串（上游同样不上报该字段）。
pub fn u_info(token: &str) -> String {
    if token.is_empty() {
        return String::new();
    }
    let plain = json!({ "token": token }).to_string();
    let ct = crate::crypto::aes_cbc_encrypt(
        U_INFO_KEY.as_bytes(),
        U_INFO_IV.as_bytes(),
        plain.as_bytes(),
    );
    crate::crypto::hex_encode(&ct)
}

/// 构造一次概念版请求。
///
/// - `query` 必须是**完整**的 query（调用方自行拼好，含 appid/clientver/clienttime），
///   本函数置 `clear_default_params(true)`，避免请求层再注入默认参数破坏签名；
/// - `body` 同时用于发送与签名（`Option<String>`，JSON 也序列化成字符串传入，
///   保证签名与实际上行逐字节一致）；
/// - 签名交给请求层按 lite 盐计算，结果与上游 `signatureConceptAndroidParams` 等价。
#[allow(clippy::too_many_arguments)]
pub fn request(
    q: &Value,
    ctx: &Ctx,
    method: &str,
    base: Option<&str>,
    path: &str,
    query: Map<String, Value>,
    body: Option<String>,
    ua_protocol: &str,
    extra_headers: &[(&str, &str)],
) -> Result<ModuleResponse, ModuleResponse> {
    let mut o = RequestOptions::new(path);
    o = if method.eq_ignore_ascii_case("GET") {
        o.get(path)
    } else {
        o.post(path)
    };
    if let Some(b) = base {
        o = o.base_url(b);
    }
    o = o
        .params(Value::Object(query))
        .encrypt_type("android")
        .clear_default_params(true)
        .cookie(crate::modules::q_cookie(q));
    // 传空串表示沿用请求层默认 UA（上游该模块未自定义 UA 时如此）
    if !ua_protocol.is_empty() {
        o = o.header("User-Agent", &ua(ua_protocol));
    }
    if let Some(b) = body {
        o = o
            .string_body(b)
            .header("Content-Type", "application/json; charset=utf-8");
    }
    for (k, v) in extra_headers {
        o = o.header(k, v);
    }
    ctx.send(&o)
}

/// 参数错误响应（与网关的参数错误 body 形态一致：`{status:0, errcode:400, errmsg}`）。
pub fn bad_request(msg: &str) -> ModuleResponse {
    ModuleResponse {
        status: 400,
        body: crate::request::BodyValue::Json(json!({
            "status": 0,
            "errcode": 400,
            "errmsg": msg,
        })),
        cookie: Vec::new(),
        headers: std::collections::HashMap::new(),
    }
}

/// 缺少登录态（上游用 502 + `{status:0, error_code:1, error}`）。
pub fn fail(msg: &str) -> ModuleResponse {
    ModuleResponse {
        status: 502,
        body: crate::request::BodyValue::Json(json!({
            "status": 0,
            "error_code": 1,
            "error": msg,
        })),
        cookie: Vec::new(),
        headers: std::collections::HashMap::new(),
    }
}

/// 语义化别名：缺少登录态。
pub fn need_login(msg: &str) -> ModuleResponse {
    fail(msg)
}

/// 概念版 H5 端点用的 srcappid（上游 util/config.json::srcappid）。
pub const SRC_APPID: &str = "2919";

/// JS `Number(x)` 的宽松整数解析：非有限值 → None（上游用 `toFiniteNumber`/`toInt` 兜底）。
pub fn to_int(q: &Value, key: &str) -> Option<i64> {
    let v = q.get(key)?;
    match v {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => {
            if s.trim().is_empty() {
                None
            } else {
                s.trim().parse::<i64>().ok()
            }
        }
        Value::Bool(b) => Some(if *b { 1 } else { 0 }),
        _ => None,
    }
}

/// `Number(params?.x ?? default)`：缺失或非法 → default。
pub fn int_or(q: &Value, key: &str, default: i64) -> i64 {
    to_int(q, key).unwrap_or(default)
}

/// 复用：query 里取数组或逗号/空白分隔串 → 正整数 id 列表（上游 `toUserIds`）。
/// 去重、按出现顺序、最多 `limit` 个。
pub fn user_ids(q: &Value, keys: &[&str], limit: usize) -> Vec<i64> {
    let mut raw: Vec<String> = Vec::new();
    for k in keys {
        match q.get(*k) {
            Some(Value::Array(a)) => {
                for v in a {
                    raw.push(match v {
                        Value::Number(n) => n.to_string(),
                        Value::String(s) => s.clone(),
                        _ => String::new(),
                    });
                }
            }
            Some(Value::String(s)) if !s.is_empty() => {
                for part in s.split([',', ' ', '\t', '\n']).filter(|p| !p.is_empty()) {
                    raw.push(part.to_string());
                }
            }
            Some(Value::Number(n)) => raw.push(n.to_string()),
            _ => {}
        }
    }
    let mut out: Vec<i64> = Vec::new();
    for item in raw {
        let id = match item.trim().parse::<i64>() {
            Ok(v) => v,
            Err(_) => continue,
        };
        if id <= 0 || out.contains(&id) {
            continue;
        }
        out.push(id);
        if out.len() >= limit {
            break;
        }
    }
    out
}

/// `q_num` 的别名，语义化用于分页参数。
pub fn page(q: &Value, key: &str, default: i64) -> i64 {
    q_num(q, key, default)
}