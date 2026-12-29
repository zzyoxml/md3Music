//! get_model: 获取社区音效列表。对应 JS module/get_model.js → GET /get/model
//! 上游: GET gateway.kugou.com/ocean/v6/sound/list（默认 gateway，android 签名，注入默认参数）。
//! 响应 `{ status: 1, data: [ { id, name, classify, tag_name, sound, intro, ... } ] }`，
//! classify=2 为官方蝰蛇音效，classify=3 为社区音效。

use crate::modules::{forward, q_num, Ctx};
use crate::request::ModuleResponse;
use serde_json::{json, Value};

/// GET /get/model?sort=&page=&pagesize=
///
/// sort: 排序，不传默认 2（3=最热，4=最新）；page: 页数；pagesize: 每页数量，默认 30。
pub fn handle(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let dm = json!({
        "super_vip": 1,
        "sound_ver": 2,
        "page": q_num(q, "page", 1),
        "pagesize": q_num(q, "pagesize", 30),
        "apiver": 3,
        "classify": "2,3",
        "plat": 2,
        "privilege": 1,
        "sort": q_num(q, "sort", 2),
    });
    forward(
        q, ctx, "GET", "/ocean/v6/sound/list", None,
        Some(dm), None, "android", &[], false, false,
    )
}

/// get_mode_info.js → /get/mode/info（音效详情，走 mobileservice 的 earphone 协议）。
pub fn handle_mode_info(q: &Value, ctx: &Ctx) -> Result<ModuleResponse, ModuleResponse> {
    let now_ms = (crate::cache::now_epoch_secs() * 1000.0) as i64;
    let dm = json!({
        "model_id": q_num(q, "model_id", 0),
        "req_src": "collection",
        "earphone_vip": 1,
        "sound_ver": 2,
        "key": crate::helper::sign_params_key(&now_ms.to_string(), "", ""),
        "page": q_num(q, "page", 1),
        "pagesize": q_num(q, "pagesize", 30),
    });
    forward(
        q, ctx, "GET", "/api/v5/earphone/get_model_info", Some("http://mobileservice.kugou.com"),
        Some(dm), None, "android", &[], false, false,
    )
}
