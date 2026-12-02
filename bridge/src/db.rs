use crate::protocol::{CallRecord, SimInfo, SmsRecord, StoredCall, StoredMessage};
use rusqlite::{params, Connection, OptionalExtension};
use sha2::{Digest, Sha256};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone)]
pub struct Database {
    conn: Arc<Mutex<Connection>>,
}

pub fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn sms_dedup_key(msg: &SmsRecord) -> String {
    if let Some(aid) = msg.android_id {
        return format!("aid:{aid}");
    }
    let bucket = msg.timestamp_ms / 10_000;
    let mut hasher = Sha256::new();
    hasher.update(msg.direction.as_bytes());
    hasher.update(b"|");
    hasher.update(msg.sub_id.to_string().as_bytes());
    hasher.update(b"|");
    hasher.update(msg.address.trim().as_bytes());
    hasher.update(b"|");
    hasher.update(bucket.to_string().as_bytes());
    hasher.update(b"|");
    hasher.update(msg.body.as_bytes());
    format!("hash:{}", hex::encode(hasher.finalize()))
}

impl Database {
    pub fn open(path: &Path) -> rusqlite::Result<Self> {
        let conn = Connection::open(path)?;
        Self::init_conn(conn)
    }

    #[cfg(test)]
    pub fn open_in_memory() -> rusqlite::Result<Self> {
        let conn = Connection::open_in_memory()?;
        Self::init_conn(conn)
    }

    fn init_conn(conn: Connection) -> rusqlite::Result<Self> {
        conn.execute_batch(
            "
            PRAGMA journal_mode = WAL;
            PRAGMA busy_timeout = 5000;
            PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS sims (
                sub_id INTEGER PRIMARY KEY,
                slot_index INTEGER NOT NULL,
                carrier TEXT NOT NULL,
                display_name TEXT NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS messages (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                dedup_key TEXT NOT NULL UNIQUE,
                android_id INTEGER,
                sub_id INTEGER NOT NULL,
                slot_index INTEGER NOT NULL,
                carrier TEXT NOT NULL,
                address TEXT NOT NULL,
                contact_name TEXT,
                body TEXT NOT NULL,
                otp_code TEXT,
                timestamp_ms INTEGER NOT NULL,
                direction TEXT NOT NULL,
                created_at_ms INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_messages_ts ON messages(timestamp_ms DESC, id DESC);
            CREATE INDEX IF NOT EXISTS idx_messages_sub_ts ON messages(sub_id, timestamp_ms DESC, id DESC);

            CREATE TABLE IF NOT EXISTS calls (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                call_key TEXT NOT NULL UNIQUE,
                call_id TEXT NOT NULL,
                sub_id INTEGER NOT NULL,
                slot_index INTEGER NOT NULL,
                carrier TEXT NOT NULL,
                number TEXT NOT NULL,
                contact_name TEXT,
                state TEXT NOT NULL,
                timestamp_ms INTEGER NOT NULL,
                duration_sec INTEGER NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_calls_ts ON calls(timestamp_ms DESC, id DESC);

            CREATE TABLE IF NOT EXISTS ios_meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL,
                updated_at_ms INTEGER NOT NULL
            );
            ",
        )?;
        Ok(Self {
            conn: Arc::new(Mutex::new(conn)),
        })
    }

    pub fn upsert_sims(&self, sims: &[SimInfo]) -> rusqlite::Result<()> {
        let mut guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let tx = guard.transaction()?;
        let ts = now_ms();
        tx.execute("DELETE FROM sims", [])?;
        for sim in sims {
            tx.execute(
                "INSERT INTO sims (sub_id, slot_index, carrier, display_name, updated_at_ms)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![sim.sub_id, sim.slot_index, sim.carrier, sim.display_name, ts],
            )?;
        }
        tx.commit()
    }

    pub fn list_sims(&self) -> rusqlite::Result<Vec<SimInfo>> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let mut stmt = guard.prepare(
            "SELECT sub_id, slot_index, carrier, display_name FROM sims ORDER BY slot_index ASC, sub_id ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok(SimInfo {
                sub_id: row.get(0)?,
                slot_index: row.get(1)?,
                carrier: row.get(2)?,
                display_name: row.get(3)?,
            })
        })?;
        rows.collect()
    }

    pub fn upsert_message(&self, msg: &SmsRecord) -> rusqlite::Result<(StoredMessage, bool)> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let address = msg.address.trim();
        let key = sms_dedup_key(msg);

        if let Some(aid) = msg.android_id {
            if let Some(existing_id) = guard
                .query_row(
                    "SELECT id FROM messages WHERE android_id = ?1 LIMIT 1",
                    params![aid],
                    |r| r.get::<_, i64>(0),
                )
                .optional()?
            {
                guard.execute(
                    "UPDATE messages SET sub_id = ?1, slot_index = ?2, carrier = ?3,
                     contact_name = COALESCE(?4, contact_name), otp_code = COALESCE(?5, otp_code)
                     WHERE id = ?6",
                    params![
                        msg.sub_id,
                        msg.slot_index,
                        msg.carrier,
                        msg.contact_name,
                        msg.otp_code,
                        existing_id
                    ],
                )?;
                let stored = Self::fetch_message_by_id(&guard, existing_id)?;
                return Ok((stored, false));
            }

            if let Some(fuzzy_id) = guard
                .query_row(
                    "SELECT id FROM messages
                     WHERE android_id IS NULL AND direction = ?1 AND address = ?2 AND body = ?3
                       AND ABS(timestamp_ms - ?4) <= 10000
                     ORDER BY id DESC LIMIT 1",
                    params![msg.direction, address, msg.body, msg.timestamp_ms],
                    |r| r.get::<_, i64>(0),
                )
                .optional()?
            {
                guard.execute(
                    "UPDATE messages SET android_id = ?1, dedup_key = ?2, sub_id = ?3,
                     slot_index = ?4, carrier = ?5, contact_name = COALESCE(?6, contact_name),
                     otp_code = COALESCE(?7, otp_code)
                     WHERE id = ?8",
                    params![
                        aid,
                        key,
                        msg.sub_id,
                        msg.slot_index,
                        msg.carrier,
                        msg.contact_name,
                        msg.otp_code,
                        fuzzy_id
                    ],
                )?;
                let stored = Self::fetch_message_by_id(&guard, fuzzy_id)?;
                return Ok((stored, false));
            }
        } else {
            if let Some(existing_id) = guard
                .query_row(
                    "SELECT id FROM messages
                     WHERE direction = ?1 AND address = ?2 AND body = ?3
                       AND ABS(timestamp_ms - ?4) <= 10000
                     ORDER BY id DESC LIMIT 1",
                    params![msg.direction, address, msg.body, msg.timestamp_ms],
                    |r| r.get::<_, i64>(0),
                )
                .optional()?
            {
                let stored = Self::fetch_message_by_id(&guard, existing_id)?;
                return Ok((stored, false));
            }
        }

        let created = now_ms();
        guard.execute(
            "INSERT INTO messages (
                dedup_key, android_id, sub_id, slot_index, carrier, address,
                contact_name, body, otp_code, timestamp_ms, direction, created_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
             ON CONFLICT(dedup_key) DO UPDATE SET
                contact_name = COALESCE(excluded.contact_name, messages.contact_name),
                otp_code = COALESCE(excluded.otp_code, messages.otp_code)",
            params![
                key,
                msg.android_id,
                msg.sub_id,
                msg.slot_index,
                msg.carrier,
                address,
                msg.contact_name,
                msg.body,
                msg.otp_code,
                msg.timestamp_ms,
                msg.direction,
                created
            ],
        )?;
        let stored = guard.query_row(
            "SELECT id, android_id, sub_id, slot_index, carrier, address, contact_name, body, otp_code, timestamp_ms, direction
             FROM messages WHERE dedup_key = ?1",
            params![key],
            Self::row_to_message,
        )?;
        Ok((stored, true))
    }

    fn fetch_message_by_id(conn: &Connection, id: i64) -> rusqlite::Result<StoredMessage> {
        conn.query_row(
            "SELECT id, android_id, sub_id, slot_index, carrier, address, contact_name, body, otp_code, timestamp_ms, direction
             FROM messages WHERE id = ?1",
            params![id],
            Self::row_to_message,
        )
    }

    fn row_to_message(row: &rusqlite::Row<'_>) -> rusqlite::Result<StoredMessage> {
        Ok(StoredMessage {
            id: row.get(0)?,
            android_id: row.get(1)?,
            sub_id: row.get(2)?,
            slot_index: row.get(3)?,
            carrier: row.get(4)?,
            address: row.get(5)?,
            contact_name: row.get(6)?,
            body: row.get(7)?,
            otp_code: row.get(8)?,
            timestamp_ms: row.get(9)?,
            direction: row.get(10)?,
        })
    }

    pub fn list_messages(&self, limit: u32, sub_id: Option<i32>) -> rusqlite::Result<Vec<StoredMessage>> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let capped = limit.clamp(1, 500) as i64;
        if let Some(sid) = sub_id {
            let mut stmt = guard.prepare(
                "SELECT id, android_id, sub_id, slot_index, carrier, address, contact_name, body, otp_code, timestamp_ms, direction
                 FROM messages WHERE sub_id = ?1 ORDER BY timestamp_ms DESC, id DESC LIMIT ?2",
            )?;
            let rows = stmt.query_map(params![sid, capped], Self::row_to_message)?;
            rows.collect()
        } else {
            let mut stmt = guard.prepare(
                "SELECT id, android_id, sub_id, slot_index, carrier, address, contact_name, body, otp_code, timestamp_ms, direction
                 FROM messages ORDER BY timestamp_ms DESC, id DESC LIMIT ?1",
            )?;
            let rows = stmt.query_map(params![capped], Self::row_to_message)?;
            rows.collect()
        }
    }

    pub fn upsert_call(&self, call: &CallRecord) -> rusqlite::Result<StoredCall> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let number = call.number.trim();
        let ts = now_ms();

        if call.call_id.starts_with("log:") {
            let existing_log_id: Option<i64> = guard
                .query_row(
                    "SELECT id FROM calls WHERE call_key = ?1 LIMIT 1",
                    params![call.call_id],
                    |r| r.get(0),
                )
                .optional()?;
            if existing_log_id.is_none() {
                if let Some(phone_row_id) = guard
                    .query_row(
                        "SELECT id FROM calls
                         WHERE call_key LIKE 'phone:%' AND number = ?1 AND ABS(timestamp_ms - ?2) <= 30000
                         ORDER BY id DESC LIMIT 1",
                        params![number, call.timestamp_ms],
                        |r| r.get::<_, i64>(0),
                    )
                    .optional()?
                {
                    guard.execute(
                        "UPDATE calls SET call_key = ?1, call_id = ?2, sub_id = ?3, slot_index = ?4,
                         carrier = ?5, contact_name = COALESCE(?6, contact_name), state = ?7,
                         timestamp_ms = ?8, duration_sec = ?9, updated_at_ms = ?10
                         WHERE id = ?11",
                        params![
                            call.call_id,
                            call.call_id,
                            call.sub_id,
                            call.slot_index,
                            call.carrier,
                            call.contact_name,
                            call.state,
                            call.timestamp_ms,
                            call.duration_sec,
                            ts,
                            phone_row_id
                        ],
                    )?;
                    return Self::fetch_call_by_id(&guard, phone_row_id);
                }
            }
        }

        guard.execute(
            "INSERT INTO calls (
                call_key, call_id, sub_id, slot_index, carrier, number,
                contact_name, state, timestamp_ms, duration_sec, updated_at_ms
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)
             ON CONFLICT(call_key) DO UPDATE SET
                sub_id = CASE WHEN excluded.sub_id > 0 THEN excluded.sub_id ELSE calls.sub_id END,
                slot_index = CASE WHEN excluded.sub_id > 0 THEN excluded.slot_index ELSE calls.slot_index END,
                carrier = CASE WHEN excluded.sub_id > 0 THEN excluded.carrier ELSE calls.carrier END,
                number = CASE WHEN excluded.number != '' THEN excluded.number ELSE calls.number END,
                contact_name = COALESCE(excluded.contact_name, calls.contact_name),
                state = excluded.state,
                duration_sec = MAX(calls.duration_sec, excluded.duration_sec),
                updated_at_ms = excluded.updated_at_ms",
            params![
                call.call_id,
                call.call_id,
                call.sub_id,
                call.slot_index,
                call.carrier,
                number,
                call.contact_name,
                call.state,
                call.timestamp_ms,
                call.duration_sec,
                ts
            ],
        )?;
        guard.query_row(
            "SELECT id, call_id, sub_id, slot_index, carrier, number, contact_name, state, timestamp_ms, duration_sec
             FROM calls WHERE call_key = ?1",
            params![call.call_id],
            Self::row_to_call,
        )
    }

    fn fetch_call_by_id(conn: &Connection, id: i64) -> rusqlite::Result<StoredCall> {
        conn.query_row(
            "SELECT id, call_id, sub_id, slot_index, carrier, number, contact_name, state, timestamp_ms, duration_sec
             FROM calls WHERE id = ?1",
            params![id],
            Self::row_to_call,
        )
    }

    fn row_to_call(row: &rusqlite::Row<'_>) -> rusqlite::Result<StoredCall> {
        Ok(StoredCall {
            id: row.get(0)?,
            call_id: row.get(1)?,
            sub_id: row.get(2)?,
            slot_index: row.get(3)?,
            carrier: row.get(4)?,
            number: row.get(5)?,
            contact_name: row.get(6)?,
            state: row.get(7)?,
            timestamp_ms: row.get(8)?,
            duration_sec: row.get(9)?,
        })
    }

    pub fn list_calls(&self, limit: u32) -> rusqlite::Result<Vec<StoredCall>> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        let capped = limit.clamp(1, 200) as i64;
        let mut stmt = guard.prepare(
            "SELECT id, call_id, sub_id, slot_index, carrier, number, contact_name, state, timestamp_ms, duration_sec
             FROM calls ORDER BY timestamp_ms DESC, id DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map(params![capped], Self::row_to_call)?;
        rows.collect()
    }

    pub fn set_meta(&self, key: &str, value: &str) -> rusqlite::Result<()> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        guard.execute(
            "INSERT INTO ios_meta (key, value, updated_at_ms) VALUES (?1, ?2, ?3)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at_ms = excluded.updated_at_ms",
            params![key, value, now_ms()],
        )?;
        Ok(())
    }

    pub fn get_meta(&self, key: &str) -> rusqlite::Result<Option<String>> {
        let guard = self.conn.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .query_row("SELECT value FROM ios_meta WHERE key = ?1", params![key], |r| {
                r.get(0)
            })
            .optional()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn deduplicates_live_sms_and_history_batch() {
        let db = Database::open_in_memory().unwrap();
        let live = SmsRecord {
            android_id: None,
            sub_id: 1,
            slot_index: 0,
            carrier: "CarrierA".to_string(),
            address: "8558".to_string(),
            contact_name: None,
            body: "Your OTP is 482910".to_string(),
            otp_code: Some("482910".to_string()),
            timestamp_ms: 1_700_000_000_000,
            direction: "incoming".to_string(),
        };
        let (first, inserted_1) = db.upsert_message(&live).unwrap();
        assert!(inserted_1);
        assert_eq!(first.android_id, None);

        let batch = SmsRecord {
            android_id: Some(901),
            timestamp_ms: 1_700_000_002_000,
            ..live.clone()
        };
        let (merged, inserted_2) = db.upsert_message(&batch).unwrap();
        assert!(!inserted_2);
        assert_eq!(merged.id, first.id);
        assert_eq!(merged.android_id, Some(901));

        let rows = db.list_messages(10, Some(1)).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].carrier, "CarrierA");
    }
}
