#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
umask 077

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

LOG_DIR="$HOME/Library/Logs"
LOG_FILE="$LOG_DIR/carryone-ios-renew.log"
LOCK_DIR="/tmp/carryone-ios-renew.lock"
CONFIG_DIR="$(resolve_config_dir)"
LAST_RENEW_FILE="$CONFIG_DIR/last-ios-renew.epoch"
EXPIRY_FILE="$CONFIG_DIR/ios-profile-expiry.epoch"
INTERVAL_HOURS="${CARRYONE_RENEW_INTERVAL_HOURS:-48}"

FORCE=0
if [ "${1:-}" = "--force" ]; then
  FORCE=1
fi

mkdir -p "$LOG_DIR" "$CONFIG_DIR"

if [ -f "$LOG_FILE" ]; then
  log_bytes=$(stat -f%z "$LOG_FILE" 2>/dev/null || echo 0)
  if [ "$log_bytes" -gt 524288 ]; then
    mv -f "$LOG_FILE" "$LOG_FILE.1"
  fi
fi

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

notify_mac() {
  local msg="$1"
  osascript -e "display notification \"$msg\" with title \"CarryOne Auto-Renew\"" >/dev/null 2>&1 || true
}

acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "$$" > "$LOCK_DIR/pid"
    return 0
  fi
  if [ -f "$LOCK_DIR/pid" ]; then
    local old_pid
    old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || true)
    if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
      return 1
    fi
  fi
  rm -rf "$LOCK_DIR"
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "$$" > "$LOCK_DIR/pid"
    return 0
  fi
  return 1
}

if ! acquire_lock; then
  log "Another renewal run is already active; skipping."
  exit 0
fi
trap 'rm -rf "$LOCK_DIR"' EXIT

now_epoch=$(date +%s)
interval_sec=$((INTERVAL_HOURS * 3600))

if [ "$FORCE" -eq 0 ] && [ -f "$LAST_RENEW_FILE" ]; then
  last_epoch=$(cat "$LAST_RENEW_FILE" 2>/dev/null || echo 0)
  elapsed=$((now_epoch - last_epoch))
  if [ "$elapsed" -ge 0 ] && [ "$elapsed" -lt "$interval_sec" ]; then
    remaining_hrs=$(( (interval_sec - elapsed + 3599) / 3600 ))
    log "Within ${INTERVAL_HOURS}h cooldown (~${remaining_hrs}h until next renewal); skipping."
    exit 0
  fi
fi

log "Starting background iOS renewal..."
if "$ROOT/scripts/renew-ios.sh" --background; then
  log "Background iOS renewal succeeded."
  notify_mac "CarryOne iOS signature renewed wirelessly."
  exit 0
fi

log "Background iOS renewal did not complete (iPhone offline or locked on network); will retry at next 4h interval."
if [ -f "$EXPIRY_FILE" ]; then
  exp_epoch=$(cat "$EXPIRY_FILE" 2>/dev/null || echo 0)
  left_sec=$((exp_epoch - now_epoch))
  if [ "$left_sec" -gt 0 ] && [ "$left_sec" -lt 86400 ]; then
    notify_mac "CarryOne expires in under 24h. Unlock iPhone on Wi-Fi or connect USB to renew."
  elif [ "$left_sec" -le 0 ]; then
    notify_mac "CarryOne iOS profile expired. Unlock iPhone on Wi-Fi or connect USB to renew."
  fi
fi
exit 0
