#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

BUNDLE_ID="${IOS_BUNDLE_ID:-app.carryone.ios}"
DERIVED_DATA="$ROOT/ios/build"

REPROVISION=0
UDID_ARG=""
for arg in "$@"; do
  if [ "$arg" = "--provision" ]; then
    REPROVISION=1
  else
    UDID_ARG="$arg"
  fi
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
if [ -f "$APP_PATH/embedded.mobileprovision" ]; then
  EXP=$(security cms -D -i "$APP_PATH/embedded.mobileprovision" 2>/dev/null | python3 -c '
import plistlib, sys
p = plistlib.loads(sys.stdin.buffer.read())
print(p.get("ExpirationDate", ""))
')
  echo "Renewed provisioning ExpirationDate: $EXP"
fi

xcrun devicectl device install app --device "$UDID" "$APP_PATH"
xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID"
echo "Renewal complete (existing iOS Keychain credentials preserved)."
