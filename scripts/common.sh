#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ -f "$ROOT/.env.local" ]; then
  set -a
  # shellcheck disable=SC1091
  . "$ROOT/.env.local"
  set +a
fi

resolve_config_dir() {
  local raw="${CARRYONE_CONFIG_DIR:-}"
  if [ -n "$raw" ]; then
    raw="${raw/\$HOME/$HOME}"
    if [[ "$raw" == "~/"* ]]; then
      raw="$HOME/${raw#~/}"
    fi
    printf '%s\n' "$raw"
    return
  fi
  if [ -d "$HOME/.config/carryone" ]; then
    printf '%s\n' "$HOME/.config/carryone"
  elif [ -d "$HOME/.config/android-ios-sync" ]; then
    printf '%s\n' "$HOME/.config/android-ios-sync"
  else
    printf '%s\n' "$HOME/.config/carryone"
  fi
}

resolve_ios_udid() {
  local override="${1:-${IOS_UDID:-}}"
  if [ -n "$override" ]; then
    printf '%s\n' "$override"
    return
  fi
  python3 - <<'PY'
import json, os, subprocess, sys, tempfile
with tempfile.NamedTemporaryFile(suffix=".json", delete=False) as tf:
    out_path = tf.name
try:
    subprocess.run(
        ["xcrun", "devicectl", "list", "devices", "-j", out_path],
        check=True,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    data = json.load(open(out_path))
    devices = data.get("result", {}).get("devices", [])
    for state in ("connected", None):
        for d in devices:
            props = d.get("hardwareProperties", {})
            conn = d.get("connectionProperties", {})
            if props.get("platform") != "iOS" or not props.get("udid"):
                continue
            if state is not None and conn.get("tunnelState") != state:
                continue
            if conn.get("pairingState") == "paired":
                print(props["udid"])
                sys.exit(0)
finally:
    if os.path.exists(out_path):
        os.remove(out_path)
PY
}

build_ios_app() {
  local udid="$1"
  local derived_data="$2"
  local proj="$ROOT/ios/CarryOne.xcodeproj"

  python3 "$ROOT/ios/generate_xcodeproj.py"

  if ! xcodebuild \
    -project "$proj" \
    -scheme CarryOne \
    -configuration Debug \
    -destination "id=$udid" \
    -derivedDataPath "$derived_data" \
    -allowProvisioningUpdates \
    build; then
    echo "Direct destination build unavailable (device sleeping or wireless tunnel idle); retrying generic iOS build..."
    xcodebuild \
      -project "$proj" \
      -scheme CarryOne \
      -configuration Debug \
      -destination "generic/platform=iOS" \
      -derivedDataPath "$derived_data" \
      -allowProvisioningUpdates \
      build
  fi
}
