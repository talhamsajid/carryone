#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

CONFIG_DIR="$(resolve_config_dir)"
FIREBASE_CFG="$CONFIG_DIR/firebase-device.json"
BUNDLE_ID="${IOS_BUNDLE_ID:-app.carryone.ios}"
DERIVED_DATA="$ROOT/ios/build"

if [ ! -f "$FIREBASE_CFG" ]; then
  echo "Missing $FIREBASE_CFG. Configure Firebase credentials first (see README.md)." >&2
  exit 1
fi

UDID="$(resolve_ios_udid "${1:-}")"
if [ -z "$UDID" ]; then
  echo "No paired iPhone detected. Connect via USB once (or enable Connect via network in Xcode)." >&2
  exit 1
fi

echo "Building CarryOne ($BUNDLE_ID) for iOS device $UDID..."
build_ios_app "$UDID" "$DERIVED_DATA"

APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphoneos/CarryOne.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Built app bundle not found at $APP_PATH" >&2
  exit 1
fi

if [ -f "$APP_PATH/embedded.mobileprovision" ]; then
  EXP=$(security cms -D -i "$APP_PATH/embedded.mobileprovision" 2>/dev/null | python3 -c '
import plistlib, sys
p = plistlib.loads(sys.stdin.buffer.read())
print(p.get("ExpirationDate", ""))
')
  echo "Embedded provisioning ExpirationDate: $EXP"
fi

echo "Installing CarryOne on $UDID..."
xcrun devicectl device install app --device "$UDID" "$APP_PATH"

TMP_STAGE="$(mktemp)"
chmod 600 "$TMP_STAGE"
trap 'rm -f "$TMP_STAGE"' EXIT

python3 - "$FIREBASE_CFG" "$TMP_STAGE" <<'PY'
import json, sys
src = json.load(open(sys.argv[1], "r", encoding="utf-8"))
payload = {
    "apiKey": src["apiKey"],
    "databaseUrl": src["databaseUrl"],
    "uid": src["uid"],
    "email": src["email"],
    "refreshToken": src["refreshToken"],
}
with open(sys.argv[2], "w", encoding="utf-8") as f:
    json.dump(payload, f)
PY

echo "Copying Firebase bootstrap config to app Documents container..."
xcrun devicectl device copy to \
  --device "$UDID" \
  --source "$TMP_STAGE" \
  --destination "Documents/firebase_bootstrap.json" \
  --domain-type appDataContainer \
  --domain-identifier "$BUNDLE_ID"

rm -f "$TMP_STAGE"

echo "Launching $BUNDLE_ID..."
if ! xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID"; then
  echo ""
  echo "App installed cleanly, but iOS requires trusting this signing certificate once:"
  echo "On your iPhone: Settings > General > VPN & Device Management > your Apple Development profile > Trust"
  exit 0
fi
