use md5::{Digest, Md5};
use num_traits::Zero;
use rsa::pkcs8::DecodePublicKey;
use rsa::traits::{PublicKeyParts, RandomizedEncryptor};
use rsa::BigUint;
use rsa::Oaep;
use rsa::RsaPublicKey;
use sha1::Sha1;
use sha2::Sha256;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

pub fn md5_hex(data: &[u8]) -> String {
    let mut hasher = Md5::new();
    hasher.update(data);
    let out = hasher.finalize();
    out.iter().map(|b| format!("{:02x}", b)).collect()
}

pub fn md5_hex_str(s: &str) -> String {
    md5_hex(s.as_bytes())
}

pub fn sha1_hex_str(s: &str) -> String {
    let mut hasher = Sha1::new();
    hasher.update(s.as_bytes());
    let out = hasher.finalize();
    out.iter().map(|b| format!("{:02x}", b)).collect()
}

/// Incremental md5 equivalent of CryptoJS.algo.MD5.create() with three updates.
pub fn md5_hex_3(part1: &[u8], part2: &[u8], part3: &[u8]) -> String {
    let mut hasher = Md5::new();
    hasher.update(part1);
    hasher.update(part2);
    hasher.update(part3);
    let out = hasher.finalize();
    out.iter().map(|b| format!("{:02x}", b)).collect()
}

/// Incremental md5 with four updates (signatureAndroids buffer branch).
pub fn md5_hex_4(part1: &[u8], part2: &[u8], part3: &[u8], part4: &[u8]) -> String {
    let mut hasher = Md5::new();
    hasher.update(part1);
    hasher.update(part2);
    hasher.update(part3);
    hasher.update(part4);
    let out = hasher.finalize();
    out.iter().map(|b| format!("{:02x}", b)).collect()
}

pub fn hex_encode(data: &[u8]) -> String {
    data.iter().map(|b| format!("{:02x}", b)).collect()
}

pub fn hex_to_bytes_lower(s: &str) -> Vec<u8> {
    hex_to_bytes(&s.to_lowercase())
}

/// AES-CBC encrypt with PKCS7 padding (CryptoJS default), select algorithm by key length.
///
/// Implemented manually on top of `BlockEncrypt`/`BlockDecrypt` because the
/// `cbc` crate's `Encryptor`/`Decryptor` produce WRONG ciphertext for AES-192
/// and AES-256 key sizes in the pinned `cipher`/`aes` versions (verified against
/// NIST SP 800-38A vectors and CryptoJS/Python; only AES-128 matched). The raw
/// block cipher is correct for all key sizes, so we chain CBC ourselves.
pub fn aes_cbc_encrypt(key: &[u8], iv: &[u8], plain: &[u8]) -> Vec<u8> {
    use aes::cipher::{generic_array::GenericArray, BlockEncrypt, BlockSizeUser, KeyInit};
    use aes::cipher::typenum::Unsigned;
    macro_rules! run {
        ($ty:ty) => {{
            let bs = <$ty as BlockSizeUser>::BlockSize::USIZE;
            let padded_len = ((plain.len() / bs) + 1) * bs;
            let mut data = vec![0u8; padded_len];
            data[..plain.len()].copy_from_slice(plain);
            let pad = (bs - (plain.len() % bs)) as u8;
            for b in data[plain.len()..].iter_mut() {
                *b = pad;
            }
            let cipher = <$ty>::new_from_slice(key).expect("aes key");
            let mut prev: Vec<u8> = iv.to_vec();
            let mut out = Vec::with_capacity(padded_len);
            for blk in data.chunks(bs) {
                let x: Vec<u8> = blk.iter().zip(prev.iter()).map(|(a, b)| a ^ b).collect();
                let in_ga = GenericArray::clone_from_slice(&x);
                let mut out_ga = GenericArray::clone_from_slice(&vec![0u8; bs]);
                cipher.encrypt_block_b2b(&in_ga, &mut out_ga);
                out.extend_from_slice(&out_ga);
                prev = out_ga.to_vec();
            }
            out
        }};
    }
    match key.len() {
        16 => run!(aes::Aes128),
        24 => run!(aes::Aes192),
        32 => run!(aes::Aes256),
        _ => panic!("invalid aes key length"),
    }
}

/// AES-CBC decrypt with PKCS7 unpadding (CryptoJS default).
///
/// ⚠️ **不可对长度非 block size 整数倍的输入调用**：下方
/// `GenericArray::clone_from_slice(blk)` 遇到 `data.chunks(bs)` 的短末块会 panic，
/// 而 release profile 是 `panic = "abort"`（见 `Cargo.toml`）→ **整个 App 直接崩**。
/// 调用方喂进来的密文可能来自上游的**未加密**响应（网关错误页 / 纯 JSON /
/// HTML），那种情况下长度几乎不可能恰好是 16 的倍数。
///
/// 回归：profile 包冷启动 `SIGABRT` + `Slice must be the same length as the array`
/// （`crypto.rs::playlist_aes_decrypt` → 本函数）。故此处**前置挡掉**并返回空 Vec，
/// 由调用方按「解密失败」处理。空 Vec 与 `base64_decode` 的
/// `unwrap_or_default()`（非法 base64 → 空）口径一致。
///
/// 注意：**不能用 `catch_unwind` 兜**——`panic = "abort"` 下它拦不住进程 abort，
/// 唯一正确的解法就是在 panic 发生前把输入挡掉。
pub fn aes_cbc_decrypt(key: &[u8], iv: &[u8], data: &[u8]) -> Vec<u8> {
    use aes::cipher::{generic_array::GenericArray, BlockDecrypt, BlockSizeUser, KeyInit};
    use aes::cipher::typenum::Unsigned;
    macro_rules! run {
        ($ty:ty) => {{
            let bs = <$ty as BlockSizeUser>::BlockSize::USIZE;
            let cipher = <$ty>::new_from_slice(key).expect("aes key");
            // 前置守卫：密文长度必须是 block size 的整数倍。上游偶发返回**未加密**
            // 响应（网关错误页 / 纯 JSON / HTML），调用方按密文喂进来时长度不齐，
            // 下方 GenericArray::clone_from_slice(blk) 会 panic，而 release 是
            // panic="abort" → 整个 App 崩（profile 包冷启动实测 SIGABRT）。
            // 空 Vec 与 base64_decode 的 unwrap_or_default 同口径，调用方按
            // 「解密失败」处理即可。不能改用 catch_unwind：abort 下拦不住。
            if data.is_empty() || data.len() % bs != 0 {
                return Vec::new();
            }
            let mut prev: Vec<u8> = iv.to_vec();
            let mut out = Vec::with_capacity(data.len());
            for blk in data.chunks(bs) {
                let in_ga = GenericArray::clone_from_slice(blk);
                let mut dec_ga = GenericArray::clone_from_slice(&vec![0u8; bs]);
                cipher.decrypt_block_b2b(&in_ga, &mut dec_ga);
                let plain_block: Vec<u8> = dec_ga.iter().zip(prev.iter()).map(|(a, b)| a ^ b).collect();
                out.extend_from_slice(&plain_block);
                prev = blk.to_vec();
            }
            let last = *out.last().unwrap_or(&0) as usize;
            if (1..=bs).contains(&last) && out.len() >= last {
                let pad_start = out.len() - last;
                if out[pad_start..].iter().all(|b| *b as usize == last) {
                    out.truncate(pad_start);
                }
            }
            out
        }};
    }
    match key.len() {
        16 => run!(aes::Aes128),
        24 => run!(aes::Aes192),
        32 => run!(aes::Aes256),
        _ => panic!("invalid aes key length"),
    }
}

/// P0: RSA 公钥解析结果缓存（pem 字符串 → RsaPublicKey）。
/// 原实现每次加密都重新 normalize_pem（字符串分配）+ from_public_key_pem（PEM 解析），
/// 公钥是编译期常量，首次解析后即可复用，登录/注册 RSA 热路径大幅减负。
fn cached_rsa_key(pem: &str) -> Arc<RsaPublicKey> {
    static CACHE: OnceLock<Mutex<HashMap<String, Arc<RsaPublicKey>>>> = OnceLock::new();
    let mut map = CACHE
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap();
    map.entry(pem.to_string())
        .or_insert_with(|| {
            Arc::new(RsaPublicKey::from_public_key_pem(&normalize_pem(pem)).expect("pem"))
        })
        .clone()
}

/// Raw RSA (no padding), like CryptoJS's plain modPow.
/// Replicates JS `cryptoRSAEncrypt`: input shorter than the modulus is
/// zero-padded to the RIGHT (Uint8Array of keyLength, data copied at offset 0),
/// then treated as a big-endian integer. Output is left-padded to modulus length.
pub fn rsa_raw_encrypt(pem: &str, data: &[u8]) -> Vec<u8> {
    let key = cached_rsa_key(pem);
    let n = key.n();
    let e = key.e();
    let mod_len = n.to_bytes_be().len();
    let mut padded_input = Vec::with_capacity(mod_len.max(data.len()));
    padded_input.extend_from_slice(data);
    while padded_input.len() < mod_len {
        padded_input.push(0);
    }
    let m = BigUint::from_bytes_be(&padded_input);
    let c = m.modpow(e, n);
    let bytes = c.to_bytes_be();
    // pad to modulus length
    let mut padded = vec![0u8; mod_len - bytes.len()];
    padded.extend_from_slice(&bytes);
    padded
}

/// RSA PKCS#1 v1.5 encrypt.
pub fn rsa_pkcs1v15_encrypt(pem: &str, data: &[u8]) -> Vec<u8> {
    use rsa::pkcs1v15::EncryptingKey;
    let key = cached_rsa_key(pem);
    let ep = EncryptingKey::new((*key).clone());
    let mut rng = rand::thread_rng();
    ep.encrypt_with_rng(&mut rng, data).expect("pkcs1v15")
}

/// RSA OAEP SHA256 encrypt.
pub fn rsa_oaep_sha256_encrypt(pem: &str, data: &[u8]) -> Vec<u8> {
    let key = cached_rsa_key(pem);
    let mut rng = rand::thread_rng();
    key.encrypt(&mut rng, Oaep::new::<Sha256>(), data)
        .expect("oaep sha256")
}

/// pem-rfc7468 要求 base64 每行不超过 64 字符；本项目常量是单行长串。
/// 重新按 64 字符折行，保证 `from_public_key_pem` 可解析。
fn normalize_pem(pem: &str) -> String {
    let mut label: Option<String> = None;
    let mut body = String::new();
    for line in pem.lines() {
        let t = line.trim();
        if t.is_empty() {
            continue;
        }
        if let Some(inner) = t.strip_prefix("-----BEGIN ") {
            label = Some(inner.trim_end_matches('-').trim().to_string());
            continue;
        }
        if t.starts_with("-----END ") {
            break;
        }
        body.push_str(&t.chars().filter(|c| !c.is_whitespace()).collect::<String>());
    }
    let label = label.unwrap_or_else(|| "PUBLIC KEY".to_string());
    let mut out = format!("-----BEGIN {}-----\n", label);
    let b64: Vec<char> = body.chars().collect();
    for (i, c) in b64.iter().enumerate() {
        out.push(*c);
        if (i + 1) % 64 == 0 && i + 1 < b64.len() {
            out.push('\n');
        }
    }
    if !b64.is_empty() {
        out.push('\n');
    }
    out.push_str(&format!("-----END {}-----", label));
    out
}

pub fn base64_encode(data: &[u8]) -> String {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    STANDARD.encode(data)
}

pub fn base64_decode(s: &str) -> Vec<u8> {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    STANDARD.decode(s.trim()).unwrap_or_default()
}

pub fn url_safe_base64_encode(data: &[u8]) -> String {
    use base64::engine::general_purpose::URL_SAFE_NO_PAD;
    use base64::Engine;
    URL_SAFE_NO_PAD.encode(data)
}

pub fn hex_to_bytes(s: &str) -> Vec<u8> {
    let s = s.trim();
    let mut out = Vec::with_capacity(s.len() / 2);
    let bytes = s.as_bytes();
    let mut i = 0;
    while i + 1 < bytes.len() {
        let hi = (bytes[i] as char).to_digit(16).unwrap_or(0) as u8;
        let lo = (bytes[i + 1] as char).to_digit(16).unwrap_or(0) as u8;
        out.push((hi << 4) | lo);
        i += 2;
    }
    out
}

/// md5 hex interpreted as a big decimal number (calculateMid).
pub fn md5_hex_to_decimal_str(data: &[u8]) -> String {
    let hex = md5_hex(data);
    let n = BigUint::parse_bytes(hex.as_bytes(), 16).unwrap_or_else(Zero::zero);
    n.to_str_radix(10)
}

/// base64 url-safe decode with padding fixes, used for accesskey params.
pub fn base64_url_decode(s: &str) -> Vec<u8> {
    let mut t = s.replace('-', "+").replace('_', "/");
    while t.len() % 4 != 0 {
        t.push('=');
    }
    base64_decode(&t)
}

pub fn base64_url_encode(data: &[u8]) -> String {
    url_safe_base64_encode(data)
}

pub const PUBLIC_RAS_KEY: &str = "-----BEGIN PUBLIC KEY-----\nMIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDIAG7QOELSYoIJvTFJhMpe1s/gbjDJX51HBNnEl5HXqTW6lQ7LC8jr9fWZTwusknp+sVGzwd40MwP6U5yDE27M/X1+UR4tvOGOqp94TJtQ1EPnWGWXngpeIW5GxoQGao1rmYWAu6oi1z9XkChrsUdC6DJE5E221wf/4WLFxwAtRQIDAQAB\n-----END PUBLIC KEY-----";

pub const PUBLIC_LITE_RAS_KEY: &str = "-----BEGIN PUBLIC KEY-----\nMIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDECi0Np2UR87scwrvTr72L6oO01rBbbBPriSDFPxr3Z5syug0O24QyQO8bg27+0+4kBzTBTBOZ/WWU0WryL1JSXRTXLgFVxtzIY41Pe7lPOgsfTCn5kZcvKhYKJesKnnJDNr5/abvTGf+rHG3YRwsCHcQ08/q6ifSioBszvb3QiwIDAQAB\n-----END PUBLIC KEY-----";

/// cryptoMd5(data): md5 hex of utf8 string (object input pre-stringified by caller).
pub fn crypto_md5_str(s: &str) -> String {
    md5_hex(s.as_bytes())
}

/// cryptoAesEncrypt(data, opt). Returns (hex, Option<tempKey>).
/// tempKey is Some when no opt.key was provided (JS returns {str, key}).
pub fn crypto_aes_encrypt(data: &str, opt_key: Option<&str>, opt_iv: Option<&str>) -> (String, Option<String>) {
    let buffer = data.as_bytes();
    let (key, iv, temp_key) = match (opt_key, opt_iv) {
        (Some(k), Some(i)) => (k.to_string(), i.to_string(), None),
        _ => {
            let tk = opt_key.map(|s| s.to_string()).unwrap_or_else(crate::util::random_string_lower_16);
            let md = md5_hex(tk.as_bytes());
            let key = md[..32].to_string();
            let iv = key[key.len() - 16..].to_string();
            (key, iv, Some(tk))
        }
    };
    let ct = aes_cbc_encrypt(key.as_bytes(), iv.as_bytes(), buffer);
    let hex = hex_encode(&ct);
    if opt_key.is_some() {
        (hex, None)
    } else {
        (hex, temp_key)
    }
}

/// cryptoAesDecrypt(data_hex, key, iv). key/iv are used as utf8 bytes.
/// Returns parsed JSON if possible, else the plaintext string.
pub fn crypto_aes_decrypt(data_hex: &str, key: &str, iv: Option<&str>) -> serde_json::Value {
    let real_key = if iv.is_none() {
        md5_hex(key.as_bytes())[..32].to_string()
    } else {
        key.to_string()
    };
    let real_iv = match iv {
        Some(i) => i.to_string(),
        None => real_key[real_key.len() - 16..].to_string(),
    };
    let ct = hex_to_bytes(data_hex);
    let pt = aes_cbc_decrypt(real_key.as_bytes(), real_iv.as_bytes(), &ct);
    let text = String::from_utf8_lossy(&pt).into_owned();
    serde_json::from_str(&text).unwrap_or(serde_json::Value::String(text))
}

/// rsaRawEncrypt(padded, publicKey) => hex string padded to modulus byte length * 2.
fn rsa_raw_encrypt_hex(pem: &str, data: &[u8]) -> String {
    hex_encode(&rsa_raw_encrypt(pem, data))
}

/// cryptoRSAEncrypt(data, publicKey) => hex. zero-pads to key length (JS semantics).
pub fn crypto_rsa_encrypt(data: &str, public_key: Option<&str>) -> String {
    let pem = public_key.unwrap_or(PUBLIC_LITE_RAS_KEY);
    rsa_raw_encrypt_hex(pem, data.as_bytes())
}

/// rsaEncrypt2(data) => PKCS#1 v1.5 encrypt with lite key, hex.
pub fn rsa_encrypt2(data: &str) -> String {
    hex_encode(&rsa_pkcs1v15_encrypt(PUBLIC_LITE_RAS_KEY, data.as_bytes()))
}

/// playlistAesEncrypt(data) => { key, str(base64) }. AES-128-CBC with md5-derived key/iv.
pub fn playlist_aes_encrypt(data: &str) -> (String, String) {
    let key = crate::util::random_string_lower(6);
    let md = md5_hex(key.as_bytes());
    let enc_key = md[..16].to_string();
    let iv = md[16..32].to_string();
    let ct = aes_cbc_encrypt(enc_key.as_bytes(), iv.as_bytes(), data.as_bytes());
    (key, base64_encode(&ct))
}

/// playlistAesDecrypt({key, str}) => parsed JSON or plaintext string.
///
/// 上游**未加密**（或返回的是网关错误页/HTML）时，`aes_cbc_decrypt` 因长度不齐
/// 返回空 Vec。此时明确回 `Value::Null` 而非空串：调用方（playlist.rs 的
/// `cloud_roundtrip`、user.rs 等）据此走「解密失败」分支，把失败原因带出去，
/// 而不是把空串当成一条业务响应返回给 UI。
pub fn playlist_aes_decrypt(key: &str, str_: &str) -> serde_json::Value {
    let md = md5_hex(key.as_bytes());
    let enc_key = md[..16].to_string();
    let iv = md[16..32].to_string();
    let ct = base64_decode(str_);
    // 非法 base64 → 空；长度非 16 倍数 → aes_cbc_decrypt 同样回空（其前置守卫）。
    // 两种情况都说明「这段响应不是密文」，统一回 Null 让调用方走失败分支。
    if ct.is_empty() {
        return serde_json::Value::Null;
    }
    let pt = aes_cbc_decrypt(enc_key.as_bytes(), iv.as_bytes(), &ct);
    if pt.is_empty() {
        return serde_json::Value::Null;
    }
    let text = String::from_utf8_lossy(&pt).into_owned();
    serde_json::from_str(&text).unwrap_or(serde_json::Value::String(text))
}

// ---------------------------------------------------------------------------
// 概念版 H5（kg-rsa）RSA：1024-bit 模数 + 自定义块布局
// ---------------------------------------------------------------------------
// 上游对应 `util/crypto.js::cryptoH5RsaEncryptHex`：概念版 H5 mobileCallProtocol
// 端点族（/youth/listen/level/rank 等）的 `p` 字段，公钥与 App 端 publicLiteRasKey
// **不同**，仅内嵌在 H5 页面脚本里，故单独内置模数。
const H5_CONCEPT_MODULUS_HEX: &str = concat!(
    "B1B1EC76A1BBDBF0D18E8CD9A87E53FA3881E2F004C67C9DDA2CA677DBEFA3D61",
    "DF8463FE12D84FF4B4699E02C9D41CAB917F5A8FB9E35580C4BDF97763A0420A4",
    "76295D763EE10174E6F9EBF7DF8A77BA5B20CDA4EE705DEF5BBA3C88567B9656E",
    "52C9CD5CD95CA735FF2D25F762B133273EEEB7B4F3EA8B6DA29040F3B67CD"
);

fn der_len(len: usize, out: &mut Vec<u8>) {
    if len < 0x80 {
        out.push(len as u8);
    } else if len <= 0xff {
        out.push(0x81);
        out.push(len as u8);
    } else {
        out.push(0x82);
        out.push((len >> 8) as u8);
        out.push((len & 0xff) as u8);
    }
}

fn der_tlv(tag: u8, content: &[u8]) -> Vec<u8> {
    let mut out = vec![tag];
    der_len(content.len(), &mut out);
    out.extend_from_slice(content);
    out
}

/// 由模数+e 生成 SPKI PEM（`rsa` crate 的 from_public_key_pem 只吃 SPKI）。
fn h5_concept_public_pem() -> &'static str {
    static PEM: OnceLock<String> = OnceLock::new();
    PEM.get_or_init(|| {
        let mut n = hex_to_bytes(H5_CONCEPT_MODULUS_HEX);
        // INTEGER 要求正整数：最高位为 1 时补 0x00
        if n.first().is_some_and(|b| b & 0x80 != 0) {
            let mut with_zero = vec![0u8];
            with_zero.extend_from_slice(&n);
            n = with_zero;
        }
        let e = vec![0x01, 0x00, 0x01]; // 65537
        let mut rsa_pub = Vec::new();
        rsa_pub.extend_from_slice(&der_tlv(0x02, &n));
        rsa_pub.extend_from_slice(&der_tlv(0x02, &e));
        let rsa_pub = der_tlv(0x30, &rsa_pub);
        // AlgorithmIdentifier: rsaEncryption + NULL
        let alg_id = vec![
            0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05,
            0x00,
        ];
        let mut bit_str_content = vec![0x00];
        bit_str_content.extend_from_slice(&rsa_pub);
        let bit_str = der_tlv(0x03, &bit_str_content);
        let mut spki = Vec::new();
        spki.extend_from_slice(&alg_id);
        spki.extend_from_slice(&bit_str);
        let spki = der_tlv(0x30, &spki);
        let b64 = base64_encode(&spki);
        let mut pem = String::from("-----BEGIN PUBLIC KEY-----\n");
        for chunk in b64.as_bytes().chunks(64) {
            pem.push_str(std::str::from_utf8(chunk).unwrap_or_default());
            pem.push('\n');
        }
        pem.push_str("-----END PUBLIC KEY-----");
        pem
    })
}

/// 概念版 H5 自定义块布局（非标准 PKCS#1 v1.5）：
///   block[0..m-1] = 明文反转；block[m] = 0x00；block[m+1..125] = 非零随机；
///   block[126] = 0x02；block[127] = 0x00；随后按小端装配做 raw RSA。
/// 输出定长 256 位小写 hex。
pub fn crypto_h5_rsa_encrypt_hex(data: &[u8]) -> String {
    const BLOCK: usize = 128;
    assert!(data.len() <= 117, "data length exceeds RSA-1024 block");
    let mut block = vec![0u8; BLOCK];
    // 先铺随机非零字节（顺序无关，后面按上游写法覆盖指定位置）
    for byte in block.iter_mut() {
        let mut b: u8 = 0;
        while b == 0 {
            b = rand::random::<u8>();
        }
        *byte = b;
    }
    for (i, byte) in data.iter().enumerate() {
        block[data.len() - 1 - i] = *byte;
    }
    block[data.len()] = 0x00;
    block[126] = 0x02;
    block[127] = 0x00;
    // 小端装配：整数的大端字节即整块反转
    block.reverse();
    let ct = rsa_raw_encrypt(h5_concept_public_pem(), &block);
    hex_encode(&ct)
}
