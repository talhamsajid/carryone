#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

LABEL="app.carryone.ios-renew"
AGENT_DIR="$HOME/Library/LaunchAgents"
PLIST="$AGENT_DIR/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs"
LOG_FILE="$LOG_DIR/carryone-ios-renew.log"
# Stage outside TCC-protected ~/Documents so launchd runs without interactive permission prompts.
STAGE_DIR="$HOME/Library/Application Support/CarryOne"
TARGET_SCRIPT="$STAGE_DIR/scripts/auto-renew-ios.sh"
UID_NUM="$(id -u)"

mkdir -p "$STAGE_DIR/scripts" "$STAGE_DIR/ios" "$AGENT_DIR" "$LOG_DIR"
rsync -a --delete "$ROOT/scripts/" "$STAGE_DIR/scripts/"
rsync -a --delete --exclude='build' --exclude='*.xcodeproj' "$ROOT/ios/" "$STAGE_DIR/ios/"
if [ -f "$ROOT/.env.local" ]; then
  cp "$ROOT/.env.local" "$STAGE_DIR/.env.local"
  chmod 600 "$STAGE_DIR/.env.local"
fi
chmod +x "$STAGE_DIR/scripts/"*.sh "$STAGE_DIR/ios/generate_xcodeproj.py"

: > "$LOG_FILE"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$TARGET_SCRIPT</string>
    </array>
    <key>StartInterval</key>
    <integer>14400</integer>
    <key>RunAtLoad</key>
    <true/>
    <key>ProcessType</key>
    <string>Background</string>
    <key>LowPriorityIO</key>
    <true/>
    <key>Nice</key>
    <integer>10</integer>
    <key>StandardOutPath</key>
    <string>$LOG_FILE</string>
    <key>StandardErrorPath</key>
    <string>$LOG_FILE</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>HOME</key>
        <string>$HOME</string>
        <key>PATH</key>
        <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    </dict>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID_NUM/$LABEL" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"

echo "Installed and loaded launchd agent $LABEL (checks every 4h, renews every ${CARRYONE_RENEW_INTERVAL_HOURS:-48}h)."
echo "Staged runtime: $STAGE_DIR"
echo "Plist: $PLIST"
echo "Log:   $LOG_FILE"
