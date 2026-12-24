//! Linux 桌面移植：TLS 信任根装配。
//!
//! 默认仍使用 `webpki-roots`（Mozilla 公共根，Android 构建行为不变）；桌面构建
//! 额外读取 `SSL_CERT_FILE` 指向的 PEM 证书作为**附加**信任锚，使系统级 CA /
//! 企业 HTTPS 代理的根证书能够生效（标准 OpenSSL/curl 约定）。

use std::sync::Arc;

/// 内置公共根 + （桌面）`SSL_CERT_FILE` 中的附加根证书。
pub fn root_store() -> rustls::RootCertStore {
    let mut roots = rustls::RootCertStore {
        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
    };
    #[cfg(not(target_os = "android"))]
    {
        if let Ok(path) = std::env::var("SSL_CERT_FILE") {
            if let Ok(pem) = std::fs::read(&path) {
                let mut cursor = std::io::Cursor::new(pem);
                match rustls_pemfile::certs(&mut cursor).collect::<Result<Vec<_>, _>>() {
                    Ok(certs) => {
                        let total = certs.len();
                        let mut added = 0usize;
                        for cert in certs {
                            if roots.add(cert).is_ok() {
                                added += 1;
                            }
                        }
                        log::info!(
                            "[tls] SSL_CERT_FILE={path}: {added}/{total} extra root(s) loaded"
                        );
                    }
                    Err(err) => log::warn!("[tls] SSL_CERT_FILE={path} parse failed: {err}"),
                }
            }
        }
    }
    roots
}

/// 与 ureq 2.12 / mss_http 同装配的 rustls ClientConfig（ring + 上述信任根）。
pub fn client_config() -> Result<Arc<rustls::ClientConfig>, String> {
    let config = rustls::ClientConfig::builder_with_provider(
        rustls::crypto::ring::default_provider().into(),
    )
    .with_protocol_versions(&[&rustls::version::TLS12, &rustls::version::TLS13])
    .map_err(|e| format!("tls versions config failed: {e}"))?
    .with_root_certificates(root_store())
    .with_no_client_auth();
    Ok(Arc::new(config))
}
