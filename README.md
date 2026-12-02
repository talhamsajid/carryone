# CarryOne

**Two SIMs at home. One iPhone in your pocket.**

CarryOne mirrors Dual-SIM SMS, one-tap OTP codes, live incoming call rings (native CallKit), and whitelisted app notifications from an Android phone left at home directly to your iPhone over your own free-tier Firebase Realtime Database, with **zero Mac/server runtime needed** once installed.

## Demo

[![Watch CarryOne 30-second Demo](docs/assets/carryone-demo-poster.jpg)](https://github.com/talhamsajid/carryone/releases/download/v0.2.0/carryone-demo.mp4)

*[Watch the 30-second 1080p demo video (with audio)](https://github.com/talhamsajid/carryone/releases/download/v0.2.0/carryone-demo.mp4)*

## Why CarryOne?

In many places, carrying two phones is an everyday reality: your **iPhone is your primary daily driver**, while your **active SIM cards live inside an Android device** (Dual-SIM plans, bank OTP lines, local/work numbers). Until now, there has been no lightweight, free, self-hosted tool on the internet that reliably forwards Dual-SIM SMS, OTP codes, real-time call alerts, and app notifications from Android to iOS without keeping a laptop or third-party cloud server running. CarryOne fills that gap using only a ~60 KB Android APK, a native SwiftUI iPhone app, and your own private Firebase database.

## Features

- **Dual-SIM SMS & Compose:** Read threads by SIM slot, filter messages, inspect delivery status, and send or reply via SIM 1 or SIM 2 from your iPhone.
- **Smart OTP Detection & Custom iOS Keyboard:** Automatically detects OTP codes, copies fresh OTPs to your iPhone clipboard (5-minute local expiry), and bundles the **CarryOne OTP** keyboard extension for one-tap insertion inside any iOS app.
- **Native iPhone CallKit Ringing & Remote Cancel:** When an incoming call hits your Android phone, your iPhone rings natively through CallKit with caller name and SIM badge.
  - Tap **Decline** on iPhone to reject the real call on Android remotely (`TelecomManager.endCall()`).
  - Tap **Accept** on iPhone to silence/dismiss the local iPhone alert without hanging up Android and without bridging voice audio.
  - Answering or ending the call on Android clears the iPhone CallKit screen automatically.
- **Whitelisted Notifications & Bidirectional Dismissal:** Pick which Android apps mirror notifications to iOS. Tapping **Mark Read & Dismiss** (or swiping away) on iPhone dismisses the notification on Android too; clearing a notification on Android removes the banner on iPhone.
- **Tiny Footprint & Free Accounts:**
  - Android companion APK is ~60 KB in pure Android SDK Java (no Firebase SDK, no Play Services).
  - iOS app + keyboard extension are pure SwiftUI/UIKit with zero third-party packages.
  - Runs cleanly on a **free Apple Personal Team** (with 7-day expiry reminders and one-command wireless renewal) and **Firebase Spark free tier**.

---

## How It Works

```mermaid
flowchart LR
    SIM["Dual SIM (SIM 1 / SIM 2)"] <--> Android["CarryOne Android (~60 KB APK)"]
    Android <-- "HTTPS REST + SSE" --> RTDB["Your Firebase RTDB + Auth"]
    RTDB <-- "HTTPS REST + SSE" --> iOS["CarryOne iOS (SwiftUI + CallKit + OTP Keyboard)"]
```

More technical schema and security details live in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Prerequisites

- **Mac** with Xcode 16+ (or current Xcode CLI tools), `python3`, `openssl`, `adb` (`brew install android-platform-tools`), Android SDK 35 command-line tools (`brew install --cask android-commandlinetools` or `$ANDROID_SDK_ROOT`), and Firebase CLI (`npm install -g firebase-tools` or `brew install firebase-cli`).
- **Android phone** running Android 12+ (API 31+) with Developer Options and USB Debugging (or Wireless Debugging) enabled.
- **iPhone** running iOS 17+ with Developer Mode enabled (*Settings > Privacy & Security > Developer Mode*).
- A **free Google Firebase** project (Spark plan) and an Apple ID (free Personal Team works out of the box).

---

## Installation Guide

### 1. Set Up Your Free Firebase Backend (3 Minutes)

1. In the [Firebase Console](https://console.firebase.google.com/), create a new project (for example `carryone-personal`).
2. Go to **Build > Authentication > Get started**, enable **Email/Password**, and create **one user** (your personal sync owner account) under **Users > Add user**. Note the **User UID**, **Email**, and **Password**.
3. Go to **Project Settings > General**, add a **Web App**, and copy its `apiKey`.
4. Go to **Build > Realtime Database**, click **Create Database**, pick a region close to you, and start in **Locked mode**. Copy the database URL (e.g. `https://your-project-default-rtdb.firebaseio.com`).
5. Deploy CarryOne's strict single-UID security rules from the repo root:

   ```bash
   cp .firebaserc.example .firebaserc
   # Replace "your-firebase-project-id" in .firebaserc with your Firebase project ID
   firebase login
   firebase deploy --only database
   ```

6. Exchange your owner email/password once to get a Firebase `refreshToken` and write `~/.config/carryone/firebase-device.json` (`chmod 600`):

   ```bash
   mkdir -p ~/.config/carryone && chmod 700 ~/.config/carryone
   python3 - <<'PY'
   import getpass, json, os, urllib.parse, urllib.request

   api_key = input("Firebase Web API Key: ").strip()
   db_url = input("Firebase RTDB URL (https://...firebaseio.com): ").strip().rstrip("/")
   email = input("Owner Email: ").strip()
   password = getpass.getpass("Owner Password: ")

   req = urllib.request.Request(
       f"https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword?key={urllib.parse.quote(api_key)}",
       data=json.dumps({"email": email, "password": password, "returnSecureToken": True}).encode(),
       headers={"Content-Type": "application/json"},
       method="POST",
   )
   with urllib.request.urlopen(req, timeout=15) as r:
       auth = json.loads(r.read().decode())

   out = os.path.expanduser("~/.config/carryone/firebase-device.json")
   with open(out, "w", encoding="utf-8") as f:
       json.dump({
           "apiKey": api_key,
           "databaseUrl": db_url,
           "uid": auth["localId"],
           "email": email,
           "refreshToken": auth["refreshToken"],
       }, f, indent=2)
   os.chmod(out, 0o600)
   print("Saved", out)
   PY
   ```

---

### 2. Configure Your Local Environment File

Copy `.env.example` to `.env.local` (both `.env.local` and `.firebaserc` are gitignored so your personal IDs are never committed):

```bash
cp .env.example .env.local
```

Find your Apple Team ID once with:

```bash
security find-identity -p codesigning -v
```

Look at the 10-character ID in parentheses on your `"Apple Development: ..."` line (or grab your Team ID from Xcode Settings > Accounts) and set it in `.env.local`:

```env
FIREBASE_PROJECT_ID=your-firebase-project-id
APPLE_TEAM_ID=YOUR_10_CHAR_TEAM_ID
IOS_BUNDLE_ID=app.carryone.ios
IOS_UDID=
ANDROID_SERIAL=
CARRYONE_CONFIG_DIR=$HOME/.config/carryone
```

*(Leaving `IOS_UDID` and `ANDROID_SERIAL` empty lets the scripts auto-detect your connected device. Notice that free Personal Team bundle IDs must be globally unique on Apple servers, so if `app.carryone.ios` is taken for your team, pick a unique `IOS_BUNDLE_ID` such as `app.carryone.<yourname>`.)*

---

### 3. Install on Android

Connect your Android phone over USB (or enable **Wireless debugging** and run `./scripts/connect-android-wireless.sh`), then run:

```bash
./scripts/deploy-android.sh
```

What this script automates for you:
- Compiles the pure-SDK ~60 KB APK (`app.carryone`) and signs it with a local keystore under `$CARRYONE_CONFIG_DIR`.
- Installs via `adb` and grants SMS, Contacts, Phone State, Call Log, `ANSWER_PHONE_CALLS`, and Notification permissions.
- Whitelists CarryOne from Doze/background restrictions and enables `SyncNotificationListener`.
- Provisions Firebase credentials inside Android's encrypted `AndroidKeyStore` (`files/firebase_config`) and launches CarryOne.

Open **CarryOne** on Android and tap **Select Notification Apps** to pick which apps should mirror to your iPhone.

*(Optional: if you want to slim down a spare Realme/ColorOS/OPPO Android phone you leave on a shelf, inspect and customize `scripts/debloat-realme.sh` and `scripts/restore-realme-bloat.sh` before running them.)*

---

### 4. Install on iPhone

Plug your iPhone into your Mac via USB for the first install, unlock it, trust your Mac if prompted, and run:

```bash
./scripts/deploy-ios.sh
```

What this script automates for you:
- Generates `ios/CarryOne.xcodeproj` using your `APPLE_TEAM_ID` and `IOS_BUNDLE_ID`.
- Builds `CarryOne.app` with the embedded **CarryOne OTP** keyboard extension (`CarryOneKeyboard.appex`) and installs it on your iPhone.
- Stages Firebase credentials into `Documents/firebase_bootstrap.json` (which CarryOne imports into the iOS Keychain on first launch and deletes immediately).

#### One-Time iPhone Settings Setup
1. **Trust Signing Profile (Free Personal Team only):** *Settings > General > VPN & Device Management > Apple Development > Trust*. Then reopen **CarryOne** and allow notifications when prompted.
2. **Enable CarryOne OTP Keyboard:** *Settings > General > Keyboard > Keyboards > Add New Keyboard > CarryOne OTP*, tap it, and turn on **Allow Full Access** (required so the keyboard extension can read shared Keychain OTPs and fetch latest OTPs directly if opened while host app is sleeping).

---

### 5. Wireless iOS Updates & 7-Day Renewal (No Cable Required)

Apple's free Personal Team profiles expire after 7 days (CarryOne automatically schedules local reminder notifications at 48h, 24h, and 6h before expiry and displays a countdown inside the **Status** tab).

To update or re-sign CarryOne **wirelessly over Wi-Fi**:
1. While your iPhone is plugged in via USB **once**, open Xcode **Window > Devices and Simulators**, select your iPhone, and check **Connect via network**.
2. Later, whenever both Mac and iPhone are on the same Wi-Fi network and your iPhone is unlocked, run:

   ```bash
   ./scripts/renew-ios.sh
   ```

`renew-ios.sh` automatically discovers your paired iPhone over Wi-Fi (or USB if plugged in), rebuilds/re-signs with `-allowProvisioningUpdates`, installs the refreshed bundle wirelessly, and preserves your existing iOS Keychain credentials.

#### Automatic Background Renewal (Every 2 Days)
If you want your iPhone app to stay signed automatically with zero manual terminal commands:

```bash
./scripts/install-auto-renew.sh
```

This registers a native macOS `launchd` background agent (`app.carryone.ios-renew`) staged in `~/Library/Application Support/CarryOne` (outside macOS TCC-protected `Documents/`) that wakes every 4 hours, renews wirelessly once every 48 hours (`CARRYONE_RENEW_INTERVAL_HOURS`), retries automatically when your iPhone rejoins home Wi-Fi, logs to `~/Library/Logs/carryone-ios-renew.log`, and sends a macOS alert if expiry ever drops under 24 hours. Re-run `./scripts/install-auto-renew.sh` after pulling updates to keep the background runner synced, or remove it anytime with `./scripts/uninstall-auto-renew.sh`.

*(If you enroll in a paid Apple Developer membership later, you can also enable the system AutoFill Credential Provider extension by generating the Xcode project with `python3 ios/generate_xcodeproj.py --with-autofill`.)*

---

## Roadmap & Planned Improvements

- **Android Health & Offline Alerts on iOS:** Native push-style local banners on iPhone when Android battery drops below configurable thresholds (for example 20% or 10%), stops charging on the dock, or misses heartbeats (offline alert).
- **SIM & Network Watchdog:** Alert on iOS if either SIM loses carrier service or drops off the network.
- **Lock-Screen Quick SMS Reply:** Reply directly from an iOS SMS notification banner without opening the app.
- **Decline-with-SMS Templates:** Send a quick canned SMS automatically when declining an incoming CallKit ring from iPhone.
- **Ephemeral Clipboard & Link Relay:** Opt-in cross-device clipboard and URL handoff with automatic local expiration.
- **Remote Android Utilities:** Ring/ping the Android device to find it, trigger on-demand history sync, or run USSD carrier balance checks remotely.
- **iOS Home & Lock Screen Widgets:** Glanceable widgets showing Android battery, online status, SIM state, and the latest OTP.
- **Two-Way Voice Routing (v2):** Optional WebRTC + CallKit audio bridge via a home gateway or Raspberry Pi.

---

## Repository Layout

- `android/`: Pure-SDK Java Android companion (~60 KB APK), `NotificationListenerService`, Dual-SIM SMS/Call/OTP sync, remote call reject (`TelecomManager.endCall()`).
- `ios/CarryOne/`: Native SwiftUI iOS client with CallKit ringing, `UNUserNotificationCenter` banners, silent `.mixWithOthers` keepalive audio session, and `embedded.mobileprovision` expiry tracker.
- `ios/CarryOneKeyboard/`: Shared-Keychain OTP keyboard extension for one-tap OTP insertion in any app.
- `ios/CarryOneAutoFill/`: Optional `ASCredentialProviderViewController` for paid Apple Developer accounts.
- `scripts/`: Setup, wireless ADB/iOS discovery, deployment, Firebase rules deploy, and 7-day iOS renewal scripts.
- `database.rules.json`: Fail-closed single-owner Firebase RTDB security rules.
- `bridge/`: Legacy Phase 2 local Rust gateway preserved for optional local-only mode or future v2 voice routing.

## License

MIT - see [LICENSE](LICENSE).
