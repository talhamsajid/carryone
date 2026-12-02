#!/usr/bin/env bash
set -euo pipefail

LABEL="app.carryone.ios-renew"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
STAGE_DIR="$HOME/Library/Application Support/CarryOne"
UID_NUM="$(id -u)"

launchctl bootout "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 || true
rm -f "$PLIST"
rm -rf "$STAGE_DIR"

echo "Removed launchd agent $LABEL and staged runner."
