#!/bin/bash
set -euo pipefail

app="${1:?app bundle required}"
entitlements="$(mktemp "${TMPDIR:-/tmp}/lokalbot-adhoc-entitlements.XXXXXX")"
trap 'rm -f "$entitlements"' EXIT
cp LokalBot/LokalBot.entitlements "$entitlements"
/usr/libexec/PlistBuddy -c 'Add :com.apple.security.cs.disable-library-validation bool true' "$entitlements"
framework="$app/Contents/Frameworks/Sparkle.framework"
version="$framework/Versions/B"
for item in "$version/XPCServices/Installer.xpc" "$version/XPCServices/Downloader.xpc" \
  "$version/Autoupdate" "$version/Updater.app"; do
  if [[ -e "$item" ]]; then
    codesign --force --sign - --timestamp=none --options runtime --preserve-metadata=entitlements "$item"
  fi
done
codesign --force --sign - --timestamp=none --options runtime --preserve-metadata=entitlements "$framework"
codesign --force --sign - --timestamp=none --options runtime --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
