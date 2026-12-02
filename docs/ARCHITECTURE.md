# CarryOne Architecture Specification

**Status:** Open-Source Release (Cloud-Native Android + iOS Dual-SIM Sync)  
**Topology:** Dual-SIM Android Companion (Pure-SDK Java APK) + Firebase Realtime Database & Auth + Native iOS Client (SwiftUI + CallKit + Custom OTP Keyboard Extension)

---

## 1. Scope: v1 Active vs. v2 Deferred

- **v1 Active Scope (Current):**
  - **Cloud-native sync with zero Mac runtime dependency:** Both phones communicate directly through Firebase Realtime Database (RTDB) and Firebase Auth over Wi-Fi or mobile data.
  - **Dual-SIM SMS & OTP Handling:** Receive, backfill history, extract OTP codes, auto-copy OTPs locally on iOS (5-minute clipboard expiry), insert via a custom CarryOne OTP keyboard extension, and send or reply from either SIM slot.
  - **Live Call Alerts, Native iOS CallKit Ringing, & Remote Reject:** Real-time ringing, offhook, idle, missed, and rejected alerts with caller/contact name and SIM carrier. When Android starts ringing, the iPhone immediately presents a native CallKit incoming call screen without bridging voice audio; tapping **Decline** sends a `reject_call` command to reject the call on Android via `TelecomManager.endCall()` (`ANSWER_PHONE_CALLS`), while tapping **Accept** dismisses the local iPhone alert without hanging up on Android. Stopping or answering on Android dismisses CallKit automatically.
  - **Per-App Notification Whitelist & Bidirectional Dismissal:** Select installed Android apps from an allowlist on Android (or remotely on iOS); mirror matching notifications to native iOS `UNUserNotificationCenter` banners; dismissing or marking read on iOS cancels the notification (and triggers any Mark-as-Read action) on Android, while dismissing on Android clears the banner on iOS.
- **v2 Deferred Scope:**
  - Two-way real-time voice call audio routing (for example `CoreAudioWiredTransport` or `PipeWireHfpTransport` WebRTC audio to iOS CallKit). The optional Rust local gateway in `bridge/` remains in the repository as an optional local-only mode or v2 voice gateway base.

---

## 2. Component Overview

| Node | Implementation | Engineering Impact |
|---|---|---|
| **Android Companion** (`android/`) | Pure-SDK Java (~60 KB signed APK, Android 12+ / target SDK 35), zero Firebase/Play Services SDK dependencies | Minimal RAM and battery impact on older/debloated devices; speaks HTTPS REST + SSE directly |
| **Cloud Sync Plane** (Firebase Spark Plan) | Firebase Auth (Email/Password) + Firebase Realtime Database (`database.rules.json`) | Sub-second bidirectional sync with no always-on Mac/VPS; strict single-UID isolation |
| **iOS Client & OTP Keyboard** (`ios/`) | SwiftUI app (`CarryOne`) + Keyboard Extension (`CarryOneKeyboard`) using pure Apple frameworks | Always-warm resident listener (`UIBackgroundModes: ["audio", "fetch", "voip"]`), native CallKit incoming call alerts, native banners, and local 7-day Personal Team renewal tracking |

---

## 3. Cloud-Native Firebase Flows

```mermaid
flowchart LR
    SIM["Dual SIM (SIM 1 / SIM 2)"] <--> Android["CarryOne Android Companion (Java + NotificationListener)"]
    Android <-- "HTTPS REST + SSE (Firebase Auth ID Token)" --> RTDB["Firebase RTDB + Auth (Per-UID Rules)"]
    RTDB <-- "HTTPS REST + SSE (Firebase Auth ID Token)" --> iPhone["CarryOne iOS App (SwiftUI + CallKit + UNUserNotificationCenter)"]
```

### Why Firebase RTDB REST + SSE Instead of Heavy Client SDKs
- **Minimal Android Footprint:** Using `java.net.HttpURLConnection` for Firebase Auth (`identitytoolkit.googleapis.com` / `securetoken.googleapis.com`) and RTDB REST + Server-Sent Events (`Accept: text/event-stream`) avoids bundling Google Play Services and Firebase AARs, keeping the signed APK around 60 KB.
- **Standalone Operation:** Once deployed and paired, both phones sync independently over home Wi-Fi or cellular data.

### RTDB Data Schema (`/users/{uid}/...`)

- `/users/{uid}/device`:
  - `online`, `lastHeartbeatMs`, `batteryPct`, `charging`
  - `sims`: array of active SIMs (`subId`, `slotIndex`, `carrier`, `displayName`)
- `/users/{uid}/config/allowedApps`:
  - Map keyed by sanitized package key (for example `com_whatsapp`), storing `{ "packageName": "com.whatsapp", "appName": "WhatsApp", "enabled": true }`
  - Managed via Android `AllowedAppsActivity` or remotely in the iOS **Apps** sheet
- `/users/{uid}/messages/{msgId}`:
  - `androidId`, `subId`, `slotIndex`, `carrier`, `address`, `contactName`, `body`, `otpCode`, `direction`, `read`, `timestampMs`
- `/users/{uid}/calls/{callId}`:
  - `callId`, `subId`, `slotIndex`, `carrier`, `number`, `contactName`, `state` (`ringing`, `offhook`, `idle`, `missed`, `incoming_answered`, `outgoing`, `rejected`), `timestampMs`, `durationSec`, `dismissed`, `dismissedBy` (`android` or `ios`)
- `/users/{uid}/notifications/{notifId}`:
  - `sbnKey`, `packageName`, `appName`, `title`, `text`, `postTimeMs`, `dismissed`, `dismissedBy` (`android` or `ios`), `hasMarkReadAction`
- `/users/{uid}/commands/{cmdId}`:
  - `type` (`send_sms`, `dismiss_notification`, `dismiss_call`, `reject_call`, `sync_history`, `set_allowed_app`, `reload_allowed_apps`), payload fields (`subId`, `to`, `body`, `sbnKey`, `invokeMarkRead`, `callId`, `number`), `status` (`pending`, `running`, `done`, `failed`), `error`, `createdAtMs`

### Bidirectional Notification & Call Sync Flow

```mermaid
sequenceDiagram
    participant App as Android App (Whitelisted)
    participant NL as SyncNotificationListener
    participant FB as Firebase RTDB
    participant iOS as CarryOne iOS (Warm SSE)
    participant UN as iOS Banners & CallKit

    App->>NL: onNotificationPosted(sbn)
    NL->>NL: Check allowedApps[packageName]
    NL->>FB: PUT /users/uid/notifications/id (dismissed: false)
    FB-->>iOS: SSE put event
    iOS->>UN: Schedule native banner (Mark Read & Dismiss action)
    Note over iOS,UN: User taps Mark Read & Dismiss on iOS
    UN->>iOS: Action callback
    iOS->>FB: PUT /users/uid/commands/cmdId (dismiss_notification + sbnKey)
    FB-->>NL: SSE command event
    NL->>NL: Trigger Mark-as-Read action (if present) + cancelNotification(sbnKey)
    NL->>FB: PATCH notification dismissed: true, dismissedBy: ios
    Note over NL,UN: If dismissed on Android directly
    NL->>FB: PATCH notification dismissed: true, dismissedBy: android
    FB-->>iOS: SSE patch event
    iOS->>UN: removeDeliveredNotifications(withIdentifiers: [notifId])
```

- **NotificationListener Permission:** `SyncNotificationListener` extends `NotificationListenerService` and is enabled cleanly during deployment via `adb shell cmd notification allow_listener app.carryone/.SyncNotificationListener`.
- **Native iOS CallKit & Renewal Tracking:** The resident SwiftUI app maintains an active RTDB SSE connection (`UIBackgroundModes: ["audio", "fetch", "voip"]` with `.mixWithOthers`) to present native CallKit incoming rings (`CallKitManager`), post `UNUserNotificationCenter` banners (`Mark Read & Dismiss`, `Copy OTP`, `Dismiss`), pause silent keepalive audio during CallKit rings, and schedule local renewal alerts (`48h`, `24h`, `6h`) from `embedded.mobileprovision` `ExpirationDate`.

---

## 4. Security Baseline & Retention Controls

- **Single-UID Fail-Closed RTDB Rules (`database.rules.json`):** Root defaults to `".read": false, ".write": false`; `/users/$uid` allows read/write strictly when `auth != null && auth.uid === $uid`, with field validation on `/commands`, `/messages`, `/calls`, `/notifications`, and `/config/allowedApps`.
- **Secret & Token Storage:** Firebase refresh tokens and credentials are stored exclusively in **AndroidKeyStore** (AES-256-GCM encrypted private file) and **iOS Keychain** (`AfterFirstUnlockThisDeviceOnly`, shared via the app's keychain access group for the OTP keyboard extension). Local credentials, `.env.local`, `.firebaserc`, and signing keystores are gitignored.
- **Bounded Cloud Retention:** Android prunes RTDB entries beyond the newest `200` messages, `100` calls, `100` notifications, and completed commands older than 24 hours so storage and bandwidth remain minimal on Firebase Spark tier.
- **Log Redaction:** Logs record event types and status codes only. Auth tokens, SMS bodies, notification text, OTP codes, and phone numbers are never logged.
