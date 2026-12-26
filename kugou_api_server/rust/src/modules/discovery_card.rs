//! 概念版「发现页推荐卡片」族（card_id 3001/3004/3005/3006/3007/3014/3032/3101-3107）。
//!
//! 上游对应实现：
//!  - `util/discovery_cards.js`：卡片协议常量与子请求构造（本文件 1:1 复刻）
//!  - `module/discovery_card_recommend.js`：批量代理（`/card/v1/pxy/youth_recommend`
//!    与历史入口 `/card/v1/pxy/listen`）
//!  - `module/discovery_card_single.js` / `_channel` / `_lab` / `_longaudio` / `_tag`：
//!    单卡片直连（沿用子请求自己的签名）
//!
//! 协议要点：
//!  - 身份固定概念版 `appid=3116` / `clientver=11621`（本地 lite 盐与此族一致）；
//!  - 顶层代理请求与每个子请求都用**同一个** clienttime，且各自独立签名；
//!  - `youth_recommend` 额外带 `card_size` / `card_rank`（`listen` 不带）；
//!  - 服务端每轮最多返回 3 个子响应，`full` 模式按客户端行为循环补拉直到取全。

use crate::concept;
use crate::modules::{q_cookie, q_str, Ctx};
use crate::request::{BodyValue, ModuleResponse};
use serde_json::{json, Map, Value};

/// 客户端发现页卡片静态顺序（3105 受 AB 门控，3007 需最近播放歌曲）。
pub const DISCOVERY_CARD_LIST: [i64; 14] = [
    3007, 3032, 3014, 3104, 3101, 3001, 3006, 3102, 3004, 3005, 3103, 3105, 3106, 3107,
];

/// 卡片 ID ↔ 子请求 module 名（上游 `CARD_MODULES`）。
fn card_module(card_id: i64) -> Option<&'static str> {
    Some(match card_id {
        3001 => "y_song_module_1",
        3004 => "y_song_module_4",
        3005 => "y_song_module_5",
        3006 => "y_song_module_6",
        3007 => "y_song_module_7",
        3014 => "y_song_module_14",
        3032 => "y_song_module_32",
        3101 => "y_hot",
        3102 => "y_tag",
        3103 => "y_style",
        3104 => "y_channel",
        3105 => "y_longaudio",
        3106 => "y_lab",
        3107 => "y_aisong",
        _ => return None,
    })
}

/// module 名 → 卡片 ID（上游 `CARD_BY_MODULE`）。
fn module_card_id(module: &str) -> Option<i64> {
    DISCOVERY_CARD_LIST
        .iter()
        .copied()
        .find(|id| card_module(*id) == Some(module))
}

/// 单卡片默认 pagesize：3004/3006 为 10，其余 30（上游 `CARD_PAGE_SIZE`）。
fn card_page_size(card_id: i64) -> i64 {
    match card_id {
        3004 | 3006 => 10,
        _ => 30,
    }
}

/// 子请求构造参数（对应上游 `buildCardSubRequest` 的 options）。
struct SubOptions {
    source_mixsong: String,
    tagid: String,
    u_info: String,
    pagesize: Option<i64>,
    page: Option<i64>,
    bi_index: String,
    label: String,
    album_playlist: Option<Value>,
}

impl SubOptions {
    fn from_query(q: &Value) -> Self {
        let album_playlist = match q.get("album_playlist") {
            Some(Value::Array(a)) => Some(Value::Array(a.clone())),
            Some(Value::String(s)) => {
                // HTTP 传 JSON 字符串时还原为数组，避免出现「字符串套数组」
                match serde_json::from_str::<Value>(s) {
                    Ok(Value::Array(a)) => Some(Value::Array(a)),
                    _ => Some(Value::Array(Vec::new())),
                }
            }
            _ => None,
        };
        SubOptions {
            source_mixsong: q_str(q, "source_mixsong", ""),
            tagid: q_str(q, "tagid", ""),
            u_info: q_str(q, "u_info", ""),
            pagesize: concept::to_int(q, "pagesize"),
            page: concept::to_int(q, "page"),
            bi_index: {
                let v = q_str(q, "bi_index", "");
                if v.is_empty() {
                    "0".to_string()
                } else {
                    v
                }
            },
            label: q_str(q, "label", ""),
            album_playlist,
        }
    }
}

/// 一条子请求（对应上游 `{url, body, method, headers, module}`）。
struct SubRequest {
    method: &'static str,
    path: &'static str,
    query: Map<String, Value>,
    body: Option<String>,
    module: &'static str,
}

/// 子请求公共 query（上游 `commonSubQuery`）：概念版身份 + 登录态明文
/// （子请求与顶层代理不同，query 里带 token/userid）。
fn common_query(cred: &concept::Cred, clienttime: i64) -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("area_code".into(), json!(concept::AREA_CODE));
    m.insert("mid".into(), json!(cred.mid));
    let userid_value = {
        let u = cred.userid.trim();
        if u.is_empty() || u == "0" {
            "0".to_string()
        } else {
            u.to_string()
        }
    };
    m.insert("userid".into(), json!(userid_value));
    m.insert("uuid".into(), json!("-"));
    m.insert("platform".into(), json!(concept::PLATFORM));
    m.insert("token".into(), json!(cred.token));
    m.insert("dfid".into(), json!(cred.dfid));
    m.insert("appid".into(), json!(concept::APPID));
    m.insert("clientver".into(), json!(concept::CLIENTVER));
    m.insert("clienttime".into(), json!(clienttime.to_string()));
    m
}

/// 构造单张卡片的子请求（上游 `buildCardSubRequest`）。
fn build_sub(card_id: i64, cred: &concept::Cred, clienttime: i64, o: &SubOptions) -> Option<SubRequest> {
    let module = card_module(card_id)?;
    let mut query = common_query(cred, clienttime);
    let mut body: Option<String> = None;
    let mut method: &'static str = "POST";
    let path: &'static str;

    match card_id {
        // 曲风盲盒·随机心动：无 card_id / pagesize
        3103 => {
            query.insert("ver".into(), json!("v2"));
            query.insert("module_id".into(), json!("1"));
            body = Some(
                json!({
                    "source_mixsong": o.source_mixsong,
                    "tagid": o.tagid,
                    "u_info": o.u_info,
                })
                .to_string(),
            );
            path = "/youth/v1/song/tag_card_recommend";
        }
        // 频道推荐：body 为客户端频道公共参数结构
        3104 => {
            query.insert("bi_index".into(), json!(o.bi_index));
            query.insert("label".into(), json!(o.label));
            let userid: i64 = cred.userid.trim().parse().unwrap_or(0);
            body = Some(
                json!({
                    "uuid": "-",
                    "platform": concept::PLATFORM,
                    "clientver": concept::CLIENTVER.parse::<i64>().unwrap_or(11621),
                    "dfid": cred.dfid,
                    "clienttime": clienttime,
                    "vip_flags": 3,
                    "action": "login",
                    "userid": userid,
                    "vip_type": 6,
                    "playlist_ver": 2,
                    "area_code": concept::AREA_CODE,
                    "u_info": o.u_info,
                    "appid": concept::APPID,
                    "mid": cred.mid,
                    "m_type": 1,
                })
                .to_string(),
            );
            path = "/youth/api/channel/v3/get_featured_channel";
        }
        // 长音频推荐：body 为本地专辑播放历史
        3105 => {
            query.insert("module_id".into(), json!("1"));
            query.insert("card_id".into(), json!("3105"));
            body = Some(
                json!({
                    "album_playlist": o.album_playlist.clone().unwrap_or_else(|| json!([])),
                })
                .to_string(),
            );
            path = "/youth/v1/song/longaudio_recommend";
        }
        // 概念实验室：GET 且 card_id 固定 3105（客户端原样行为，实测上游照收）
        3106 => {
            query.insert("module_id".into(), json!("1"));
            query.insert("card_id".into(), json!("3105"));
            method = "GET";
            path = "/youth/v1/song/lab_feature_list";
        }
        // AI 免费听：page/pagesize 必须是数值
        3107 => {
            body = Some(
                json!({
                    "page": o.page.unwrap_or(1),
                    "pagesize": o.pagesize.unwrap_or(6),
                    "source": 1,
                })
                .to_string(),
            );
            path = "/concepts/v1/ai/recommend_song";
        }
        // 其余单曲类卡片：single_card_recommend
        _ => {
            query.insert("ver".into(), json!("v2"));
            query.insert("module_id".into(), json!("1"));
            query.insert("card_id".into(), json!(card_id.to_string()));
            query.insert(
                "pagesize".into(),
                json!(o.pagesize.unwrap_or_else(|| card_page_size(card_id)).to_string()),
            );
            body = Some(
                json!({
                    "source_mixsong": o.source_mixsong,
                    "tagid": o.tagid,
                    "u_info": o.u_info,
                })
                .to_string(),
            );
            path = "/youth/v1/song/single_card_recommend";
        }
    }

    Some(SubRequest {
        method,
        path,
        query,
        body,
        module,
    })
}

/// 给 query 补上概念版签名（本地 lite 盐与上游 `signatureConceptAndroidParams` 一致）。
fn sign_query(query: &Map<String, Value>, body: &str) -> String {
    crate::helper::signature_android_params(&Value::Object(query.clone()), body.as_bytes(), false)
}

/// 子请求完整 URL（批量代理要求 requests[].url 自带已签名 query）。
fn signed_url(sub: &SubRequest) -> String {
    let body = sub.body.clone().unwrap_or_default();
    let sig = sign_query(&sub.query, &body);
    let mut parts: Vec<String> = sub
        .query
        .iter()
        .map(|(k, v)| {
            format!(
                "{}={}",
                crate::util::encode_uri_component(k),
                crate::util::encode_uri_component(&crate::helper::js_coerce(v))
            )
        })
        .collect();
    parts.push(format!(
        "signature={}",
        crate::util::encode_uri_component(&sig)
    ));
    format!("https://gateway.kugou.com{}?{}", sub.path, parts.join("&"))
}

/// 单卡片直连（`single` / `channel` / `lab` / `longaudio` / `tag` 共用）。
fn send_sub(q: &Value, ctx: &Ctx, sub: SubRequest) -> Result<ModuleResponse, ModuleResponse> {
    concept::request(
        q,
        ctx,
        sub.method,
        None,
        sub.path,
        sub.query,
        sub.body,
        "DiscoveryCard-wifi",
        &[("Content-Type", "application/json; charset=utf-8")],
    )
}

fn cred_from_cookie(q: &Value) -> concept::Cred {
    let cookie = q_cookie(q);
    let ck = |key: &str| -> String {
        match cookie.get(key) {
            Some(Value::String(s)) if !s.is_empty() => s.clone(),
            Some(Value::Number(n)) => n.to_string(),
            _ => String::new(),
        }
    };
    concept::Cred {
        dfid: {
            let v = ck("dfid");
            if v.is_empty() {
                "-".to_string()
            } else {
                v
            }
        },
        mid: {
            let v = ck("KUGOU_API_MID");
            if v.is_empty() {
                ck("mid")
            } else {
                v
            }
        },
        token: ck("token"),
        userid: {
            let v = ck("userid");
            if v.is_empty() {
                "0".to_string()
            } else {
                v
            }
        },
    }
}

/// 解析 cards 参数：数组 / 逗号分隔串，未知 ID 丢弃。
fn parse_cards(q: &Value) -> Option<Vec<i64>> {
    let mut out: Vec<i64> = Vec::new();
    match q.get("cards") {
        Some(Value::Array(a)) => {
            for v in a {
                if let Some(id) = match v {
                    Value::Number(n) => n.as_i64(),
                    Value::String(s) => s.trim().parse::<i64>().ok(),
                    _ => None,
                } {
                    if card_module(id).is_some() && !out.contains(&id) {
                        out.push(id);
                    }
                }
            }
        }
        Some(Value::String(s)) if !s.is_empty() => {
            for part in s.split(',').map(|p| p.trim()).filter(|p| !p.is_empty()) {
                if let Ok(id) = part.parse::<i64>() {
                    if card_module(id).is_some() && !out.contains(&id) {
                        out.push(id);
                    }
                }
            }
        }
        _ => {
            // 默认完整列表：无 source_mixsong 时剔除 3007（否则子请求缺来源歌曲被拒）
            let has_source = !q_str(q, "source_mixsong", "").is_empty();
            for id in DISCOVERY_CARD_LIST {
                if id == 3007 && !has_source {
                    continue;
                }
                out.push(id);
            }
        }
    }
    if out.is_empty() {
        None
    } else {
        Some(out)
    }
}

fn truthy(q: &Value, key: &str) -> bool {
    match q.get(key) {
        Some(Value::Bool(b)) => *b,
        Some(Value::Number(n)) => n.as_i64().is_some_and(|v| v != 0),
        Some(Value::String(s)) => !s.is_empty() && s != "0" && s != "false",
        _ => false,
    }
}

/// `POST /discovery/card/recommend` ← `module/discovery_card_recommend.js`
/// （上游 `/card/v1/pxy/youth_recommend` 批量代理 + `full` 循环补拉）。
pub fn handle_recommend(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let cards = parse_cards(q).ok_or_else(|| concept::fail("cards 为空或均为未知卡片 ID"))?;
    let card_size = concept::to_int(q, "card_size").unwrap_or(3).clamp(1, 3);
    let endpoint = if q_str(q, "endpoint", "youth_recommend") == "listen" {
        "listen"
    } else {
        "youth_recommend"
    };
    let full = truthy(q, "full");
    let cred = cred_from_cookie(q);
    let sub_opts = SubOptions::from_query(q);

    let build_batch = |card_ids: &[i64], batch_endpoint: &str| -> Option<(Value, Map<String, Value>)> {
        let clienttime = concept::client_time_secs();
        let mut requests: Vec<Value> = Vec::new();
        for id in card_ids {
            let sub = build_sub(*id, &cred, clienttime, &sub_opts)?;
            let body = sub.body.clone().unwrap_or_default();
            requests.push(json!({
                "url": signed_url(&sub),
                "body": body,
                "method": sub.method,
                "headers": "",
                "module": sub.module,
            }));
        }
        let mut data = json!({ "requests": requests });
        if batch_endpoint == "youth_recommend" {
            if let Some(feat) = q.get("ufeature") {
                if feat.as_array().is_some_and(|a| !a.is_empty()) {
                    data["ufeature"] = feat.clone();
                }
            }
        }
        let mut top = Map::new();
        top.insert("dfid".into(), json!(cred.dfid));
        top.insert("mid".into(), json!(cred.mid));
        top.insert("uuid".into(), json!("-"));
        top.insert("appid".into(), json!(concept::APPID));
        top.insert("clientver".into(), json!(concept::CLIENTVER));
        top.insert("clienttime".into(), json!(clienttime));
        top.insert("token".into(), json!(cred.token));
        top.insert("userid".into(), json!(cred.userid));
        if batch_endpoint == "youth_recommend" {
            top.insert("card_size".into(), json!(card_size.to_string()));
            top.insert(
                "card_rank".into(),
                json!(card_ids
                    .iter()
                    .map(|v| v.to_string())
                    .collect::<Vec<_>>()
                    .join(",")),
            );
        }
        Some((data, top))
    };

    let send = |data: &Value, top: &Map<String, Value>, batch_endpoint: &str| {
        concept::request(
            q,
            ctx,
            "POST",
            None,
            &format!("/card/v1/pxy/{}", batch_endpoint),
            top.clone(),
            Some(data.to_string()),
            "DiscoveryCard-wifi",
            &[("Content-Type", "application/json; charset=utf-8")],
        )
    };

    if !full {
        let (data, top) = build_batch(&cards, endpoint)
            .ok_or_else(|| concept::fail("cards 包含未知卡片 ID"))?;
        let mut resp = send(&data, &top, endpoint)?;
        apply_parse(q, &mut resp);
        return Ok(resp);
    }

    // full：首轮用所选端点携带完整卡片列表，之后按客户端行为用 listen 每次最多 3 张补拉
    let mut merged: Vec<Value> = Vec::new();
    let mut seen_modules: Vec<String> = Vec::new();
    let mut remaining = cards.clone();
    let mut last: Option<ModuleResponse> = None;
    let mut rounds = 0usize;
    let max_rounds = cards.len() + 3;
    while !remaining.is_empty() && rounds < max_rounds {
        rounds += 1;
        let batch_endpoint = if rounds == 1 { endpoint } else { "listen" };
        let batch_cards: Vec<i64> = if rounds == 1 && endpoint == "youth_recommend" {
            cards.clone()
        } else {
            remaining.iter().copied().take(card_size as usize).collect()
        };
        let Some((data, top)) = build_batch(&batch_cards, batch_endpoint) else {
            break;
        };
        let resp = send(&data, &top, batch_endpoint)?;
        let list = resp
            .body
            .to_json()
            .get("data")
            .and_then(|d| d.get("responses"))
            .and_then(|r| r.as_array())
            .cloned()
            .unwrap_or_default();
        if list.is_empty() {
            last = Some(resp);
            break;
        }
        let mut returned: Vec<i64> = Vec::new();
        for item in &list {
            let module = item.get("module").and_then(|v| v.as_str()).unwrap_or("");
            if !seen_modules.iter().any(|m| m == module) {
                seen_modules.push(module.to_string());
                merged.push(item.clone());
            }
            if let Some(id) = module_card_id(module) {
                if !returned.contains(&id) {
                    returned.push(id);
                }
            }
        }
        let next: Vec<i64> = remaining
            .iter()
            .copied()
            .filter(|id| !returned.contains(id))
            .collect();
        last = Some(resp);
        if next.len() == remaining.len() {
            break;
        }
        remaining = next;
    }

    let mut out = match last {
        Some(r) => r,
        None => return Err(concept::fail("cards 为空或均为未知卡片 ID")),
    };
    if let Some(Value::Object(map)) = out.body.as_mut_json() {
        if let Some(Value::Object(data)) = map.get_mut("data") {
            data.insert("responses".into(), Value::Array(merged.clone()));
            if endpoint == "youth_recommend" {
                let rank: Vec<Value> = merged
                    .iter()
                    .filter_map(|item| item.get("module").and_then(|v| v.as_str()))
                    .filter_map(module_card_id)
                    .map(|id| json!(id.to_string()))
                    .collect();
                data.insert("card_rank".into(), Value::Array(rank));
            }
            data.insert("batch_count".into(), json!(rounds));
        }
    }
    apply_parse(q, &mut out);
    Ok(out)
}

/// `parse=true` 时把各子响应 body（JSON 字符串）解析为对象。
fn apply_parse(q: &Value, resp: &mut ModuleResponse) {
    if !truthy(q, "parse") {
        return;
    }
    if let Some(Value::Object(map)) = resp.body.as_mut_json() {
        if let Some(Value::Object(data)) = map.get_mut("data") {
            if let Some(Value::Array(list)) = data.get_mut("responses") {
                for item in list.iter_mut() {
                    if let Some(body) = item.get("body").and_then(|v| v.as_str()) {
                        if let Ok(parsed) = serde_json::from_str::<Value>(body) {
                            item["body"] = parsed;
                        }
                    }
                }
            }
        }
    }
}

/// 单卡片分发骨架：`card_id` 由调用方固定或从 query 读取。
fn single_card(
    q: &Value,
    ctx: &Ctx,
    card_id: i64,
) -> Result<ModuleResponse, ModuleResponse> {
    let cred = cred_from_cookie(q);
    let opts = SubOptions::from_query(q);
    let sub = build_sub(card_id, &cred, concept::client_time_secs(), &opts)
        .ok_or_else(|| concept::fail(&format!("card_id 无效：{card_id}")))?;
    send_sub(q, ctx, sub)
}

/// `GET|POST /discovery/card/single` ← `module/discovery_card_single.js`。
pub fn handle_single(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let card_id = concept::to_int(q, "card_id").unwrap_or(0);
    if card_module(card_id).is_none() {
        return Err(concept::fail(&format!(
            "card_id 无效：{}（支持 3001/3004/3005/3006/3007/3014/3032/3101-3107）",
            q_str(q, "card_id", "")
        )));
    }
    single_card(q, ctx, card_id)
}

/// `POST /discovery/card/channel` ← `module/discovery_card_channel.js`（card 3104）。
pub fn handle_channel(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    single_card(q, ctx, 3104)
}

/// `GET /discovery/card/lab` ← `module/discovery_card_lab.js`（card 3106）。
pub fn handle_lab(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    single_card(q, ctx, 3106)
}

/// `POST /discovery/card/longaudio` ← `module/discovery_card_longaudio.js`（card 3105）。
pub fn handle_longaudio(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    single_card(q, ctx, 3105)
}

/// `POST /discovery/card/tag` ← `module/discovery_card_tag.js`（card 3103 曲风盲盒）。
pub fn handle_tag(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    single_card(q, ctx, 3103)
}

/// 供测试/调试：卡片数量与 ID 映射长度一致性（防止漏注册路由时静默失效）。
pub fn card_ids() -> Vec<i64> {
    DISCOVERY_CARD_LIST.to_vec()
}

// BodyValue 仅用于类型可见性（保持与其它模块一致的导入结构）
#[allow(dead_code)]
fn _unused(_v: BodyValue) {}