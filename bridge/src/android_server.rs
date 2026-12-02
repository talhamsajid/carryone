use crate::auth::constant_time_token_eq;
use crate::db::now_ms;
use crate::protocol::{AndroidCommand, AndroidMessage, IosServerEvent};
use crate::state::{AppState, SmsSendResult};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tracing::{info, warn};

const MAX_LINE_BYTES: usize = 256 * 1024;
const AUTH_TIMEOUT: Duration = Duration::from_secs(10);
const IDLE_READ_TIMEOUT: Duration = Duration::from_secs(90);
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);

async fn read_line_bounded<R: AsyncBufReadExt + Unpin>(
    reader: &mut R,
    max_bytes: usize,
) -> Result<Option<String>, String> {
    let mut buf = Vec::new();
    loop {
        let available = reader
            .fill_buf()
            .await
            .map_err(|e| format!("read error: {e}"))?;
        if available.is_empty() {
            if buf.is_empty() {
                return Ok(None);
            }
            return String::from_utf8(buf)
                .map(Some)
                .map_err(|_| "invalid utf-8 frame".to_string());
        }
        if let Some(pos) = available.iter().position(|&b| b == b'\n') {
            if buf.len() + pos > max_bytes {
                return Err("frame exceeds max line limit".to_string());
            }
            buf.extend_from_slice(&available[..pos]);
            reader.consume(pos + 1);
            if buf.last() == Some(&b'\r') {
                buf.pop();
            }
            return String::from_utf8(buf)
                .map(Some)
                .map_err(|_| "invalid utf-8 frame".to_string());
        }
        if buf.len() + available.len() > max_bytes {
            return Err("frame exceeds max line limit".to_string());
        }
        let len = available.len();
        buf.extend_from_slice(available);
        reader.consume(len);
    }
}

async fn write_command<W: AsyncWriteExt + Unpin>(
    writer: &mut W,
    cmd: &AndroidCommand,
) -> Result<(), String> {
    let mut line = serde_json::to_string(cmd).map_err(|e| format!("serialize error: {e}"))?;
    line.push('\n');
    tokio::time::timeout(WRITE_TIMEOUT, writer.write_all(line.as_bytes()))
        .await
        .map_err(|_| "write timeout".to_string())?
        .map_err(|e| format!("write failed: {e}"))?;
    tokio::time::timeout(WRITE_TIMEOUT, writer.flush())
        .await
        .map_err(|_| "flush timeout".to_string())?
        .map_err(|e| format!("flush failed: {e}"))?;
    Ok(())
}

pub async fn serve(listener: TcpListener, state: Arc<AppState>) {
    loop {
        match listener.accept().await {
            Ok((stream, addr)) => {
                let state_clone = Arc::clone(&state);
                tokio::spawn(async move {
                    info!(peer = %addr, "android tcp connection accepted");
                    handle_client(stream, state_clone).await;
                });
            }
            Err(err) => {
                warn!(error = %err, "android tcp accept failed");
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
        }
    }
}

async fn handle_client(stream: TcpStream, state: Arc<AppState>) {
    let (read_half, mut write_half) = stream.into_split();
    let mut reader = BufReader::new(read_half);

    let first_line = match tokio::time::timeout(
        AUTH_TIMEOUT,
        read_line_bounded(&mut reader, MAX_LINE_BYTES),
    )
    .await
    {
        Ok(Ok(Some(line))) => line,
        Ok(Ok(None)) => return,
        Ok(Err(e)) => {
            warn!(error = %e, "android auth read error");
            return;
        }
        Err(_) => {
            warn!("android auth timeout");
            return;
        }
    };

    let auth_msg: AndroidMessage = match serde_json::from_str(&first_line) {
        Ok(m) => m,
        Err(_) => {
            let _ = write_command(
                &mut write_half,
                &AndroidCommand::AuthError {
                    message: "invalid auth frame".to_string(),
                },
            )
            .await;
            return;
        }
    };

    let provided_token = match auth_msg {
        AndroidMessage::Auth { token } => token,
        _ => {
            let _ = write_command(
                &mut write_half,
                &AndroidCommand::AuthError {
                    message: "first frame must be auth".to_string(),
                },
            )
            .await;
            return;
        }
    };

    if !constant_time_token_eq(&provided_token, &state.secrets.android_token) {
        warn!("android auth failed");
        let _ = write_command(
            &mut write_half,
            &AndroidCommand::AuthError {
                message: "unauthorized".to_string(),
            },
        )
        .await;
        return;
    }

    let (cmd_tx, mut cmd_rx) = mpsc::channel::<AndroidCommand>(64);
    let conn_id = state.register_android(cmd_tx.clone()).await;
    info!(conn_id, "android authenticated");

    if write_command(&mut write_half, &AndroidCommand::AuthOk)
        .await
        .is_err()
    {
        state.unregister_android(conn_id).await;
        return;
    }
    let _ = cmd_tx
        .send(AndroidCommand::SyncHistory {
            sms_limit: 100,
            call_limit: 50,
        })
        .await;

    let writer_handle = tokio::spawn(async move {
        let mut ping_interval = tokio::time::interval(Duration::from_secs(30));
        ping_interval.tick().await;
        loop {
            tokio::select! {
                _ = ping_interval.tick() => {
                    if write_command(&mut write_half, &AndroidCommand::Ping).await.is_err() {
                        break;
                    }
                }
                maybe_cmd = cmd_rx.recv() => {
                    match maybe_cmd {
                        Some(cmd) => {
                            if write_command(&mut write_half, &cmd).await.is_err() {
                                break;
                            }
                        }
                        None => break,
                    }
                }
            }
        }
    });

    loop {
        let next = tokio::time::timeout(
            IDLE_READ_TIMEOUT,
            read_line_bounded(&mut reader, MAX_LINE_BYTES),
        )
        .await;
        let line = match next {
            Ok(Ok(Some(line))) => line,
            Ok(Ok(None)) => break,
            Ok(Err(e)) => {
                warn!(conn_id, error = %e, "android read failed");
                break;
            }
            Err(_) => {
                warn!(conn_id, "android read idle timeout");
                break;
            }
        };
        if line.is_empty() {
            continue;
        }

        let parsed: AndroidMessage = match serde_json::from_str(&line) {
            Ok(msg) => msg,
            Err(err) => {
                warn!(conn_id, error = %err, "android sent invalid protocol frame");
                continue;
            }
        };

        dispatch_message(parsed, &state).await;
    }

    writer_handle.abort();
    state.unregister_android(conn_id).await;
    info!(conn_id, "android disconnected");
}

async fn dispatch_message(msg: AndroidMessage, state: &Arc<AppState>) {
    match msg {
        AndroidMessage::Auth { .. } => {}
        AndroidMessage::SimsUpdate { sims } => {
            if let Err(err) = state.db.upsert_sims(&sims) {
                warn!(error = %err, "failed to store sims");
                return;
            }
            info!(sim_count = sims.len(), "updated active sims");
            let _ = state.events_tx.send(IosServerEvent::SimsUpdate { sims });
        }
        AndroidMessage::SmsReceived { sms } => {
            if sms.body.chars().count() > 4000 {
                warn!("dropped oversized sms_received");
                return;
            }
            match state.db.upsert_message(&sms) {
                Ok((stored, inserted)) => {
                    info!(
                        sub_id = stored.sub_id,
                        carrier = %stored.carrier,
                        body_len = stored.body.len(),
                        has_otp = stored.otp_code.is_some(),
                        inserted,
                        "processed sms_received"
                    );
                    if inserted {
                        let _ = state
                            .events_tx
                            .send(IosServerEvent::SmsReceived { message: stored });
                    }
                }
                Err(err) => warn!(error = %err, "failed to store sms_received"),
            }
        }
        AndroidMessage::SmsHistoryBatch { messages, calls } => {
            let mut new_msgs = 0usize;
            for sms in &messages {
                if sms.body.chars().count() > 4000 {
                    continue;
                }
                if let Ok((_, inserted)) = state.db.upsert_message(sms) {
                    if inserted {
                        new_msgs += 1;
                    }
                }
            }
            for call in &calls {
                let _ = state.db.upsert_call(call);
            }
            info!(
                batch_messages = messages.len(),
                new_messages = new_msgs,
                batch_calls = calls.len(),
                "processed history batch"
            );
            let _ = state.events_tx.send(IosServerEvent::HistorySynced {
                message_count: messages.len(),
                call_count: calls.len(),
            });
        }
        AndroidMessage::SmsSendResult {
            request_id,
            ok,
            error,
        } => {
            info!(request_id = %request_id, ok, "received sms_send_result");
            state
                .complete_pending_sms(&request_id, SmsSendResult { ok, error })
                .await;
        }
        AndroidMessage::CallEvent { call } => match state.db.upsert_call(&call) {
            Ok(stored) => {
                info!(
                    sub_id = stored.sub_id,
                    carrier = %stored.carrier,
                    state = %stored.state,
                    duration_sec = stored.duration_sec,
                    "processed call_event"
                );
                let _ = state
                    .events_tx
                    .send(IosServerEvent::CallEvent { call: stored });
            }
            Err(err) => warn!(error = %err, "failed to store call_event"),
        },
        AndroidMessage::Heartbeat {
            battery_pct,
            charging,
        } => {
            state
                .update_heartbeat(battery_pct, charging, now_ms())
                .await;
        }
    }
}
