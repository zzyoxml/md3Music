//! youth 系列：channel_all / channel_amway / channel_detail / channel_similar /
//! channel_song / channel_song_detail / day_vip / day_vip_upgrade / dynamic /
//! dynamic_recent / listen_song / month_vip_record / union_vip / user_song / vip
//! 对应 JS module/youth*.js

use crate::cache::now_epoch_secs;
use crate::concept;
use crate::modules::{c_str, forward, q_num, q_str, Ctx};
use crate::request::ModuleResponse;
use serde_json::{json, Value};

/// 从 query 的 body 子对象取值：JS `params?.body?.x || params?.x`。
fn body_or_param(q: &Value, key: &str) -> Value {
    if let Some(b) = q.get("body") {
        if let Some(v) = b.get(key) {
            return v.clone();
        }
    }
    q.get(key).cloned().unwrap_or(Value::Null)
}

/// youth_channel_all.js → /youth/channel/all。
pub fn handle_channel_all(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "page": q_num(q, "page", 1),
        "pagesize": q_num(q, "pagesize", 30),
        "type": 1,
    });
    forward(
        q, ctx, "get", "/youth/v2/channel/channel_all_list", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_channel_amway.js → /youth/channel/amway。
pub fn handle_channel_amway(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "global_collection_id": q_str(q, "global_collection_id", ""),
    });
    forward(
        q, ctx, "get", "/youth/api/amway/v2/index", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_channel_detail.js → /youth/channel/detail。
pub fn handle_channel_detail(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let ids = q_str(q, "global_collection_id", "");
    let data: Vec<Value> = ids
        .split(',')
        .map(|s| json!({ "global_collection_id": s }))
        .collect();
    let dm = json!({ "data": data });
    forward(
        q, ctx, "post", "/youth/api/channel/v1/channel_list_by_id", None, None,
        Some(dm), "android", &[], false, false,
    )
}

/// youth_channel_similar.js → /youth/channel/similar。
pub fn handle_channel_similar(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let vip_type: i64 = {
        let vp = q_str(q, "vip_type", "");
        let cv = c_str(q, "vip_type");
        if !vp.is_empty() {
            vp.trim().parse().unwrap_or(0)
        } else if !cv.is_empty() {
            cv.trim().parse().unwrap_or(0)
        } else {
            0
        }
    };
    let dm = json!({
        "area_code": 1,
        "playlist_ver": 2,
        "vip_type": vip_type,
        "platform": "ios",
    });
    forward(
        q, ctx, "post", "/youth/v1/channel/get_friendly_channel", None,
        Some(json!({ "channel_id": q_str(q, "channel_id", "") })), Some(dm), "android", &[], false, false,
    )
}

/// youth_channel_song.js → /youth/channel/song。
pub fn handle_channel_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "global_collection_id": q_str(q, "global_collection_id", ""),
        "pagesize": q_num(q, "pagesize", 30),
        "page": q_num(q, "page", 1),
        "is_filter": 0,
    });
    forward(
        q, ctx, "get", "/youth/api/channel/v1/channel_get_song_audit_passed", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_channel_song_detail.js → /youth/channel/song/detail。
pub fn handle_channel_song_detail(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "global_collection_id": q_str(q, "global_collection_id", ""),
        "fileid": q_str(q, "fileid", ""),
    });
    forward(
        q, ctx, "get", "/youth/v2/post/get_song_detail", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_channel_sub.js → /youth/channel/sub（t=0 取消订阅，默认订阅）。
pub fn handle_channel_sub(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let t = if q_num(q, "t", 1) == 0 { 0 } else { 1 };
    let pm = json!({
        "global_collection_id": q_str(q, "global_collection_id", ""),
        "source": 1,
    });
    if t == 0 {
        forward(
            q, ctx, "delete", "/youth/v1/channel_un_subscribe", None,
            Some(pm), None, "android", &[], false, false,
        )
    } else {
        forward(
            q, ctx, "post", "/youth/v1/channel_subscribe", None,
            Some(pm), None, "android", &[], false, false,
        )
    }
}

/// youth_day_vip.js → /youth/day/vip（领取一天 VIP）。
pub fn handle_day_vip(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let receive_day = body_or_param(q, "receive_day");
    let pm = json!({
        "source_id": 90139,
        "receive_day": receive_day,
    });
    let dm = json!({
        "receive_day": receive_day,
    });
    forward(
        q, ctx, "post", "/youth/v1/recharge/receive_vip_listen_song", None,
        Some(pm), Some(dm), "android", &[], false, false,
    )
}

/// youth_day_vip_upgrade.js → /youth/day/vip/upgrade（升级 VIP）。
pub fn handle_day_vip_upgrade(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let userid: i64 = {
        let pv = q_str(q, "userid", "");
        if !pv.is_empty() {
            pv.trim().parse().unwrap_or(0)
        } else {
            let cv = c_str(q, "userid");
            if !cv.is_empty() {
                cv.trim().parse().unwrap_or(0)
            } else {
                0
            }
        }
    };
    let pm = json!({
        "kugouid": userid,
        "ad_type": 1,
    });
    forward(
        q, ctx, "post", "/youth/v1/listen_song/upgrade_vip_reward", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_dynamic.js → /youth/dynamic。
pub fn handle_dynamic(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    forward(
        q, ctx, "get", "/youth/v3/user/get_dynamic", None, None, None, "android", &[], false, false,
    )
}

/// youth_dynamic_recent.js → /youth/dynamic/recent。
pub fn handle_dynamic_recent(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    forward(
        q, ctx, "get", "/youth/v3/user/recent_dynamic", None, None, None, "android", &[], false, false,
    )
}

/// youth_listen_song.js → /youth/listen/song（听歌领取 VIP 上报）。
pub fn handle_listen_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let dm = json!({
        "mixsongid": q_num(q, "mixsongid", 666075191),
    });
    forward(
        q, ctx, "POST", "/youth/v2/report/listen_song", None,
        Some(json!({ "clientver": 10566 })), Some(dm), "android",
        &[
            ("user-agent", "Android13-1070-10566-201-0-ReportPlaySongToServerProtocol-wifi"),
            ("content-type", "application/json; charset=utf-8"),
        ],
        false, false,
    )
}

/// youth_month_vip_record.js → /youth/month/vip/record。
pub fn handle_month_vip_record(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({ "latest_limit": 100 });
    forward(
        q, ctx, "get", "/youth/v1/activity/get_month_vip_record", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_union_vip.js → /youth/union/vip。
pub fn handle_union_vip(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "busi_type": "concept",
        "opt_product_types": "dvip,qvip",
        "product_type": "svip",
    });
    forward(
        q, ctx, "get", "/v1/get_union_vip", Some("https://kugouvip.kugou.com"),
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_user_song.js → /youth/user/song。
pub fn handle_user_song(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "filter_video": 0,
        "type": q_num(q, "type", 0),
        "userid": q_str(q, "userid", ""),
        "pagesize": q_num(q, "pagesize", 30),
        "page": q_num(q, "page", 1),
        "is_filter": 0,
    });
    forward(
        q, ctx, "get", "/youth/v1/get_user_song_public", None,
        Some(pm), None, "android", &[], false, false,
    )
}

/// youth_vip.js → /youth/vip（广告播放上报领 VIP）。
pub fn handle_vip(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let now_ms = (now_epoch_secs() * 1000.0) as i64;
    let dm = json!({
        "ad_id": 12307537187i64,
        "play_end": now_ms,
        "play_start": now_ms - 30000,
    });
    forward(
        q, ctx, "post", "/youth/v1/ad/play_report", None, None,
        Some(dm), "android", &[], false, false,
    )
}

// ---------------------------------------------------------------------------
// 概念版（clientver 11621）新增端点族：听歌排行 / 听歌历史云同步 / 频道歌曲列表
// 协议细节见 `src/concept.rs` 与上游 `module/youth_listen_rank.js` 等文件。
// ---------------------------------------------------------------------------

/// youth_channel_song_list.js → /youth/channel/song/list。
///
/// 与 `/youth/channel/song`（audit_passed）不同源：走 youth.kugou.com 的
/// channel_get_song_list，`types=2` 固定。
pub fn handle_channel_song_list(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let pm = json!({
        "global_collection_id": q_str(q, "global_collection_id", ""),
        "pagesize": q_num(q, "pagesize", 20),
        "page": q_num(q, "page", 1),
        "types": 2,
        "is_filter": 0,
        "apiver": 3,
    });
    forward(
        q, ctx, "get", "/api/channel/v1/channel_get_song_list", Some("https://youth.kugou.com"),
        Some(pm), None, "android", &[], false, false,
    )
}

/// 概念版听歌排行公共构造（youth_listen_rank.js::buildRequestOptions）。
///
/// 鉴权完全依赖 body.p（概念版 RSA 公钥加密的 `{clienttime, token}`），
/// query / header 不需要 token / userid / Cookie。
fn listen_rank_request(
    q: &Value,
    ctx: &Ctx,
    path: &str,
    list_type: i64,
) -> Result<ModuleResponse, ModuleResponse> {
    let c = concept::cred(q);
    let uid: i64 = match c.userid.trim().parse() {
        Ok(v) if v > 0 => v,
        _ => {
            return Err(concept::need_login(
                "缺少 userid / token：概念版听歌排行需要登录态。",
            ))
        }
    };
    if c.token.is_empty() {
        return Err(concept::need_login(
            "缺少 userid / token：概念版听歌排行需要登录态。",
        ));
    }
    let clienttime = concept::client_time_secs();
    let p_plain = json!({ "clienttime": clienttime, "token": c.token }).to_string();
    let data = json!({
        "userid": uid,
        "t_userid": uid,
        "p": crate::crypto::crypto_rsa_encrypt(&p_plain, None).to_uppercase(),
        "area_code": "1",
        "list_type": list_type,
        "cover": 2,
        "concept": "1",
    });

    let mut query = serde_json::Map::new();
    query.insert("dfid".into(), json!(c.dfid));
    query.insert("appid".into(), json!(concept::APPID));
    query.insert("mid".into(), json!(c.mid));
    query.insert("clientver".into(), json!(concept::CLIENTVER));
    query.insert("plat".into(), json!(1070));
    query.insert("clienttime".into(), json!(clienttime));
    query.insert("uuid".into(), json!("-"));

    concept::request(
        q, ctx, "POST", Some("https://listenservice.kugou.com"), path, query,
        Some(data.to_string()), "RecentPlayRankProtocol",
        &[
            ("Content-Type", "application/json; charset=utf-8"),
            ("KG-RC", "1"),
            ("KG-Rec", "1"),
            ("KG-FAKE", &uid.to_string()),
        ],
    )
}

/// youth_listen_rank.js → /youth/listen/rank（type=0 最近一周榜 / 1 累计总榜）。
pub fn handle_listen_rank(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let list_type = concept::int_or(q, "type", 0);
    listen_rank_request(q, ctx, "/v3/get_list", list_type)
}

/// youth_listen_rank_total.js → /youth/listen/rank/total（听歌总数 + 三张封面）。
pub fn handle_listen_rank_total(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    listen_rank_request(q, ctx, "/v3/get_listen_total", 1)
}

/// youth_listen_level_rank.js → /youth/listen/level/rank（全球年榜/省月榜/市周榜）。
///
/// 请求体完全由页面脚本本地加密：`params` = AES-256-CBC(json) hex、
/// `p` = H5 自定义块 RSA(`{clienttime, key}`)，query 用 **Web 盐**签名。
pub fn handle_listen_level_rank(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let c = concept::cred(q);
    let uid: i64 = match c.userid.trim().parse() {
        Ok(v) if v > 0 => v,
        _ => {
            return Err(concept::need_login(
                "缺少 userid / token：听歌等级榜需要登录态，userid 必须与 token 所属账号一致。",
            ))
        }
    };
    if c.token.is_empty() {
        return Err(concept::need_login(
            "缺少 userid / token：听歌等级榜需要登录态，userid 必须与 token 所属账号一致。",
        ));
    }
    let rank_type = concept::int_or(q, "rank_type", 2);
    let page = concept::int_or(q, "page", 1);
    let page_size = concept::int_or(q, "page_size", 30);
    let now_ms = (crate::cache::now_epoch_secs() * 1000.0) as i64;
    let clienttime = now_ms.to_string();

    // 旧用法兼容：客户端密文体整体透传（key 顺序 userid → p → params）
    let data = match (q_str(q, "p", ""), q_str(q, "params", "")) {
        (p, pm) if !p.is_empty() && !pm.is_empty() => json!({
            "userid": c.userid,
            "p": p,
            "params": pm,
        }),
        _ => {
            let aes_plain = json!({
                "token": c.token,
                "page": page,
                "page_size": page_size,
                "rank_type": rank_type,
                "busi_type": "concept",
                "get_type": 3,
            })
            .to_string();
            let (aes_hex, temp_key) = crate::crypto::crypto_aes_encrypt(&aes_plain, None, None);
            let p_plain = json!({
                "clienttime": clienttime,
                "key": temp_key.unwrap_or_default(),
            })
            .to_string();
            json!({
                "userid": c.userid,
                "p": crate::crypto::crypto_h5_rsa_encrypt_hex(p_plain.as_bytes()),
                "params": aes_hex,
            })
        }
    };

    let mut query = serde_json::Map::new();
    query.insert("appid".into(), json!(concept::APPID));
    query.insert("mid".into(), json!(c.mid));
    query.insert("uuid".into(), json!("-"));
    query.insert("dfid".into(), json!(c.dfid));
    query.insert("userid".into(), json!(c.userid));
    query.insert("token".into(), json!(c.token));
    query.insert("clientver".into(), json!(concept::CLIENTVER));
    query.insert("clienttime".into(), json!(clienttime));
    query.insert("srcappid".into(), json!(concept::SRC_APPID));
    // web 盐签名：盐 + 排序后 k=v + JSON.stringify(body) + 盐
    query.insert(
        "signature".into(),
        json!(crate::helper::signature_web_params_with_data(
            &Value::Object(query.clone()),
            &data.to_string()
        )),
    );

    let mut o = crate::request::RequestOptions::new("/v1/youth/get_rank_list")
        .post("/v1/youth/get_rank_list")
        .base_url("https://userinfoservice.kugou.com")
        .params(Value::Object(query))
        .string_body(data.to_string())
        .clear_default_params(true)
        .not_signature(true)
        .not_sign(true)
        .cookie(crate::modules::q_cookie(q))
        .header("User-Agent", &concept::ua("mobileCallProtocol-wifi"))
        .header("Content-Type", "application/json")
        .header("x-router", "userinfoservice.kugou.com")
        .header("KG-THash", "26c94b9")
        .header("KG-Rec", "1")
        .header("KG-RC", "1")
        .header("KG-RFB", "0")
        .header("KG-FAKE", &uid.to_string())
        .header("KG-CLIENTTIMEMS", &now_ms.to_string());
    if let Some(devid) = {
        let v = q_str(q, "kg_devid", "");
        if v.is_empty() { None } else { Some(v) }
    } {
        o = o.header("KG-DEVID", &devid);
    }
    ctx.send(&o)
}

/// youth_playhistory_upload.js → /youth/playhistory/upload（听歌历史云同步上传）。
///
/// 客户端每批最多 100 首，按批串行发送以免断点（bp）乱序；多批时合并
/// `uploaded_mix_ids` / `upload_result` 后返回最后一批的响应。
pub fn handle_playhistory_upload(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    const MAX_PER_BATCH: usize = 100;
    let c = concept::cred(q);
    let uid: i64 = match c.userid.trim().parse() {
        Ok(v) if v > 0 => v,
        _ => {
            return Err(concept::need_login(
                "缺少 userid / token：概念版听歌历史上传需要登录态。",
            ))
        }
    };
    if c.token.is_empty() {
        return Err(concept::need_login(
            "缺少 userid / token：概念版听歌历史上传需要登录态。",
        ));
    }
    let now = concept::client_time_secs();
    let def_ot = concept::to_int(q, "ot").unwrap_or(now);
    let def_pc = concept::to_int(q, "pc").unwrap_or(1);
    let def_op = concept::to_int(q, "op").unwrap_or(1);
    if def_ot < 0 || def_pc < 0 || !(def_op == 0 || def_op == 1) {
        return Err(concept::fail(
            "ot / pc / op 必须是非负整数，且 op 只能为 0 或 1。",
        ));
    }

    // 输入：songs（数组或 JSON 字符串）或单条 mxid
    let raw_items: Vec<Value> = match q.get("songs") {
        Some(Value::Array(a)) => a.clone(),
        Some(Value::String(s)) => match serde_json::from_str::<Value>(s) {
            Ok(Value::Array(a)) => a,
            _ => {
                return Err(concept::fail(
                    "songs 为空或包含非法记录：mxid 必须为正整数。",
                ))
            }
        },
        _ => match concept::to_int(q, "mxid") {
            Some(m) => vec![json!({ "mxid": m })],
            None => Vec::new(),
        },
    };
    if raw_items.is_empty() {
        return Err(concept::fail(
            "缺少 songs 或 mxid：至少提供一条听歌记录。",
        ));
    }

    let mut songs: Vec<Value> = Vec::new();
    for item in raw_items {
        let obj = if item.is_object() {
            item.clone()
        } else {
            json!({ "mxid": item })
        };
        let mxid = ["mxid", "mixsongid", "album_audio_id"]
            .iter()
            .find_map(|k| obj.get(*k).and_then(|v| match v {
                Value::Number(n) => n.as_i64(),
                Value::String(s) => s.trim().parse::<i64>().ok(),
                _ => None,
            }));
        let ot = obj
            .get("ot")
            .and_then(|v| match v {
                Value::Number(n) => n.as_i64(),
                Value::String(s) => s.trim().parse::<i64>().ok(),
                _ => None,
            })
            .unwrap_or(def_ot);
        let pc = obj
            .get("pc")
            .and_then(|v| match v {
                Value::Number(n) => n.as_i64(),
                Value::String(s) => s.trim().parse::<i64>().ok(),
                _ => None,
            })
            .unwrap_or(def_pc);
        let op = obj
            .get("op")
            .and_then(|v| match v {
                Value::Number(n) => n.as_i64(),
                Value::String(s) => s.trim().parse::<i64>().ok(),
                _ => None,
            })
            .unwrap_or(def_op);
        let Some(mxid) = mxid.filter(|v| *v > 0) else { continue };
        if ot < 0 || pc < 0 || !(op == 0 || op == 1) {
            continue;
        }
        songs.push(json!({ "mxid": mxid, "ot": ot, "pc": pc, "op": op }));
    }
    if songs.is_empty() {
        return Err(concept::fail(
            "songs 为空或包含非法记录：mxid 必须为正整数。",
        ));
    }

    let dev_type = concept::int_or(q, "type", 1);
    let mut uploaded_mix_ids: Vec<Value> = Vec::new();
    let mut upload_result: Vec<Value> = Vec::new();
    let mut last: Option<ModuleResponse> = None;
    for chunk in songs.chunks(MAX_PER_BATCH) {
        let body = json!({
            "songs": chunk,
            "userid": uid,
            "token": c.token,
            "type": dev_type,
        });
        let clienttime = concept::client_time_secs();
        let mut query = concept::base_query(q, clienttime);
        query.insert("dfid".into(), json!(c.dfid));
        let resp = concept::request(
            q, ctx, "POST", Some("https://gateway.kugou.com"),
            "/playhistory/youth/v1/upload_songs", query,
            Some(body.to_string()), "HistoryCloudUploadSongsProtocol",
            &[("Content-Type", "application/json; charset=utf-8")],
        )?;
        let parsed = resp.body.to_json();
        let failed = resp.status != 200
            || parsed
                .get("status")
                .and_then(|v| v.as_i64())
                .is_some_and(|v| v == 0);
        if failed {
            // 中途失败：直接返回该批响应，不吞掉已有进度信息
            return Ok(resp);
        }
        if let Some(data) = parsed.get("data") {
            if let Some(list) = data.get("uploaded_mix_ids").and_then(|v| v.as_array()) {
                uploaded_mix_ids.extend(list.iter().cloned());
            }
            if let Some(list) = data.get("upload_result").and_then(|v| v.as_array()) {
                upload_result.extend(list.iter().cloned());
            }
        }
        last = Some(resp);
    }
    let mut out = last.expect("songs is non-empty");
    if let Some(serde_json::Value::Object(map)) = out.body.as_mut_json() {
        if let Some(serde_json::Value::Object(data)) = map.get_mut("data") {
            if !uploaded_mix_ids.is_empty() {
                data.insert("uploaded_mix_ids".into(), Value::Array(uploaded_mix_ids));
            }
            if !upload_result.is_empty() {
                data.insert("upload_result".into(), Value::Array(upload_result));
            }
        }
    }
    Ok(out)
}

/// youth_playhistory_get.js → /youth/playhistory/get（听歌历史云同步拉取）。
pub fn handle_playhistory_get(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let c = concept::cred(q);
    let uid: i64 = match c.userid.trim().parse() {
        Ok(v) if v > 0 => v,
        _ => {
            return Err(concept::need_login(
                "缺少 userid / token：概念版听歌历史拉取需要登录态。",
            ))
        }
    };
    if c.token.is_empty() {
        return Err(concept::need_login(
            "缺少 userid / token：概念版听歌历史拉取需要登录态。",
        ));
    }
    let clienttime = concept::client_time_secs();
    let mut query = concept::base_query(q, clienttime);
    query.insert("type".into(), json!(concept::int_or(q, "type", 1)));
    query.insert("userid".into(), json!(uid));
    query.insert("token".into(), json!(c.token));
    if let Some(bp) = q.get("bp").map(|v| match v {
        Value::String(s) => s.clone(),
        other => other.to_string(),
    }) {
        if !bp.is_empty() && bp != "null" {
            query.insert("bp".into(), json!(bp));
        }
    }
    concept::request(
        q, ctx, "GET", Some("https://gateway.kugou.com"),
        "/playhistory/youth/v1/get_songs", query, None, "HistoryFetchProtocol", &[],
    )
}
