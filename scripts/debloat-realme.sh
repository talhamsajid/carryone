#!/usr/bin/env bash
set -euo pipefail

ADB_BIN="${ADB_BIN:-$(command -v adb || echo /opt/homebrew/bin/adb)}"
if ! "$ADB_BIN" get-state >/dev/null 2>&1; then
  echo "No authorized Android device detected over adb" >&2
  exit 1
fi

PACKAGES=(
  com.google.android.googlequicksearchbox
  com.google.android.youtube
  com.google.android.apps.maps
  com.heytap.mcs
  com.facebook.services
  com.facebook.system
  com.facebook.appmanager
  com.nearme.statistics.rom
  com.google.android.as
  com.google.android.projection.gearhead
  com.coloros.lockassistant
  com.oplus.gamespace
  com.oplus.gesture
  com.heytap.browser
  com.heytap.market
  com.heytap.pictorial
  com.coloros.childrenspace
  com.coloros.compass2
  com.coloros.operationManual
  com.coloros.weather2
  com.coloros.weather.service
  com.coloros.video
  com.coloros.activation
  com.oplus.commercial
  com.oplus.postmanservice
  com.oplus.lfeh
  com.oppo.quicksearchbox
  com.realme.as.music
  com.realme.smartdrive
  com.realme.backuprestore
  com.google.android.apps.wellbeing
  com.google.android.videos
  com.google.android.apps.youtube.music
  com.google.android.apps.googleassistant
  com.google.android.apps.chromecast.app
  com.google.android.apps.subscriptions.red
  com.google.android.apps.docs
  com.google.android.keep
  com.google.android.apps.tachyon
  com.google.android.feedback
  com.google.android.apps.photos
  com.google.android.marvin.talkback
  com.google.android.accessibility.switchaccess
  com.google.android.printservice.recommendation
  com.google.ambient.streaming
  com.google.android.adservices.api
  com.google.mainline.adservices
  com.google.mainline.telemetry
  com.google.android.ondevicepersonalization.services
)

echo "=== MEMORY BEFORE ==="
"$ADB_BIN" shell "free -h"
echo "=== TOP 15 PROCESSES BEFORE ==="
"$ADB_BIN" shell "dumpsys meminfo" | awk "/Total PSS by process:/,/Total PSS by OOM/" | head -n 16

removed=0
skipped=0
for pkg in "${PACKAGES[@]}"; do
  out=$("$ADB_BIN" shell "pm uninstall --user 0 $pkg" 2>&1 | tr -d '\r' || true)
  if [ "$out" = "Success" ]; then
    echo "REMOVED: $pkg"
    removed=$((removed + 1))
  else
    echo "SKIPPED: $pkg ($out)"
    skipped=$((skipped + 1))
  fi
done

echo "Debloat summary: removed=$removed skipped=$skipped total=${#PACKAGES[@]}"
sleep 3

echo "=== CORE HEALTH CHECK ==="
"$ADB_BIN" shell '
echo "gsm.sim.state=$(getprop gsm.sim.state)"
echo "phone_pid=$(pidof com.android.phone || echo missing)"
echo "systemui_pid=$(pidof com.android.systemui || echo missing)"
echo "launcher3_pid=$(pidof com.android.launcher3 || echo missing)"
'

echo "=== MEMORY AFTER ==="
"$ADB_BIN" shell "free -h"
echo "=== TOP 15 PROCESSES AFTER ==="
"$ADB_BIN" shell "dumpsys meminfo" | awk "/Total PSS by process:/,/Total PSS by OOM/" | head -n 16
