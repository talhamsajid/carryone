#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

ADB_BIN="${ADB_BIN:-$(command -v adb || echo /opt/homebrew/bin/adb)}"
TARGET_SERIAL="${1:-${ANDROID_SERIAL:-}}"

if ! command -v "$ADB_BIN" >/dev/null 2>&1; then
  echo "adb not found" >&2
  exit 1
fi

ENDPOINT=$(python3 - "$TARGET_SERIAL" <<'PY'
import re, subprocess, sys

serial = sys.argv[1].strip()
try:
    browse = subprocess.check_output(
        ["dns-sd", "-B", "_adb-tls-connect._tcp", "local."],
        timeout=2,
        text=True,
        stderr=subprocess.STDOUT,
    )
except subprocess.TimeoutExpired as e:
    browse = e.output.decode("utf-8", errors="replace") if isinstance(e.output, bytes) else (e.output or "")

instances = []
for line in browse.splitlines():
    if "Add" in line and "_adb-tls-connect._tcp." in line:
        parts = line.split("_adb-tls-connect._tcp.")
        if len(parts) == 2:
            name = parts[1].strip()
            if name and name not in instances:
                instances.append(name)

if not instances:
    sys.exit(2)

chosen = next((i for i in instances if serial and serial in i), instances[0])

try:
    lookup = subprocess.check_output(
        ["dns-sd", "-L", chosen, "_adb-tls-connect._tcp", "local."],
        timeout=2,
        text=True,
        stderr=subprocess.STDOUT,
    )
except subprocess.TimeoutExpired as e:
    lookup = e.output.decode("utf-8", errors="replace") if isinstance(e.output, bytes) else (e.output or "")

m = re.search(r"can be reached at\s+([^\s:]+):(\d+)", lookup)
if not m:
    sys.exit(3)

host, port = m.group(1), m.group(2)
# dns-sd appends a trailing dot on mDNS hostnames that adb connect rejects on some builds.
if host.endswith("."):
    host = host[:-1]
print(f"{host}:{port}")
PY
) || {
  echo "No wireless ADB _adb-tls-connect._tcp service discovered." >&2
  exit 1
}

echo "Connecting adb to $ENDPOINT..."
"$ADB_BIN" connect "$ENDPOINT"
"$ADB_BIN" devices -l
