#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

BUNDLE_ID="${IOS_BUNDLE_ID:-app.carryone.ios}"
DERIVED_DATA="$ROOT/ios/build"
CONFIG_DIR="$(resolve_config_dir)"

REPROVISION=0
BACKGROUND=0
UDID_ARG=""
for arg in "$@"; do
  case "$arg" in
    --provision)
      REPROVISION=1
      ;;
    --background)
      BACKGROUND=1
      ;;
    *)
      UDID_ARG="$arg"
      ;;
  esac
done

if [ "$REPROVISION" -eq 1 ]; then
  exec "$ROOT/scripts/deploy-ios.sh" "$UDID_ARG"
fi

UDID="$(resolve_ios_udid "$UDID_ARG")"
if [ -z "$UDID" ]; then
  echo "No paired iPhone detected. Connect via USB or unlock on the same Wi-Fi network." >&2
  exit 1
fi

echo "Renewing 7-day Personal Team signature for $UDID (USB or Wi-Fi)..."
build_ios_app "$UDID" "$DERIVED_DATA"

APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphoneos/CarryOne.app"
EXP_EPOCH=""
if [ -f "$APP_PATH/embedded.mobileprovision" ]; then
  read -r EXP_ISO EXP_EPOCH < <(security cms -D -i "$APP_PATH/embedded.mobileprovision" 2>/dev/null | python3 -c '
import plistlib, sys
p = plistlib.loads(sys.stdin.buffer.read())
dt = p.get("ExpirationDate")
if dt is not None:
    print(dt.isoformat(), int(dt.timestamp()))
') || true
  if [ -n "${EXP_ISO:-}" ]; then
    echo "Renewed provisioning ExpirationDate: $EXP_ISO"
  fi
fi

xcrun devicectl device install app --device "$UDID" "$APP_PATH"

mkdir -p "$CONFIG_DIR"
date +%s > "$CONFIG_DIR/last-ios-renew.epoch"
if [ -n "$EXP_EPOCH" ]; then
  printf '%s\n' "$EXP_EPOCH" > "$CONFIG_DIR/ios-profile-expiry.epoch"
fi

if [ "$BACKGROUND" -eq 1 ]; then
  xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
else
  xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID"
fi
echo "Renewal complete (existing iOS Keychain credentials preserved)."
