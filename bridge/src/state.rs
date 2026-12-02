use crate::config::BridgeSecrets;
use crate::db::Database;
use crate::protocol::{AndroidCommand, DeviceStatus, IosServerEvent};
use crate::ratelimit::RateLimiter;
use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{broadcast, mpsc, oneshot, Mutex, RwLock};

#[derive(Debug, Clone)]
pub struct SmsSendResult {
    pub ok: bool,
    pub error: Option<String>,
}

struct ActiveAndroidConn {
    conn_id: u64,
    tx: mpsc::Sender<AndroidCommand>,
}

pub struct AppState {
    pub db: Database,
    pub secrets: BridgeSecrets,
    pub events_tx: broadcast::Sender<IosServerEvent>,
    status: RwLock<DeviceStatus>,
    active_android: Mutex<Option<ActiveAndroidConn>>,
    next_conn_id: Mutex<u64>,
    pending_sms: Mutex<HashMap<String, oneshot::Sender<SmsSendResult>>>,
    pub general_limiter: RateLimiter,
    pub sms_send_limiter: RateLimiter,
}

impl AppState {
    pub fn new(db: Database, secrets: BridgeSecrets) -> Arc<Self> {
        let (events_tx, _) = broadcast::channel(256);
        Arc::new(Self {
            db,
            secrets,
            events_tx,
            status: RwLock::new(DeviceStatus::default()),
            active_android: Mutex::new(None),
            next_conn_id: Mutex::new(1),
            pending_sms: Mutex::new(HashMap::new()),
            general_limiter: RateLimiter::new(120, Duration::from_secs(60)),
            sms_send_limiter: RateLimiter::new(10, Duration::from_secs(60)),
        })
    }

    pub async fn register_android(&self, tx: mpsc::Sender<AndroidCommand>) -> u64 {
        let mut id_guard = self.next_conn_id.lock().await;
        let conn_id = *id_guard;
        *id_guard += 1;
        drop(id_guard);

        {
            let mut active = self.active_android.lock().await;
            *active = Some(ActiveAndroidConn { conn_id, tx });
        }
        {
            let mut status = self.status.write().await;
            status.android_connected = true;
            let snapshot = status.clone();
            drop(status);
            let _ = self.events_tx.send(IosServerEvent::Status { status: snapshot });
        }
        conn_id
    }

    pub async fn unregister_android(&self, conn_id: u64) {
        let removed = {
            let mut active = self.active_android.lock().await;
            if active.as_ref().is_some_and(|c| c.conn_id == conn_id) {
                *active = None;
                true
            } else {
                false
            }
        };
        if removed {
            let mut status = self.status.write().await;
            status.android_connected = false;
            let snapshot = status.clone();
            drop(status);
            let _ = self.events_tx.send(IosServerEvent::Status { status: snapshot });
        }
    }

    pub async fn is_android_connected(&self) -> bool {
        self.active_android.lock().await.is_some()
    }

    pub async fn send_to_android(&self, cmd: AndroidCommand) -> Result<(), &'static str> {
        let tx = {
            let active = self.active_android.lock().await;
            active.as_ref().map(|c| c.tx.clone())
        };
        match tx {
            Some(sender) => sender.send(cmd).await.map_err(|_| "android channel closed"),
            None => Err("android device is not connected"),
        }
    }

    pub async fn update_heartbeat(&self, battery_pct: Option<i32>, charging: Option<bool>, ts_ms: i64) {
        let snapshot = {
            let mut status = self.status.write().await;
            status.android_connected = true;
            status.last_heartbeat_ms = Some(ts_ms);
            if battery_pct.is_some() {
                status.battery_pct = battery_pct;
            }
            if charging.is_some() {
                status.charging = charging;
            }
            status.clone()
        };
        let _ = self.events_tx.send(IosServerEvent::Status { status: snapshot });
    }

    pub async fn current_status(&self) -> DeviceStatus {
        self.status.read().await.clone()
    }

    pub async fn register_pending_sms(&self, request_id: String) -> oneshot::Receiver<SmsSendResult> {
        let (tx, rx) = oneshot::channel();
        self.pending_sms.lock().await.insert(request_id, tx);
        rx
    }

    pub async fn remove_pending_sms(&self, request_id: &str) {
        self.pending_sms.lock().await.remove(request_id);
    }

    pub async fn complete_pending_sms(&self, request_id: &str, result: SmsSendResult) {
        if let Some(tx) = self.pending_sms.lock().await.remove(request_id) {
            let _ = tx.send(result);
        }
    }
}
