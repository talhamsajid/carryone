use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BridgeConfig {
    pub android_listen_addr: String,
    pub ios_listen_addr: String,
    pub lan_ip: Option<String>,
    pub local_hostname: Option<String>,
    pub tls_pin_sha256: String,
    pub cert_path: PathBuf,
    pub key_path: PathBuf,
    pub db_path: PathBuf,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BridgeSecrets {
    pub android_token: String,
    pub ios_token: String,
}

pub fn base_dir() -> Result<PathBuf, String> {
    if let Ok(custom) = std::env::var("ANDROID_IOS_SYNC_HOME") {
        let trimmed = custom.trim();
        if !trimmed.is_empty() {
            return Ok(PathBuf::from(trimmed));
        }
    }
    let home = std::env::var("HOME").map_err(|_| "HOME environment variable is not set".to_string())?;
    Ok(PathBuf::from(home).join(".config").join("android-ios-sync"))
}

fn config_file_path(dir: &Path) -> PathBuf {
    dir.join("config.json")
}

fn secrets_file_path(dir: &Path) -> PathBuf {
    dir.join("secrets.json")
}

fn set_mode(path: &Path, mode: u32) -> Result<(), String> {
    let perms = fs::Permissions::from_mode(mode);
    fs::set_permissions(path, perms)
        .map_err(|e| format!("failed to set permissions on {}: {e}", path.display()))
}

fn generate_token_hex() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    hex::encode(bytes)
}

fn openssl_bin() -> &'static str {
    let homebrew = "/opt/homebrew/bin/openssl";
    if Path::new(homebrew).exists() {
        homebrew
    } else {
        "openssl"
    }
}

fn detect_lan_ip() -> Option<String> {
    for iface in ["en0", "en1"] {
        let out = Command::new("ipconfig").args(["getifaddr", iface]).output().ok()?;
        if out.status.success() {
            let ip = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if !ip.is_empty() && ip.parse::<std::net::IpAddr>().is_ok() {
                return Some(ip);
            }
        }
    }
    None
}

fn detect_local_hostname() -> Option<String> {
    let out = Command::new("scutil").args(["--get", "LocalHostName"]).output().ok()?;
    if !out.status.success() {
        return None;
    }
    let host = String::from_utf8_lossy(&out.stdout).trim().to_string();
    if host.is_empty() {
        None
    } else {
        Some(format!("{host}.local"))
    }
}

fn generate_tls_cert(
    tls_dir: &Path,
    cert_path: &Path,
    key_path: &Path,
    lan_ip: Option<&str>,
    local_hostname: Option<&str>,
) -> Result<String, String> {
    let cnf_path = tls_dir.join("openssl.cnf");
    let mut alt_names = String::from("IP.1 = 127.0.0.1\nDNS.1 = localhost\n");
    if let Some(ip) = lan_ip {
        alt_names.push_str(&format!("IP.2 = {ip}\n"));
    }
    if let Some(host) = local_hostname {
        alt_names.push_str(&format!("DNS.2 = {host}\n"));
    }

    let cn = local_hostname.unwrap_or("localhost");
    let cnf = format!(
        "[req]\ndistinguished_name = dn\nx509_extensions = v3_req\nprompt = no\n\
         [dn]\nCN = {cn}\n\
         [v3_req]\nbasicConstraints = CA:FALSE\nkeyUsage = digitalSignature, keyEncipherment\n\
         extendedKeyUsage = serverAuth\nsubjectAltName = @alt_names\n\
         [alt_names]\n{alt_names}"
    );
    fs::write(&cnf_path, cnf).map_err(|e| format!("failed to write openssl config: {e}"))?;

    let status = Command::new(openssl_bin())
        .args([
            "req",
            "-x509",
            "-newkey",
            "ec",
            "-pkeyopt",
            "ec_paramgen_curve:P-256",
            "-nodes",
            "-sha256",
            "-days",
            "3650",
            "-keyout",
        ])
        .arg(key_path)
        .arg("-out")
        .arg(cert_path)
        .arg("-config")
        .arg(&cnf_path)
        .output()
        .map_err(|e| format!("failed to run openssl: {e}"))?;

    let _ = fs::remove_file(&cnf_path);
    if !status.status.success() {
        return Err(format!(
            "openssl cert generation failed: {}",
            String::from_utf8_lossy(&status.stderr)
        ));
    }

    set_mode(key_path, 0o600)?;
    set_mode(cert_path, 0o644)?;
    compute_cert_pin_sha256(cert_path)
}

pub fn compute_cert_pin_sha256(cert_path: &Path) -> Result<String, String> {
    let out = Command::new(openssl_bin())
        .args(["x509", "-in"])
        .arg(cert_path)
        .args(["-outform", "DER"])
        .output()
        .map_err(|e| format!("failed to convert cert to DER: {e}"))?;
    if !out.status.success() {
        return Err(format!(
            "openssl x509 DER failed: {}",
            String::from_utf8_lossy(&out.stderr)
        ));
    }
    Ok(hex::encode(Sha256::digest(&out.stdout)))
}

pub fn init_at(dir: &Path, force: bool) -> Result<BridgeConfig, String> {
    let cfg_path = config_file_path(dir);
    let sec_path = secrets_file_path(dir);
    if !force && (cfg_path.exists() || sec_path.exists()) {
        return Err(format!(
            "configuration already exists in {} (pass --force to regenerate)",
            dir.display()
        ));
    }

    fs::create_dir_all(dir).map_err(|e| format!("failed to create {}: {e}", dir.display()))?;
    set_mode(dir, 0o700)?;

    let tls_dir = dir.join("tls");
    fs::create_dir_all(&tls_dir)
        .map_err(|e| format!("failed to create {}: {e}", tls_dir.display()))?;
    set_mode(&tls_dir, 0o700)?;

    let cert_path = tls_dir.join("cert.pem");
    let key_path = tls_dir.join("key.pem");
    let db_path = dir.join("sync.db");

    let lan_ip = detect_lan_ip();
    let local_hostname = detect_local_hostname();
    let pin = generate_tls_cert(
        &tls_dir,
        &cert_path,
        &key_path,
        lan_ip.as_deref(),
        local_hostname.as_deref(),
    )?;

    let secrets = BridgeSecrets {
        android_token: generate_token_hex(),
        ios_token: generate_token_hex(),
    };
    let secrets_json =
        serde_json::to_string_pretty(&secrets).map_err(|e| format!("serialize secrets: {e}"))?;
    fs::write(&sec_path, secrets_json)
        .map_err(|e| format!("failed to write {}: {e}", sec_path.display()))?;
    set_mode(&sec_path, 0o600)?;

    let config = BridgeConfig {
        android_listen_addr: "127.0.0.1:8443".to_string(),
        ios_listen_addr: "0.0.0.0:8444".to_string(),
        lan_ip,
        local_hostname,
        tls_pin_sha256: pin,
        cert_path,
        key_path,
        db_path,
    };
    let cfg_json =
        serde_json::to_string_pretty(&config).map_err(|e| format!("serialize config: {e}"))?;
    fs::write(&cfg_path, cfg_json)
        .map_err(|e| format!("failed to write {}: {e}", cfg_path.display()))?;
    set_mode(&cfg_path, 0o600)?;

    Ok(config)
}

pub fn load_from(dir: &Path) -> Result<(BridgeConfig, BridgeSecrets), String> {
    let cfg_path = config_file_path(dir);
    let sec_path = secrets_file_path(dir);
    let cfg_raw = fs::read_to_string(&cfg_path)
        .map_err(|e| format!("missing config {}: {e} (run `init` first)", cfg_path.display()))?;
    let sec_raw = fs::read_to_string(&sec_path)
        .map_err(|e| format!("missing secrets {}: {e} (run `init` first)", sec_path.display()))?;

    let config: BridgeConfig =
        serde_json::from_str(&cfg_raw).map_err(|e| format!("invalid config.json: {e}"))?;
    let secrets: BridgeSecrets =
        serde_json::from_str(&sec_raw).map_err(|e| format!("invalid secrets.json: {e}"))?;

    if secrets.android_token.trim().len() < 32 || secrets.ios_token.trim().len() < 32 {
        return Err("fail-closed: tokens in secrets.json must be at least 32 characters".to_string());
    }
    if !config.cert_path.exists() || !config.key_path.exists() {
        return Err("fail-closed: TLS cert.pem or key.pem missing".to_string());
    }

    Ok((config, secrets))
}
