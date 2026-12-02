#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

CONFIG_DIR="$(resolve_config_dir)"
FIREBASE_CFG="$CONFIG_DIR/firebase-device.json"
ADB_BIN="${ADB_BIN:-$(command -v adb || echo /opt/homebrew/bin/adb)}"

if [ ! -f "$FIREBASE_CFG" ]; then
  echo "Missing $FIREBASE_CFG. Configure Firebase credentials first (see README.md)." >&2
  exit 1
fi

"$ROOT/android/build.sh"

APK="$ROOT/android/build/carryone.apk"
if ! "$ADB_BIN" get-state >/dev/null 2>&1; then
  "$ROOT/scripts/connect-android-wireless.sh" >/dev/null 2>&1 || true
fi
if ! "$ADB_BIN" get-state >/dev/null 2>&1; then
  echo "No authorized Android device detected over adb (plug USB or enable Wireless debugging)" >&2
  exit 1
fi

"$ADB_BIN" install -r -g "$APK"

PKG="app.carryone"
PERMS=(
  android.permission.RECEIVE_SMS
  android.permission.READ_SMS
  android.permission.SEND_SMS
  android.permission.READ_PHONE_STATE
  android.permission.READ_CALL_LOG
  android.permission.WRITE_CALL_LOG
  android.permission.READ_CONTACTS
  android.permission.READ_PHONE_NUMBERS
  android.permission.ANSWER_PHONE_CALLS
  android.permission.POST_NOTIFICATIONS
)
for perm in "${PERMS[@]}"; do
  "$ADB_BIN" shell pm grant "$PKG" "$perm" >/dev/null 2>&1 || true
done

"$ADB_BIN" shell dumpsys deviceidle whitelist +"$PKG" >/dev/null 2>&1 || true
"$ADB_BIN" shell appops set "$PKG" RUN_IN_BACKGROUND allow >/dev/null 2>&1 || true
"$ADB_BIN" shell cmd notification allow_listener "$PKG/.SyncNotificationListener"

python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    src = json.load(f)
payload = {
    "apiKey": src["apiKey"],
    "databaseUrl": src["databaseUrl"],
    "uid": src["uid"],
    "email": src["email"],
    "refreshToken": src["refreshToken"],
}
sys.stdout.write(json.dumps(payload))
' "$FIREBASE_CFG" | "$ADB_BIN" shell "run-as $PKG sh -c 'mkdir -p files && cat > files/firebase_config && chmod 600 files/firebase_config'"

"$ADB_BIN" shell am force-stop "$PKG" >/dev/null 2>&1 || true
"$ADB_BIN" shell am start -n "$PKG/.MainActivity"

echo "Deployed $PKG and provisioned Firebase credentials."
