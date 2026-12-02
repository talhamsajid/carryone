use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::OnceLock;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SimInfo {
    pub sub_id: i32,
    pub slot_index: i32,
    pub carrier: String,
    pub display_name: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct SmsRecord {
    pub android_id: Option<i64>,
    pub sub_id: i32,
    pub slot_index: i32,
    pub carrier: String,
    pub address: String,
    pub contact_name: Option<String>,
    pub body: String,
    pub otp_code: Option<String>,
    pub timestamp_ms: i64,
    pub direction: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct StoredMessage {
    pub id: i64,
    pub android_id: Option<i64>,
    pub sub_id: i32,
    pub slot_index: i32,
    pub carrier: String,
    pub address: String,
    pub contact_name: Option<String>,
    pub body: String,
    pub otp_code: Option<String>,
    pub timestamp_ms: i64,
    pub direction: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct CallRecord {
    pub call_id: String,
    pub sub_id: i32,
    pub slot_index: i32,
    pub carrier: String,
    pub number: String,
    pub contact_name: Option<String>,
    pub state: String,
    pub timestamp_ms: i64,
    pub duration_sec: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct StoredCall {
    pub id: i64,
    pub call_id: String,
    pub sub_id: i32,
    pub slot_index: i32,
    pub carrier: String,
    pub number: String,
    pub contact_name: Option<String>,
    pub state: String,
    pub timestamp_ms: i64,
    pub duration_sec: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct DeviceStatus {
    pub android_connected: bool,
    pub last_heartbeat_ms: Option<i64>,
    pub battery_pct: Option<i32>,
    pub charging: Option<bool>,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum AndroidMessage {
    Auth {
        token: String,
    },
    SimsUpdate {
        sims: Vec<SimInfo>,
    },
    SmsReceived {
        sms: SmsRecord,
    },
    SmsHistoryBatch {
        messages: Vec<SmsRecord>,
        calls: Vec<CallRecord>,
    },
    SmsSendResult {
        request_id: String,
        ok: bool,
        error: Option<String>,
    },
    CallEvent {
        call: CallRecord,
    },
    Heartbeat {
        battery_pct: Option<i32>,
        charging: Option<bool>,
    },
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum AndroidCommand {
    AuthOk,
    AuthError {
        message: String,
    },
    SyncHistory {
        sms_limit: u32,
        call_limit: u32,
    },
    SendSms {
        request_id: String,
        sub_id: i32,
        to: String,
        body: String,
    },
    Ping,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SendSmsRequest {
    pub sub_id: i32,
    pub to: String,
    pub body: String,
}

#[derive(Debug, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CertExpiryRequest {
    pub expires_at_ms: i64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum IosServerEvent {
    Snapshot {
        status: DeviceStatus,
        sims: Vec<SimInfo>,
        messages: Vec<StoredMessage>,
        calls: Vec<StoredCall>,
        ios_cert_expires_at_ms: Option<i64>,
    },
    Status {
        status: DeviceStatus,
    },
    SimsUpdate {
        sims: Vec<SimInfo>,
    },
    SmsReceived {
        message: StoredMessage,
    },
    SmsSent {
        message: StoredMessage,
    },
    CallEvent {
        call: StoredCall,
    },
    HistorySynced {
        message_count: usize,
        call_count: usize,
    },
}

pub fn normalize_and_validate_phone(raw: &str) -> Result<String, &'static str> {
    static PHONE_RE: OnceLock<Regex> = OnceLock::new();
    let re = PHONE_RE.get_or_init(|| Regex::new(r"^\+?[0-9]{3,20}$").unwrap());
    let cleaned: String = raw
        .trim()
        .chars()
        .filter(|c| !matches!(c, ' ' | '-' | '(' | ')'))
        .collect();
    if re.is_match(&cleaned) {
        Ok(cleaned)
    } else {
        Err("invalid phone number format")
    }
}

pub fn validate_sms_body(body: &str) -> Result<(), &'static str> {
    let trimmed = body.trim();
    if trimmed.is_empty() {
        return Err("sms body must not be empty");
    }
    if body.chars().count() > 1600 {
        return Err("sms body exceeds 1600 characters");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reject_unknown_fields_in_requests_and_messages() {
        let req_bad = r#"{"sub_id":1,"to":"+923001234567","body":"hi","extra":1}"#;
        assert!(serde_json::from_str::<SendSmsRequest>(req_bad).is_err());

        let msg_bad = r#"{"type":"heartbeat","battery_pct":80,"charging":true,"unknown":1}"#;
        assert!(serde_json::from_str::<AndroidMessage>(msg_bad).is_err());
    }

    #[test]
    fn phone_and_body_validation() {
        assert_eq!(
            normalize_and_validate_phone(" +92 (300) 123-4567 "),
            Ok("+923001234567".to_string())
        );
        assert_eq!(
            normalize_and_validate_phone("8558"),
            Ok("8558".to_string())
        );
        assert!(normalize_and_validate_phone("12").is_err());
        assert!(normalize_and_validate_phone("abc1234").is_err());
        assert!(validate_sms_body("   ").is_err());
        assert!(validate_sms_body(&"a".repeat(1601)).is_err());
        assert!(validate_sms_body("hello").is_ok());
    }
}
