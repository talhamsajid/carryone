use crate::state::AppState;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;
use tokio::process::Command;
use tracing::{info, warn};

const ADB_TIMEOUT: Duration = Duration::from_secs(5);
const WATCHDOG_INTERVAL: Duration = Duration::from_secs(15);

fn adb_bin() -> &'static str {
    let homebrew = "/opt/homebrew/bin/adb";
    if Path::new(homebrew).exists() {
        homebrew
    } else {
        "adb"
    }
}

async fn run_adb(args: &[&str]) -> Result<(bool, String), String> {
    let fut = Command::new(adb_bin()).args(args).output();
    let output = tokio::time::timeout(ADB_TIMEOUT, fut)
        .await
        .map_err(|_| format!("adb {:?} timed out", args))?
        .map_err(|e| format!("adb {:?} spawn failed: {e}", args))?;
    let stdout = String::from_utf8_lossy(&output.stdout).to_string();
    let stderr = String::from_utf8_lossy(&output.stderr).to_string();
    if output.status.success() {
        Ok((true, stdout))
    } else {
        Ok((false, format!("{stdout} {stderr}").trim().to_string()))
    }
}

fn has_authorized_device(adb_devices_output: &str) -> bool {
    adb_devices_output.lines().skip(1).any(|line| {
        let mut parts = line.split_whitespace();
        let _serial = parts.next();
        matches!(parts.next(), Some("device"))
    })
}

pub async fn run_watchdog(state: Arc<AppState>, android_port: u16) {
    tokio::time::sleep(Duration::from_secs(1)).await;
    let mut ticker = tokio::time::interval(WATCHDOG_INTERVAL);
    let mut missing_logged = false;
    let port_spec = format!("tcp:{android_port}");

    loop {
        ticker.tick().await;
        let devices_res = run_adb(&["devices"]).await;
        let connected = match devices_res {
            Ok((true, ref out)) => has_authorized_device(out),
            Ok((false, ref msg)) => {
                warn!(error = %msg, "adb devices failed");
                false
            }
            Err(ref e) => {
                warn!(error = %e, "adb devices error");
                false
            }
        };

        if !connected {
            if !missing_logged {
                warn!("no authorized Android device found over USB");
                missing_logged = true;
            }
            continue;
        }
        missing_logged = false;

        match run_adb(&["reverse", &port_spec, &port_spec]).await {
            Ok((true, _)) => {}
            Ok((false, msg)) => warn!(error = %msg, "adb reverse failed"),
            Err(e) => warn!(error = %e, "adb reverse error"),
        }

        if !state.is_android_connected().await {
            info!("android TCP client disconnected; launching MainActivity to start SyncForegroundService");
            match run_adb(&[
                "shell",
                "am",
                "start",
                "-n",
                "app.carryone/.MainActivity",
            ])
            .await
            {
                Ok((true, _)) => {}
                Ok((false, msg)) => warn!(error = %msg, "failed to launch android companion"),
                Err(e) => warn!(error = %e, "am start error"),
            }
        }
    }
}
