use crate::auth::{constant_time_token_eq, extract_bearer_token};
use crate::protocol::{
    normalize_and_validate_phone, validate_sms_body, AndroidCommand, CertExpiryRequest,
    IosServerEvent, SendSmsRequest, SmsRecord,
};
use crate::state::AppState;
use axum::extract::ws::{Message, WebSocket};
use axum::extract::{Query, Request, State, WebSocketUpgrade};
use axum::http::{header, HeaderMap, HeaderValue, StatusCode};
use axum::middleware::{self, Next};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::sync::broadcast;
use tracing::warn;
use uuid::Uuid;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MessagesQuery {
    pub limit: Option<u32>,
    pub sub_id: Option<i32>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CallsQuery {
    pub limit: Option<u32>,
}

fn json_error(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}

fn require_ios_auth(headers: &HeaderMap, state: &AppState) -> Result<(), Response> {
    let token = extract_bearer_token(headers)
        .ok_or_else(|| json_error(StatusCode::UNAUTHORIZED, "missing bearer token"))?;
    if !constant_time_token_eq(token, &state.secrets.ios_token) {
        return Err(json_error(StatusCode::UNAUTHORIZED, "unauthorized"));
    }
    if !state.general_limiter.check("ios") {
        return Err(json_error(StatusCode::TOO_MANY_REQUESTS, "rate limit exceeded"));
    }
    Ok(())
}

async fn security_headers(request: Request, next: Next) -> Response {
    let mut response = next.run(request).await;
    let headers = response.headers_mut();
    headers.insert(
        header::X_CONTENT_TYPE_OPTIONS,
        HeaderValue::from_static("nosniff"),
    );
    headers.insert(header::X_FRAME_OPTIONS, HeaderValue::from_static("DENY"));
    headers.insert(header::CACHE_CONTROL, HeaderValue::from_static("no-store"));
    headers.insert(
        header::REFERRER_POLICY,
        HeaderValue::from_static("no-referrer"),
    );
    response
}

async fn health() -> impl IntoResponse {
    Json(json!({ "ok": true }))
}

async fn get_status(headers: HeaderMap, State(state): State<Arc<AppState>>) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    let status = state.current_status().await;
    let sims = match state.db.list_sims() {
        Ok(s) => s,
        Err(err) => {
            warn!(error = %err, "failed to query sims");
            return json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error");
        }
    };
    let cert_expiry = state
        .db
        .get_meta("ios_cert_expires_at_ms")
        .ok()
        .flatten()
        .and_then(|v| v.parse::<i64>().ok());
    Json(json!({
        "status": status,
        "sims": sims,
        "ios_cert_expires_at_ms": cert_expiry,
    }))
    .into_response()
}

async fn get_messages(
    headers: HeaderMap,
    Query(query): Query<MessagesQuery>,
    State(state): State<Arc<AppState>>,
) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    let limit = query.limit.unwrap_or(100).clamp(1, 500);
    match state.db.list_messages(limit, query.sub_id) {
        Ok(messages) => Json(json!({ "messages": messages })).into_response(),
        Err(err) => {
            warn!(error = %err, "failed to list messages");
            json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error")
        }
    }
}

async fn get_calls(
    headers: HeaderMap,
    Query(query): Query<CallsQuery>,
    State(state): State<Arc<AppState>>,
) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    let limit = query.limit.unwrap_or(50).clamp(1, 200);
    match state.db.list_calls(limit) {
        Ok(calls) => Json(json!({ "calls": calls })).into_response(),
        Err(err) => {
            warn!(error = %err, "failed to list calls");
            json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error")
        }
    }
}

async fn post_sms_send(
    headers: HeaderMap,
    State(state): State<Arc<AppState>>,
    Json(req): Json<SendSmsRequest>,
) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    if !state.sms_send_limiter.check("ios_sms_send") {
        return json_error(StatusCode::TOO_MANY_REQUESTS, "sms send rate limit exceeded");
    }
    let to = match normalize_and_validate_phone(&req.to) {
        Ok(num) => num,
        Err(msg) => return json_error(StatusCode::BAD_REQUEST, msg),
    };
    if let Err(msg) = validate_sms_body(&req.body) {
        return json_error(StatusCode::BAD_REQUEST, msg);
    }

    let sims = match state.db.list_sims() {
        Ok(s) => s,
        Err(err) => {
            warn!(error = %err, "failed to read sims");
            return json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error");
        }
    };
    let chosen_sim = match sims.into_iter().find(|s| s.sub_id == req.sub_id) {
        Some(sim) => sim,
        None => {
            return json_error(StatusCode::BAD_REQUEST, "unknown or inactive sub_id");
        }
    };

    if !state.is_android_connected().await {
        return json_error(StatusCode::SERVICE_UNAVAILABLE, "android gateway offline");
    }

    let request_id = Uuid::new_v4().to_string();
    let rx = state.register_pending_sms(request_id.clone()).await;

    let cmd = AndroidCommand::SendSms {
        request_id: request_id.clone(),
        sub_id: chosen_sim.sub_id,
        to: to.clone(),
        body: req.body.clone(),
    };
    if let Err(msg) = state.send_to_android(cmd).await {
        state.remove_pending_sms(&request_id).await;
        return json_error(StatusCode::SERVICE_UNAVAILABLE, msg);
    }

    match tokio::time::timeout(Duration::from_secs(15), rx).await {
        Ok(Ok(res)) if res.ok => {
            let now_ms = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0);
            let record = SmsRecord {
                android_id: None,
                sub_id: chosen_sim.sub_id,
                slot_index: chosen_sim.slot_index,
                carrier: chosen_sim.carrier,
                address: to,
                contact_name: None,
                body: req.body,
                otp_code: None,
                timestamp_ms: now_ms,
                direction: "outgoing".to_string(),
            };
            match state.db.upsert_message(&record) {
                Ok((stored, _)) => {
                    let _ = state.events_tx.send(IosServerEvent::SmsSent {
                        message: stored.clone(),
                    });
                    Json(json!({ "ok": true, "message": stored })).into_response()
                }
                Err(err) => {
                    warn!(error = %err, "failed to store outgoing sms");
                    json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error")
                }
            }
        }
        Ok(Ok(res)) => json_error(
            StatusCode::BAD_GATEWAY,
            res.error.as_deref().unwrap_or("android failed to send sms"),
        ),
        Ok(Err(_)) => json_error(StatusCode::BAD_GATEWAY, "sms send waiter cancelled"),
        Err(_) => {
            state.remove_pending_sms(&request_id).await;
            json_error(StatusCode::GATEWAY_TIMEOUT, "android sms confirmation timed out")
        }
    }
}

async fn post_sync(headers: HeaderMap, State(state): State<Arc<AppState>>) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    match state
        .send_to_android(AndroidCommand::SyncHistory {
            sms_limit: 100,
            call_limit: 50,
        })
        .await
    {
        Ok(()) => (StatusCode::ACCEPTED, Json(json!({ "queued": true }))).into_response(),
        Err(msg) => json_error(StatusCode::SERVICE_UNAVAILABLE, msg),
    }
}

async fn post_cert_expiry(
    headers: HeaderMap,
    State(state): State<Arc<AppState>>,
    Json(req): Json<CertExpiryRequest>,
) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    if req.expires_at_ms <= 0 {
        return json_error(StatusCode::BAD_REQUEST, "expires_at_ms must be positive");
    }
    if let Err(err) = state
        .db
        .set_meta("ios_cert_expires_at_ms", &req.expires_at_ms.to_string())
    {
        warn!(error = %err, "failed to store cert expiry");
        return json_error(StatusCode::INTERNAL_SERVER_ERROR, "database error");
    }
    Json(json!({ "ok": true })).into_response()
}

async fn ws_handler(
    headers: HeaderMap,
    ws: WebSocketUpgrade,
    State(state): State<Arc<AppState>>,
) -> Response {
    if let Err(resp) = require_ios_auth(&headers, &state) {
        return resp;
    }
    ws.on_upgrade(move |socket| handle_ws(socket, state))
}

async fn handle_ws(mut socket: WebSocket, state: Arc<AppState>) {
    let mut rx = state.events_tx.subscribe();
    let status = state.current_status().await;
    let sims = state.db.list_sims().unwrap_or_default();
    let messages = state.db.list_messages(100, None).unwrap_or_default();
    let calls = state.db.list_calls(50).unwrap_or_default();
    let cert_expiry = state
        .db
        .get_meta("ios_cert_expires_at_ms")
        .ok()
        .flatten()
        .and_then(|v| v.parse::<i64>().ok());

    let snapshot = IosServerEvent::Snapshot {
        status,
        sims,
        messages,
        calls,
        ios_cert_expires_at_ms: cert_expiry,
    };
    if let Ok(payload) = serde_json::to_string(&snapshot) {
        if socket.send(Message::Text(payload.into())).await.is_err() {
            return;
        }
    }

    let mut ping_interval = tokio::time::interval(Duration::from_secs(30));
    ping_interval.tick().await;

    loop {
        tokio::select! {
            _ = ping_interval.tick() => {
                if socket.send(Message::Ping(vec![1].into())).await.is_err() {
                    break;
                }
            }
            incoming = socket.recv() => {
                match incoming {
                    Some(Ok(Message::Close(_))) | None => break,
                    Some(Ok(Message::Pong(_))) => {}
                    Some(Ok(Message::Ping(v))) => {
                        if socket.send(Message::Pong(v)).await.is_err() {
                            break;
                        }
                    }
                    Some(Ok(_)) => {}
                    Some(Err(_)) => break,
                }
            }
            evt = rx.recv() => {
                match evt {
                    Ok(event) => {
                        if let Ok(payload) = serde_json::to_string(&event) {
                            if socket.send(Message::Text(payload.into())).await.is_err() {
                                break;
                            }
                        }
                    }
                    Err(broadcast::error::RecvError::Lagged(_)) => continue,
                    Err(broadcast::error::RecvError::Closed) => break,
                }
            }
        }
    }
}

pub fn build_router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/health", get(health))
        .route("/api/v1/status", get(get_status))
        .route("/api/v1/messages", get(get_messages))
        .route("/api/v1/calls", get(get_calls))
        .route("/api/v1/sms/send", post(post_sms_send))
        .route("/api/v1/sync", post(post_sync))
        .route("/api/v1/ios/cert-expiry", post(post_cert_expiry))
        .route("/ws", get(ws_handler))
        .layer(middleware::from_fn(security_headers))
        .with_state(state)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::android_server;
    use crate::config::BridgeSecrets;
    use crate::db::Database;
    use axum::body::Body;
    use http_body_util::BodyExt;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
    use tokio::net::{TcpListener, TcpStream};
    use tower::ServiceExt;

    #[tokio::test]
    async fn end_to_end_android_ingest_and_ios_api() {
        let db = Database::open_in_memory().unwrap();
        let secrets = BridgeSecrets {
            android_token: "android_test_token_0123456789abcdef0123456789".to_string(),
            ios_token: "ios_test_token_0123456789abcdef0123456789abcdef".to_string(),
        };
        let state = AppState::new(db, secrets.clone());
        let app = build_router(Arc::clone(&state));

        let unauth_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/status")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(unauth_resp.status(), StatusCode::UNAUTHORIZED);

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server_state = Arc::clone(&state);
        tokio::spawn(async move {
            android_server::serve(listener, server_state).await;
        });

        let client = TcpStream::connect(addr).await.unwrap();
        let (read_half, mut write_half) = client.into_split();
        let mut reader = BufReader::new(read_half);

        let auth_line = serde_json::to_string(&json!({
            "type": "auth",
            "token": secrets.android_token
        }))
        .unwrap();
        write_half
            .write_all(format!("{auth_line}\n").as_bytes())
            .await
            .unwrap();

        let mut line = String::new();
        reader.read_line(&mut line).await.unwrap();
        assert!(line.contains("auth_ok"));
        line.clear();
        reader.read_line(&mut line).await.unwrap();
        assert!(line.contains("sync_history"));

        let frames = [
            json!({
                "type": "sims_update",
                "sims": [
                    { "sub_id": 1, "slot_index": 0, "carrier": "CarrierA", "display_name": "CarrierA" },
                    { "sub_id": 9, "slot_index": 1, "carrier": "CarrierB", "display_name": "CarrierB" }
                ]
            }),
            json!({
                "type": "sms_received",
                "sms": {
                    "android_id": null,
                    "sub_id": 9,
                    "slot_index": 1,
                    "carrier": "CarrierB",
                    "address": "8558",
                    "contact_name": null,
                    "body": "Verification code 918273",
                    "otp_code": "918273",
                    "timestamp_ms": 1700000100000_i64,
                    "direction": "incoming"
                }
            }),
            json!({
                "type": "call_event",
                "call": {
                    "call_id": "phone:1",
                    "sub_id": 1,
                    "slot_index": 0,
                    "carrier": "CarrierA",
                    "number": "+15550134000",
                    "contact_name": "Test Contact",
                    "state": "ringing",
                    "timestamp_ms": 1700000200000_i64,
                    "duration_sec": 0
                }
            }),
        ];
        for frame in frames {
            write_half
                .write_all(format!("{frame}\n").as_bytes())
                .await
                .unwrap();
        }
        write_half.flush().await.unwrap();
        tokio::time::sleep(Duration::from_millis(50)).await;

        let auth_header = format!("Bearer {}", secrets.ios_token);

        let status_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/status")
                    .header(header::AUTHORIZATION, &auth_header)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(status_resp.status(), StatusCode::OK);
        let status_bytes = status_resp.into_body().collect().await.unwrap().to_bytes();
        let status_json: serde_json::Value = serde_json::from_slice(&status_bytes).unwrap();
        assert_eq!(status_json["status"]["android_connected"], true);
        assert_eq!(status_json["sims"].as_array().unwrap().len(), 2);

        let msgs_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/messages?limit=10&sub_id=9")
                    .header(header::AUTHORIZATION, &auth_header)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(msgs_resp.status(), StatusCode::OK);
        let msgs_bytes = msgs_resp.into_body().collect().await.unwrap().to_bytes();
        let msgs_json: serde_json::Value = serde_json::from_slice(&msgs_bytes).unwrap();
        assert_eq!(msgs_json["messages"][0]["carrier"], "CarrierB");
        assert_eq!(msgs_json["messages"][0]["otp_code"], "918273");

        let calls_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri("/api/v1/calls?limit=10")
                    .header(header::AUTHORIZATION, &auth_header)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(calls_resp.status(), StatusCode::OK);
        let calls_bytes = calls_resp.into_body().collect().await.unwrap().to_bytes();
        let calls_json: serde_json::Value = serde_json::from_slice(&calls_bytes).unwrap();
        assert_eq!(calls_json["calls"][0]["carrier"], "CarrierA");
        assert_eq!(calls_json["calls"][0]["state"], "ringing");

        let responder = tokio::spawn(async move {
            let mut cmd_line = String::new();
            reader.read_line(&mut cmd_line).await.unwrap();
            let cmd_val: serde_json::Value = serde_json::from_str(&cmd_line).unwrap();
            assert_eq!(cmd_val["type"], "send_sms");
            assert_eq!(cmd_val["sub_id"], 1);
            let req_id = cmd_val["request_id"].as_str().unwrap().to_string();
            let result = json!({
                "type": "sms_send_result",
                "request_id": req_id,
                "ok": true,
                "error": null
            });
            write_half
                .write_all(format!("{result}\n").as_bytes())
                .await
                .unwrap();
            write_half.flush().await.unwrap();
        });

        let send_resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method("POST")
                    .uri("/api/v1/sms/send")
                    .header(header::AUTHORIZATION, &auth_header)
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(
                        r#"{"sub_id":1,"to":"+15550134000","body":"Hello from test"}"#,
                    ))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(send_resp.status(), StatusCode::OK);
        responder.await.unwrap();

        let all_msgs_resp = app
            .oneshot(
                Request::builder()
                    .uri("/api/v1/messages?limit=10")
                    .header(header::AUTHORIZATION, &auth_header)
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        let all_msgs_bytes = all_msgs_resp.into_body().collect().await.unwrap().to_bytes();
        let all_msgs_json: serde_json::Value = serde_json::from_slice(&all_msgs_bytes).unwrap();
        assert_eq!(all_msgs_json["messages"].as_array().unwrap().len(), 2);
        assert_eq!(all_msgs_json["messages"][0]["direction"], "outgoing");
    }
}
