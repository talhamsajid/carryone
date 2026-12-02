mod adb_watchdog;
mod android_server;
mod auth;
mod config;
mod db;
mod ios_server;
mod protocol;
mod ratelimit;
mod state;

use axum_server::tls_rustls::RustlsConfig;
use db::Database;
use state::AppState;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::net::TcpListener;
use tracing::{error, info};

fn print_usage() {
    println!(
        "Usage: android-ios-sync-bridge <init [--force] | run [--no-watchdog] | print-pin>"
    );
}

#[tokio::main]
async fn main() {
    let _ = rustls::crypto::ring::default_provider().install_default();
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "android_ios_sync_bridge=info".into()),
        )
        .init();

    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 {
        print_usage();
        std::process::exit(2);
    }

    match args[1].as_str() {
        "init" => {
            let force = args.iter().skip(2).any(|a| a == "--force");
            let dir = match config::base_dir() {
                Ok(d) => d,
                Err(e) => {
                    eprintln!("Error: {e}");
                    std::process::exit(1);
                }
            };
            match config::init_at(&dir, force) {
                Ok(cfg) => {
                    println!("Initialized AndroidiOSSync bridge config at {}", dir.display());
                    println!("  android_listen_addr: {}", cfg.android_listen_addr);
                    println!("  ios_listen_addr:     {}", cfg.ios_listen_addr);
                    println!("  lan_ip:              {}", cfg.lan_ip.as_deref().unwrap_or("none"));
                    println!(
                        "  local_hostname:      {}",
                        cfg.local_hostname.as_deref().unwrap_or("none")
                    );
                    println!("  tls_pin_sha256:      {}", cfg.tls_pin_sha256);
                }
                Err(e) => {
                    eprintln!("Error: {e}");
                    std::process::exit(1);
                }
            }
        }
        "print-pin" => {
            let dir = match config::base_dir() {
                Ok(d) => d,
                Err(e) => {
                    eprintln!("Error: {e}");
                    std::process::exit(1);
                }
            };
            match config::load_from(&dir) {
                Ok((cfg, _)) => {
                    let host = cfg
                        .lan_ip
                        .as_deref()
                        .or(cfg.local_hostname.as_deref())
                        .unwrap_or("127.0.0.1");
                    println!("endpoint:       https://{host}:8444");
                    println!("tls_pin_sha256: {}", cfg.tls_pin_sha256);
                }
                Err(e) => {
                    eprintln!("Error: {e}");
                    std::process::exit(1);
                }
            }
        }
        "run" => {
            let no_watchdog = args.iter().skip(2).any(|a| a == "--no-watchdog");
            if let Err(e) = run_bridge(no_watchdog).await {
                error!(error = %e, "bridge exited with error");
                std::process::exit(1);
            }
        }
        "-h" | "--help" => print_usage(),
        other => {
            eprintln!("Unknown subcommand: {other}");
            print_usage();
            std::process::exit(2);
        }
    }
}

async fn run_bridge(no_watchdog: bool) -> Result<(), String> {
    let dir = config::base_dir()?;
    let (cfg, secrets) = config::load_from(&dir)?;
    let db = Database::open(&cfg.db_path).map_err(|e| format!("failed to open sqlite db: {e}"))?;
    let state = AppState::new(db, secrets);

    let android_addr: SocketAddr = cfg
        .android_listen_addr
        .parse()
        .map_err(|e| format!("invalid android_listen_addr: {e}"))?;
    let ios_addr: SocketAddr = cfg
        .ios_listen_addr
        .parse()
        .map_err(|e| format!("invalid ios_listen_addr: {e}"))?;

    let android_listener = TcpListener::bind(android_addr)
        .await
        .map_err(|e| format!("failed to bind android listener {android_addr}: {e}"))?;
    info!(addr = %android_addr, "android USB NDJSON listener ready");

    let android_state = Arc::clone(&state);
    tokio::spawn(async move {
        android_server::serve(android_listener, android_state).await;
    });

    if !no_watchdog {
        let wd_state = Arc::clone(&state);
        let android_port = android_addr.port();
        tokio::spawn(async move {
            adb_watchdog::run_watchdog(wd_state, android_port).await;
        });
    }

    let tls_config = RustlsConfig::from_pem_file(&cfg.cert_path, &cfg.key_path)
        .await
        .map_err(|e| format!("failed to load TLS cert/key: {e}"))?;
    let router = ios_server::build_router(Arc::clone(&state));
    let handle = axum_server::Handle::new();
    let shutdown_handle = handle.clone();

    tokio::spawn(async move {
        wait_for_shutdown_signal().await;
        info!("shutdown signal received");
        shutdown_handle.graceful_shutdown(Some(Duration::from_secs(3)));
    });

    info!(addr = %ios_addr, pin = %cfg.tls_pin_sha256, "iOS HTTPS/WSS server listening");
    axum_server::bind_rustls(ios_addr, tls_config)
        .handle(handle)
        .serve(router.into_make_service())
        .await
        .map_err(|e| format!("ios server failed: {e}"))
}

async fn wait_for_shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sig.recv().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}
