//! 概念版「新歌速递」（`/newsong/recommend`）。
//!
//! 上游对应 `module/newsong_recommend.js`：概念版 App 新歌速递页的推荐流
//! （`POST /newsong/api/v1/recommend/index_v3`）。
//!
//! 协议要点（真机与实网复现）：
//!  - 无 `page/pagesize`，每批 50 条；续拉靠 `since_id` 锚点 + `session` 回传；
//!  - 请求体是「已推历史」JSON 数组字符串（无历史时为空串），
//!    `Content-Type: text/plain; charset=utf-8`，且参与概念版盐签名；
//!  - `since_id` 可传上一批首曲 `songid` 或上一批响应的 `data.session`，服务端都接受。

use crate::concept;
use crate::modules::{q_cookie, q_str, Ctx};
use crate::request::ModuleResponse;
use serde_json::{json, Map, Value};

/// `POST /newsong/recommend` ← `module/newsong_recommend.js`。
pub fn handle_recommend(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let cookie = q_cookie(q);
    let ck = |k: &str| -> String {
        match cookie.get(k) {
            Some(Value::String(s)) => s.clone(),
            Some(Value::Number(n)) => n.to_string(),
            _ => String::new(),
        }
    };
    let clienttime = concept::client_time_secs();

    let dfid = {
        let v = q_str(q, "dfid", "");
        if v.is_empty() {
            let c = ck("dfid");
            if c.is_empty() {
                "-".to_string()
            } else {
                c
            }
        } else {
            v
        }
    };
    let mid = {
        let v = q_str(q, "mid", "");
        if v.is_empty() {
            let c = ck("KUGOU_API_MID");
            if c.is_empty() {
                let c2 = ck("mid");
                if c2.is_empty() {
                    "-".to_string()
                } else {
                    c2
                }
            } else {
                c
            }
        } else {
            v
        }
    };

    let mut query = Map::new();
    query.insert("dfid".into(), json!(dfid));
    query.insert("mid".into(), json!(mid));
    query.insert("uuid".into(), json!("-"));
    query.insert("appid".into(), json!(concept::APPID));
    query.insert("clientver".into(), json!(concept::CLIENTVER));
    query.insert("clienttime".into(), json!(clienttime));
    query.insert("plat".into(), json!("1070"));
    query.insert("version".into(), json!(concept::CLIENTVER));
    query.insert("from".into(), json!("all_tab"));
    query.insert("apiver".into(), json!(3));
    query.insert(
        "refresh_type".into(),
        json!(concept::int_or(q, "refresh_type", 1)),
    );
    query.insert("since_id".into(), json!(concept::int_or(q, "since_id", 0)));
    query.insert("user_type".into(), json!(concept::int_or(q, "user_type", 0)));
    query.insert("has_cache".into(), json!(concept::int_or(q, "has_cache", 0)));
    query.insert(
        "need_subscribed".into(),
        json!(concept::int_or(q, "need_subscribed", 1)),
    );
    query.insert("encoding".into(), json!(1));
    let area_code = {
        let v = q_str(q, "area_code", "");
        if v.is_empty() {
            "1".to_string()
        } else {
            v
        }
    };
    query.insert("area_code".into(), json!(area_code));

    let token = {
        let t = q_str(q, "token", "");
        if t.is_empty() { ck("token") } else { t }
    };
    if !token.is_empty() {
        query.insert("token".into(), json!(token));
    }
    let userid = {
        let u = q_str(q, "userid", "");
        if u.is_empty() { ck("userid") } else { u }
    };
    if !userid.is_empty() && userid != "0" {
        query.insert("userid".into(), json!(userid));
    }
    if let Some(session) = {
        let v = q_str(q, "session", "");
        if v.is_empty() { None } else { Some(v) }
    } {
        query.insert("session".into(), json!(session));
    }
    for key in ["language_ids", "tag_ids", "device_id"] {
        let v = q_str(q, key, "");
        if !v.is_empty() {
            query.insert(key.to_string(), json!(v));
        }
    }
    if let Some(qimei) = {
        let v = q_str(q, "qimei36", "");
        if v.is_empty() { None } else { Some(v) }
    } {
        query.insert("qimei36".into(), json!(qimei));
    }

    // 请求体：去重历史（数组 → JSON 串；缺失/null → 空串）
    let body = match q.get("history") {
        None | Some(Value::Null) => String::new(),
        Some(Value::String(s)) => s.clone(),
        Some(other) => other.to_string(),
    };

    concept::request(
        q,
        ctx,
        "POST",
        None,
        "/newsong/api/v1/recommend/index_v3",
        query,
        Some(body),
        "", // 该端点 UA 后缀为空：`Android16-1070-11621-130-0-`
        &[("Content-Type", "text/plain; charset=utf-8")],
    )
}