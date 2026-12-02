#!/usr/bin/env bash
set -euo pipefail

# shellcheck source=./common.sh
. "$(cd "$(dirname "$0")" && pwd)/common.sh"

PROJECT_ID="${FIREBASE_PROJECT_ID:-}"
if [ -z "$PROJECT_ID" ] && [ -f "$ROOT/.firebaserc" ]; then
  PROJECT_ID=$(python3 -c '
import json, sys
data = json.load(open(sys.argv[1]))
print(data.get("projects", {}).get("default", ""))
' "$ROOT/.firebaserc")
fi

if [ -z "$PROJECT_ID" ] || [ "$PROJECT_ID" = "your-firebase-project-id" ]; then
  echo "Missing FIREBASE_PROJECT_ID in .env.local or .firebaserc." >&2
  exit 1
fi

FIREBASE_BIN="${FIREBASE_BIN:-$(command -v firebase || echo /opt/homebrew/bin/firebase)}"
"$FIREBASE_BIN" deploy --only database --project "$PROJECT_ID" --non-interactive
