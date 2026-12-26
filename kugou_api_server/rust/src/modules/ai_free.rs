//! 概念版「AI 免费听」族（/ai/free/*）与兼容入口 `/ai/recommend/song`。
//!
//! 上游对应实现：`module/_ai_free_listen_common.js`（公共构造）+ `module/ai_free_*.js`。
//!
//! 协议要点：
//!  - 身份固定概念版 `appid=3116` / `clientver=11621`，query 只有
//!    `dfid/mid/uuid/appid/clientver/clienttime` 六个公共参数（登录态只体现在 Cookie 与
//!    请求体；场景取歌另带 `tagid/userid/token`）；
//!  - GET 的签名 data 为空串，POST 的请求体必须参与签名；
//!  - 红心Radio / 小众Radio 不走场景取歌（tagid 为负值会被拒 39950），改走私人 FM，
//!    请求体 `key = MD5(appid + 概念版盐 + clientver + clienttime)`，clienttime 必须
//!    与 query 同值。

use crate::concept;
use crate::modules::{q_cookie, q_str, Ctx};
use crate::request::ModuleResponse;
use serde_json::{json, Map, Value};

/// 各协议对应的 UA 后缀（抓包值，只影响上游日志归属）。
const UA_CONFIG: &str = "FreeTabConfigProtocol";
const UA_SCENES: &str = "GetSceneRadioConfigProtocol";
const UA_SCENE_SONG: &str = "GetSceneRadioRecommendProtocol";
const UA_RECOMMEND: &str = "AIRecommendSong";
const UA_COPYWRITING: &str = "AICopywritingList";
const UA_RADIO: &str = "b";

/// 私人 FM 请求体的 fakem（实测固定值可用，与 `personal_fm.js` 一致）。
const RADIO_FAKEM: &str = "ca981cfc583a4c37f28d2d49000013c16a0a";

fn cookie_str(cookie: &Value, key: &str) -> String {
    match cookie.get(key) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

/// 构造一次免费听请求（上游 `buildAiFreeRequest`）。
fn build(
    q: &Value,
    ctx: &Ctx,
    path: &str,
    method: &str,
    body: Option<String>,
    ua: &str,
    clienttime: i64,
    extra_query: &[(&str, Value)],
) -> Result<ModuleResponse, ModuleResponse> {
    let mut query = concept::base_query(q, clienttime);
    for (k, v) in extra_query {
        query.insert((*k).to_string(), v.clone());
    }
    concept::request(
        q,
        ctx,
        method,
        None,
        path,
        query,
        body,
        ua,
        &[("Content-Type", "application/json; charset=utf-8")],
    )
}

/// `/concepts/v1/ai/recommend_song` 请求体（上游 `buildRecommendBody`）。
/// `source=2` 页面主列表带 userid/apiver；`source=1` 发现页卡片只带三字段。
fn recommend_body(q: &Value, default_pagesize: i64) -> Value {
    let source = if concept::to_int(q, "source") == Some(1) {
        1
    } else {
        2
    };
    let page = concept::to_int(q, "page").filter(|v| *v > 0).unwrap_or(1);
    let pagesize = concept::to_int(q, "pagesize")
        .filter(|v| *v > 0)
        .unwrap_or(default_pagesize);
    if source == 1 {
        json!({ "page": page, "pagesize": pagesize, "source": source })
    } else {
        let cookie = q_cookie(q);
        let userid = concept::to_int(q, "userid").unwrap_or_else(|| {
            cookie_str(&cookie, "userid")
                .trim()
                .parse::<i64>()
                .unwrap_or(0)
        });
        json!({
            "page": page,
            "pagesize": pagesize,
            "source": source,
            "userid": userid,
            "apiver": 2,
        })
    }
}

/// `/ai/free/config` ← `module/ai_free_config.js`。
pub fn handle_config(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    build(
        q,
        ctx,
        "/concepts/v1/ai/free_tab_config",
        "GET",
        None,
        UA_CONFIG,
        concept::client_time_secs(),
        &[],
    )
}

/// `/ai/free/copywriting` ← `module/ai_free_copywriting.js`（「做同款」提示文案）。
pub fn handle_copywriting(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    build(
        q,
        ctx,
        "/concepts/v1/ai/copywriting_list",
        "GET",
        None,
        UA_COPYWRITING,
        concept::client_time_secs(),
        &[],
    )
}

/// `/ai/free/recommend` ← `module/ai_free_recommend.js`（页面主列表，默认 pagesize=6）。
pub fn handle_recommend(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let body = recommend_body(q, 6);
    build(
        q,
        ctx,
        "/concepts/v1/ai/recommend_song",
        "POST",
        Some(body.to_string()),
        UA_RECOMMEND,
        concept::client_time_secs(),
        &[],
    )
}

/// `/ai/recommend/song` ← `module/ai_recommend_song.js`
/// （兼容入口，与 `/ai/free/recommend` 同一上游接口，默认 pagesize 保持历史值 30）。
pub fn handle_ai_recommend_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let body = recommend_body(q, 30);
    build(
        q,
        ctx,
        "/concepts/v1/ai/recommend_song",
        "POST",
        Some(body.to_string()),
        UA_RECOMMEND,
        concept::client_time_secs(),
        &[],
    )
}

/// `/ai/free/scene` ← `module/ai_free_scene.js`（场景选择面板数据源）。
pub fn handle_scene(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    build(
        q,
        ctx,
        "/concepts/v1/scene_radio/config",
        "GET",
        None,
        UA_SCENES,
        concept::client_time_secs(),
        &[],
    )
}

/// `/ai/free/scene/song` ← `module/ai_free_scene_song.js`（按 tagid 取场景歌曲）。
///
/// `tagid` 必须是正整数：红心Radio / 小众Radio 的负值 tagid 会返 39950，
/// 上游对本接口直接回 400 并提示改用 `/ai/free/radio/song`。
pub fn handle_scene_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let tagid_raw = q_str(q, "tagid", "");
    if tagid_raw.trim().is_empty() {
        return Err(concept::bad_request(
            "tagid is required (取 scene_radio/config 的 tagid 字段)",
        ));
    }
    let tagid_num = tagid_raw.trim().parse::<i64>().ok();
    if !tagid_num.is_some_and(|v| v > 0) {
        return Err(concept::bad_request(
            "tagid 必须是正整数（本接口用 tagid 而非 scene_id）；红心Radio / 小众Radio 请改用 /ai/free/radio/song",
        ));
    }
    let pagesize = concept::to_int(q, "pagesize").filter(|v| *v > 0).unwrap_or(5);
    let cookie = q_cookie(q);
    let userid = match q.get("userid") {
        Some(v) => crate::helper::js_coerce(v),
        None => {
            let u = cookie_str(&cookie, "userid");
            if u.is_empty() {
                "0".to_string()
            } else {
                u
            }
        }
    };
    let token = {
        let t = q_str(q, "token", "");
        if t.is_empty() {
            cookie_str(&cookie, "token")
        } else {
            t
        }
    };
    let body = json!({
        "recall_type": "song",
        "pagesize": pagesize,
        "filter_list": [],
    });
    build(
        q,
        ctx,
        "/concepts/v1/scene/concept_scene_song",
        "POST",
        Some(body.to_string()),
        UA_SCENE_SONG,
        concept::client_time_secs(),
        &[
            ("tagid", json!(tagid_raw.trim())),
            ("userid", json!(userid)),
            ("token", json!(token)),
        ],
    )
}

/// `/ai/free/radio/song` ← `module/ai_free_radio_song.js`
/// （红心Radio `mode=normal` / 小众Radio `mode=small`，复用私人 FM 协议）。
pub fn handle_radio_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let clienttime = concept::client_time_secs();
    let cookie = q_cookie(q);
    let userid = match q.get("userid") {
        Some(v) => v.as_i64().unwrap_or_else(|| {
            crate::helper::js_coerce(v).trim().parse::<i64>().unwrap_or(0)
        }),
        None => cookie_str(&cookie, "userid")
            .trim()
            .parse::<i64>()
            .unwrap_or(0),
    };
    let mid = {
        let m = cookie_str(&cookie, "KUGOU_API_MID");
        if m.is_empty() {
            {
                let m2 = q_str(q, "mid", "");
                if m2.is_empty() {
                    "-".to_string()
                } else {
                    m2
                }
            }
        } else {
            m
        }
    };
    let vip_type = concept::to_int(q, "vipType").unwrap_or_else(|| {
        cookie_str(&cookie, "vip_type").trim().parse::<i64>().unwrap_or(0)
    });
    let mut body = Map::new();
    body.insert("userid".into(), json!(userid));
    body.insert("appid".into(), json!(concept::APPID));
    body.insert("clienttime".into(), json!(clienttime.to_string()));
    body.insert("mid".into(), json!(mid));
    body.insert("action".into(), json!(q_str(q, "action", "login")));
    body.insert("recommend_source_locked".into(), json!(0));
    body.insert(
        "song_pool_id".into(),
        json!(concept::to_int(q, "song_pool_id").unwrap_or(0)),
    );
    body.insert("callerid".into(), json!(0));
    body.insert("m_type".into(), json!(0));
    body.insert("platform".into(), json!(concept::PLATFORM));
    body.insert("area_code".into(), json!(concept::AREA_CODE));
    body.insert("mode".into(), json!(q_str(q, "mode", "normal")));
    body.insert("playlist_ver".into(), json!(2));
    body.insert("vip_type".into(), json!(vip_type));
    body.insert("vip_flags".into(), json!(0));
    body.insert(
        "remain_songcnt".into(),
        json!(concept::to_int(q, "remain_songcnt").unwrap_or(0)),
    );
    body.insert("clientver".into(), json!(concept::CLIENTVER));
    body.insert(
        "key".into(),
        json!(crate::crypto::md5_hex_str(&format!(
            "{}{}{}{}",
            concept::APPID,
            crate::helper::ROUTE,
            concept::CLIENTVER,
            clienttime
        ))),
    );
    body.insert("fakem".into(), json!(RADIO_FAKEM));
    let token = {
        let t = q_str(q, "token", "");
        if t.is_empty() {
            cookie_str(&cookie, "token")
        } else {
            t
        }
    };
    if !token.is_empty() {
        body.insert("token".into(), json!(token));
    }
    if let Some(hash) = {
        let h = q_str(q, "hash", "");
        if h.is_empty() {
            None
        } else {
            Some(h.to_lowercase())
        }
    } {
        body.insert("hash".into(), json!(hash));
    }
    if let Some(songid) = q.get("songid") {
        body.insert("songid".into(), json!(crate::helper::js_coerce(songid)));
    }
    if let Some(playtime) = concept::to_int(q, "playtime") {
        body.insert("playtime".into(), json!(playtime));
    }
    if let Some(mark) = {
        let m = q_str(q, "cur_mark", "");
        if m.is_empty() {
            None
        } else {
            Some(m)
        }
    } {
        body.insert("cur_mark".into(), json!(mark));
    }
    if crate::modules::q_truthy(q, "is_overplay") {
        body.insert("is_overplay".into(), json!(1));
    }

    build(
        q,
        ctx,
        "/persnfm.service/v2/personal_recommend",
        "POST",
        Some(Value::Object(body).to_string()),
        UA_RADIO,
        clienttime,
        &[],
    )
}