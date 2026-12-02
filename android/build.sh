#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
# shellcheck source=../scripts/common.sh
. "$ROOT/scripts/common.sh"

SDK="${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}"
BUILD_TOOLS="$SDK/build-tools/35.0.0"
PLATFORM="$SDK/platforms/android-35/android.jar"
BUILD="$DIR/build"

CONFIG_DIR="$(resolve_config_dir)"
KEYSTORE="$CONFIG_DIR/android-signing.jks"
PASSFILE="$CONFIG_DIR/android-signing.pass"

if [ ! -f "$PLATFORM" ] || [ ! -x "$BUILD_TOOLS/aapt2" ]; then
  echo "Android SDK 35 tools not found at $SDK" >&2
  exit 1
fi

mkdir -p "$CONFIG_DIR"
chmod 700 "$CONFIG_DIR"

KEY_ALIAS="${ANDROID_KEY_ALIAS:-carryone}"
if [ -f "$KEYSTORE" ] && [ -f "$PASSFILE" ]; then
  if ! keytool -list -keystore "$KEYSTORE" -storepass:file "$PASSFILE" -alias "$KEY_ALIAS" >/dev/null 2>&1; then
    if keytool -list -keystore "$KEYSTORE" -storepass:file "$PASSFILE" -alias androidiossync >/dev/null 2>&1; then
      KEY_ALIAS="androidiossync"
    fi
  fi
else
  rm -f "$KEYSTORE" "$PASSFILE"
  openssl rand -hex 24 > "$PASSFILE"
  chmod 600 "$PASSFILE"
  keytool -genkeypair -noprompt \
    -keystore "$KEYSTORE" \
    -storepass:file "$PASSFILE" \
    -keypass:file "$PASSFILE" \
    -alias "$KEY_ALIAS" \
    -keyalg RSA \
    -keysize 2048 \
    -validity 3650 \
    -dname "CN=CarryOne, O=CarryOne" >/dev/null 2>&1
  chmod 600 "$KEYSTORE"
fi

rm -rf "$BUILD"
mkdir -p "$BUILD/gen" "$BUILD/classes" "$BUILD/dex"

"$BUILD_TOOLS/aapt2" compile --dir "$DIR/res" -o "$BUILD/res.zip"
"$BUILD_TOOLS/aapt2" link \
  -o "$BUILD/base.apk" \
  -I "$PLATFORM" \
  --manifest "$DIR/AndroidManifest.xml" \
  --java "$BUILD/gen" \
  --auto-add-overlay \
  "$BUILD/res.zip"

JAVA_SRCS=()
while IFS= read -r -d '' f; do
  JAVA_SRCS+=("$f")
done < <(find "$DIR/src" "$BUILD/gen" -name "*.java" -print0)

javac --release 17 -encoding UTF-8 -classpath "$PLATFORM" -d "$BUILD/classes" "${JAVA_SRCS[@]}"

CLASS_FILES=()
while IFS= read -r -d '' f; do
  CLASS_FILES+=("$f")
done < <(find "$BUILD/classes" -name "*.class" -print0)

"$BUILD_TOOLS/d8" --min-api 31 --lib "$PLATFORM" --output "$BUILD/dex" "${CLASS_FILES[@]}"

cp "$BUILD/base.apk" "$BUILD/unaligned.apk"
(cd "$BUILD/dex" && zip -q -uj "$BUILD/unaligned.apk" classes*.dex)

"$BUILD_TOOLS/zipalign" -f -p 4 "$BUILD/unaligned.apk" "$BUILD/aligned.apk"
"$BUILD_TOOLS/apksigner" sign \
  --ks "$KEYSTORE" \
  --ks-key-alias "$KEY_ALIAS" \
  --ks-pass "file:$PASSFILE" \
  --out "$BUILD/carryone.apk" \
  "$BUILD/aligned.apk"

echo "Built $BUILD/carryone.apk ($(du -h "$BUILD/carryone.apk" | awk '{print $1}'))"
