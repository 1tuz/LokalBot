#!/usr/bin/env bash
set -euo pipefail
umask 077

if [[ "${CI:-}" != true || -z "${RUNNER_TEMP:-}" ]]; then
  echo "Run this upgrade test only on an isolated CI runner." >&2
  exit 2
fi

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

TEST_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/lokalbot-sparkle-upgrade-${GITHUB_RUN_ID:-local}-$$"
DERIVED_DATA="$TEST_ROOT/DerivedData"
KEYCHAIN="$TEST_ROOT/sparkle-test.keychain-db"
PRIVATE_KEY="$TEST_ROOT/sparkle-test-private-key.txt"
SERVER_LOG="$TEST_ROOT/http.log"
SERVER_PID=""
OLD_DEFAULT_KEYCHAIN="$(security default-keychain -d user | tr -d '"')"
KEYCHAIN_PASSWORD="$(/usr/bin/openssl rand -hex 24)"

cleanup() {
  if [[ -n "$SERVER_PID" ]]; then
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
  security default-keychain -d user -s "$OLD_DEFAULT_KEYCHAIN" >/dev/null 2>&1 || true
  security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
  rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

mkdir -p "$TEST_ROOT/served" "$TEST_ROOT/installed"

if [[ ! -d Vendor/lokalbot-sync ]]; then
  bash Scripts/build/build-sync-xcframework.sh
fi
mkdir -p Vendor/llama-cpp Vendor/sherpa-onnx
xcodegen generate
bash Scripts/build/fetch-llama.sh
bash Scripts/build/fetch-sherpa.sh

xcodebuild -project LokalBot.xcodeproj -scheme LokalBot -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  -clonedSourcePackagesDirPath "$ROOT/.build/SourcePackages" \
  -resolvePackageDependencies

SPARKLE_CHECKOUT="$ROOT/.build/SourcePackages/checkouts/Sparkle"
if [[ ! -d "$SPARKLE_CHECKOUT/Sparkle.xcodeproj" ]]; then
  echo "Pinned Sparkle checkout was not resolved at $SPARKLE_CHECKOUT" >&2
  exit 1
fi

BIN_DIR="$DERIVED_DATA/Build/Products/Release"
xcodebuild -project "$SPARKLE_CHECKOUT/Sparkle.xcodeproj" -scheme sparkle-cli \
  -configuration Release -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO build

GENERATE_KEYS="$(find "$ROOT/.build/SourcePackages/artifacts/sparkle" -type f -path '*/Sparkle/bin/generate_keys' -print -quit)"
SIGN_UPDATE="$(find "$ROOT/.build/SourcePackages/artifacts/sparkle" -type f -path '*/Sparkle/bin/sign_update' -print -quit)"
SPARKLE_CLI="$BIN_DIR/sparkle.app/Contents/MacOS/sparkle"
[[ -x "$GENERATE_KEYS" && -x "$SIGN_UPDATE" && -x "$SPARKLE_CLI" ]] || {
  echo "Sparkle tools were not found after resolving/building the pinned package" >&2
  exit 1
}

security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 300 "$KEYCHAIN"
security default-keychain -d user -s "$KEYCHAIN"
KEY_ACCOUNT="lokalbot-ci-${GITHUB_RUN_ID:-local}-$$"
KEY_OUTPUT="$("$GENERATE_KEYS" --account "$KEY_ACCOUNT")"
PUBLIC_KEY="$(printf '%s\n' "$KEY_OUTPUT" | sed -nE 's/.*<string>([^<]+)<\/string>.*/\1/p' | head -n 1)"
[[ -n "$PUBLIC_KEY" ]] || { echo "Sparkle generate_keys did not print SUPublicEDKey" >&2; exit 1; }
"$GENERATE_KEYS" --account "$KEY_ACCOUNT" -x "$PRIVATE_KEY" >/dev/null
chmod 600 "$PRIVATE_KEY"

build_app() {
  local short_version="$1" build_version="$2" destination="$3"
  xcodebuild -project LokalBot.xcodeproj -scheme LokalBot -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    -clonedSourcePackagesDirPath "$ROOT/.build/SourcePackages" \
    MARKETING_VERSION="$short_version" CURRENT_PROJECT_VERSION="$build_version" \
    CODE_SIGNING_ALLOWED=NO build
  local built_app="$DERIVED_DATA/Build/Products/Release/LokalBot.app"
  [[ -d "$built_app" ]] || { echo "Release app build is missing" >&2; exit 1; }
  ditto "$built_app" "$destination"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $short_version" "$destination/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_version" "$destination/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $PUBLIC_KEY" "$destination/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :SUFeedURL https://updates.invalid/ci-only.xml" "$destination/Contents/Info.plist"
  bash Scripts/build/sign-adhoc-app.sh "$destination"
  "$destination/Contents/MacOS/LokalBot" --event-taps >/dev/null
}

APP_V1="$TEST_ROOT/LokalBot-0.0.1.app"
APP_V2="$TEST_ROOT/LokalBot-0.0.2.app"
build_app 0.0.1 1 "$APP_V1"
build_app 0.0.2 2 "$APP_V2"
INSTALLED_APP="$TEST_ROOT/installed/LokalBot.app"
ditto "$APP_V1" "$INSTALLED_APP"

ARCHIVE="$TEST_ROOT/served/LokalBot-0.0.2.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP_V2" "$ARCHIVE"
SIGNATURE="$("$SIGN_UPDATE" --ed-key-file "$PRIVATE_KEY" -p "$ARCHIVE")"
LENGTH="$(stat -f '%z' "$ARCHIVE")"

PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
cat > "$TEST_ROOT/served/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>LokalBot CI Sparkle upgrade test</title>
    <item>
      <title>0.0.2 test build</title>
      <pubDate>Sun, 01 Jan 2023 00:00:00 +0000</pubDate>
      <sparkle:version>2</sparkle:version>
      <sparkle:shortVersionString>0.0.2</sparkle:shortVersionString>
      <enclosure url="http://127.0.0.1:$PORT/LokalBot-0.0.2.zip" sparkle:edSignature="$SIGNATURE" length="$LENGTH" type="application/octet-stream" />
    </item>
  </channel>
</rss>
EOF
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$TEST_ROOT/served" >"$SERVER_LOG" 2>&1 &
SERVER_PID=$!
for _ in $(seq 1 50); do
  if curl --fail --silent "http://127.0.0.1:$PORT/appcast.xml" >/dev/null; then break; fi
  sleep 0.2
done
curl --fail --silent "http://127.0.0.1:$PORT/appcast.xml" >/dev/null || {
  cat "$SERVER_LOG" >&2
  echo "Local CI appcast server did not become ready" >&2
  exit 1
}

before_short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INSTALLED_APP/Contents/Info.plist")"
before_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INSTALLED_APP/Contents/Info.plist")"
[[ "$before_short" == 0.0.1 && "$before_build" == 1 ]] || {
  echo "Initial installed app is $before_short ($before_build), expected 0.0.1 (1)" >&2
  exit 1
}

"$SPARKLE_CLI" "$INSTALLED_APP" --application "$INSTALLED_APP" \
  --check-immediately --user-agent-name "LokalBot-Sparkle-CI" \
  --feed-url "http://127.0.0.1:$PORT/appcast.xml" --verbose

after_short="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INSTALLED_APP/Contents/Info.plist")"
after_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$INSTALLED_APP/Contents/Info.plist")"
[[ "$after_short" == 0.0.2 && "$after_build" == 2 ]] || {
  echo "Sparkle left installed app at $after_short ($after_build), expected 0.0.2 (2)" >&2
  exit 1
}
echo "Sparkle headless upgrade passed: installed app is $after_short ($after_build)."
