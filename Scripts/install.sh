#!/usr/bin/env bash
set -euo pipefail

DEFAULT_REPOSITORY="1tuz/LokalBot"
EXPECTED_BUNDLE_ID="me.dotenv.LokalBot"
EXPECTED_TEAM_ID="REPLACE_WITH_FORK_TEAM_ID"
REPOSITORY="${LOKALBOT_REPOSITORY:-$DEFAULT_REPOSITORY}"
TAG=""
TEMP_ROOT=""
MOUNT_POINT=""
STAGED_APP=""
BACKUP_APP=""
INSTALL_APP=""

usage() {
  cat <<'EOF'
Install LokalBot from a GitHub release on Apple Silicon macOS.

Usage:
  install.sh [--repository OWNER/REPO] [--tag vVERSION]

Environment:
  LOKALBOT_REPOSITORY  Release repository (default: 1tuz/LokalBot)

For curl | bash, pass options with: bash -s -- --repository OWNER/REPO
EOF
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  local status=$?
  if [ -n "$MOUNT_POINT" ] && mount | /usr/bin/grep -Fq " on $MOUNT_POINT "; then
    /usr/bin/hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || true
  fi
  if [ -n "$STAGED_APP" ] && [ -e "$STAGED_APP" ]; then
    /bin/rm -rf "$STAGED_APP"
  fi
  if [ "$status" -ne 0 ] && [ -n "$BACKUP_APP" ] && [ -e "$BACKUP_APP" ] && [ ! -e "$INSTALL_APP" ]; then
    /bin/mv "$BACKUP_APP" "$INSTALL_APP" || true
  fi
  if [ -n "$TEMP_ROOT" ] && [ -d "$TEMP_ROOT" ]; then
    /bin/rm -rf "$TEMP_ROOT"
  fi
  exit "$status"
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repository)
      [ "$#" -ge 2 ] || fail "--repository requires OWNER/REPO"
      REPOSITORY="$2"
      shift
      ;;
    --tag)
      [ "$#" -ge 2 ] || fail "--tag requires a release tag"
      TAG="$2"
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      usage >&2
      fail "unknown argument: $1"
      ;;
  esac
  shift
done

[[ "$REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || fail "invalid repository: $REPOSITORY"
if [ -n "$TAG" ]; then
  [[ "$TAG" =~ ^[A-Za-z0-9_.-]+$ ]] || fail "invalid release tag: $TAG"
fi
[[ "$EXPECTED_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail "installer is not configured: pin the fork's 10-character Developer ID Team ID in EXPECTED_TEAM_ID before publishing"

[ "$(/usr/bin/uname -s)" = Darwin ] || fail "this installer supports macOS only"
[ "$(/usr/bin/uname -m)" = arm64 ] || fail "this release supports Apple Silicon (arm64) only"
for command_name in curl ruby shasum hdiutil codesign spctl ditto plutil pgrep; do
  command -v "$command_name" >/dev/null 2>&1 || fail "required command not found: $command_name"
done

API_URL="https://api.github.com/repos/$REPOSITORY/releases/latest"
if [ -n "$TAG" ]; then
  API_URL="https://api.github.com/repos/$REPOSITORY/releases/tags/$TAG"
fi
TEMP_ROOT="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/lokalbot-install.XXXXXX")"
trap cleanup EXIT HUP INT TERM

/usr/bin/curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
  -H 'Accept: application/vnd.github+json' \
  -H 'X-GitHub-Api-Version: 2022-11-28' \
  "$API_URL" -o "$TEMP_ROOT/release.json" || fail "could not read the release from $REPOSITORY"

ASSET_DATA="$(LOKALBOT_RELEASE_REPOSITORY="$REPOSITORY" /usr/bin/ruby - "$TEMP_ROOT/release.json" <<'RUBY'
require "json"

release = JSON.parse(File.read(ARGV.fetch(0)))
abort "release is a draft or prerelease" if release["draft"] || release["prerelease"]
assets = Array(release["assets"]).select do |asset|
  asset["name"].to_s.match?(/\ALokalBot-[0-9]+\.[0-9]+\.[0-9]+-macos-arm64\.dmg\z/)
end
abort "release must contain exactly one Apple Silicon LokalBot DMG" unless assets.length == 1
asset = assets.fetch(0)
digest = asset["digest"].to_s
abort "GitHub release asset has no SHA-256 digest" unless digest.match?(/\Asha256:[0-9a-f]{64}\z/)
repo = ENV.fetch("LOKALBOT_RELEASE_REPOSITORY")
expected_url_prefix = "https://github.com/#{repo}/releases/download/"
url = asset["browser_download_url"].to_s
abort "release asset download URL does not belong to the selected repository" unless url.start_with?(expected_url_prefix)
puts [release.fetch("tag_name"), asset.fetch("name"), digest.delete_prefix("sha256:"), url].join("\t")
RUBY
)" || fail "release metadata is invalid"
IFS=$'\t' read -r RELEASE_TAG ASSET_NAME EXPECTED_SHA256 ASSET_URL <<< "$ASSET_DATA"
printf 'Downloading %s (%s) from %s\n' "$ASSET_NAME" "$RELEASE_TAG" "$REPOSITORY"
/usr/bin/curl --fail --silent --show-error --location --retry 3 --proto '=https' --tlsv1.2 \
  "$ASSET_URL" -o "$TEMP_ROOT/$ASSET_NAME" || fail "could not download the release asset"
printf '%s  %s\n' "$EXPECTED_SHA256" "$TEMP_ROOT/$ASSET_NAME" | /usr/bin/shasum -a 256 --check --status \
  || fail "release asset SHA-256 does not match GitHub's digest"

MOUNT_POINT="$TEMP_ROOT/mount"
/bin/mkdir "$MOUNT_POINT"
/usr/bin/hdiutil attach "$TEMP_ROOT/$ASSET_NAME" -readonly -nobrowse -mountpoint "$MOUNT_POINT" -quiet \
  || fail "could not mount the release DMG"
APP_SOURCE="$MOUNT_POINT/LokalBot.app"
[ -d "$APP_SOURCE" ] || fail "release DMG does not contain LokalBot.app"

bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_SOURCE/Contents/Info.plist" 2>/dev/null)" \
  || fail "release app has no bundle identifier"
[ "$bundle_id" = "$EXPECTED_BUNDLE_ID" ] || fail "release bundle identifier is '$bundle_id', expected '$EXPECTED_BUNDLE_ID'"
/usr/bin/codesign --verify --deep --strict "$APP_SOURCE" >/dev/null 2>&1 || fail "release app signature is invalid"
signature="$(/usr/bin/codesign -dv --verbose=4 -r- "$APP_SOURCE" 2>&1)"
team_id="$(printf '%s\n' "$signature" | /usr/bin/awk -F= '$1 == "TeamIdentifier" {print $2; exit}')"
requirement="$(printf '%s\n' "$signature" | /usr/bin/sed -n 's/^designated => //p' | /usr/bin/head -n 1)"
[ "$team_id" = "$EXPECTED_TEAM_ID" ] || fail "release TeamIdentifier is '$team_id', expected '$EXPECTED_TEAM_ID'"
[ -n "$requirement" ] || fail "release app has no designated signing requirement"
/usr/sbin/spctl --assess --type execute --verbose=2 "$APP_SOURCE" >/dev/null 2>&1 \
  || fail "Gatekeeper rejected this app; quarantine and system security checks were not bypassed"

APP_PATHS=()
for candidate in "/Applications/LokalBot.app" "$HOME/Applications/LokalBot.app"; do
  [ -d "$candidate" ] && APP_PATHS+=("$candidate")
done
[ "${#APP_PATHS[@]}" -le 1 ] || fail "LokalBot exists in both /Applications and ~/Applications; resolve the duplicate first"
if [ "${#APP_PATHS[@]}" -eq 1 ]; then
  INSTALL_APP="${APP_PATHS[0]}"
else
  if [ -w /Applications ]; then
    INSTALL_APP="/Applications/LokalBot.app"
  else
    INSTALL_APP="$HOME/Applications/LokalBot.app"
  fi
fi
INSTALL_DIR="$(/usr/bin/dirname "$INSTALL_APP")"
[ -w "$INSTALL_DIR" ] || { [ ! -e "$INSTALL_DIR" ] && [ -w "$(/usr/bin/dirname "$INSTALL_DIR")" ]; } \
  || fail "no writable install location is available; installer never uses sudo"
/bin/mkdir -p "$INSTALL_DIR" || fail "could not create the per-user Applications directory"

if [ -e "$INSTALL_APP" ]; then
  if /usr/bin/pgrep -f "$INSTALL_APP/Contents/MacOS/" >/dev/null 2>&1; then
    fail "quit LokalBot before installing the update"
  fi
  installed_signature="$(/usr/bin/codesign -dv --verbose=4 -r- "$INSTALL_APP" 2>&1)" \
    || fail "installed app is unsigned or its signature cannot be read; refusing replacement"
  installed_bundle="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALL_APP/Contents/Info.plist" 2>/dev/null)" \
    || fail "installed app has no bundle identifier"
  installed_team="$(printf '%s\n' "$installed_signature" | /usr/bin/awk -F= '$1 == "TeamIdentifier" {print $2; exit}')"
  installed_requirement="$(printf '%s\n' "$installed_signature" | /usr/bin/sed -n 's/^designated => //p' | /usr/bin/head -n 1)"
  [ "$installed_bundle" = "$bundle_id" ] || fail "installed bundle identifier differs; refusing replacement"
  [ "$installed_team" = "$team_id" ] || fail "installed Team ID '$installed_team' differs from release Team ID '$team_id'; TCC permissions may not survive"
  [ -n "$installed_requirement" ] || fail "installed app has no designated signing requirement"
  /usr/bin/codesign --verify --test-requirement="=$installed_requirement" "$APP_SOURCE" >/dev/null 2>&1 \
    || fail "release does not satisfy the installed app's designated requirement; refusing replacement to protect TCC identity"
fi

STAGED_APP="$INSTALL_DIR/.LokalBot.install.$$.app"
BACKUP_APP="$INSTALL_DIR/.LokalBot.previous.$$.app"
[ ! -e "$STAGED_APP" ] && [ ! -e "$BACKUP_APP" ] || fail "temporary install path already exists"
/usr/bin/ditto "$APP_SOURCE" "$STAGED_APP" || fail "could not stage the signed app"
/usr/bin/codesign --verify --deep --strict "$STAGED_APP" >/dev/null 2>&1 || fail "staged app signature is invalid"
/usr/sbin/spctl --assess --type execute "$STAGED_APP" >/dev/null 2>&1 || fail "Gatekeeper rejected the staged app"

if [ -e "$INSTALL_APP" ]; then
  /bin/mv "$INSTALL_APP" "$BACKUP_APP" || fail "could not stage the existing app for replacement"
fi
if ! /bin/mv "$STAGED_APP" "$INSTALL_APP"; then
  [ ! -e "$BACKUP_APP" ] || /bin/mv "$BACKUP_APP" "$INSTALL_APP"
  fail "could not install the release app; the previous app has been restored"
fi
STAGED_APP=""
if ! /usr/bin/codesign --verify --deep --strict "$INSTALL_APP" >/dev/null 2>&1; then
  /bin/rm -rf "$INSTALL_APP"
  [ ! -e "$BACKUP_APP" ] || /bin/mv "$BACKUP_APP" "$INSTALL_APP"
  fail "installed app failed signature verification; the previous app has been restored"
fi
if [ -n "$BACKUP_APP" ] && [ -e "$BACKUP_APP" ]; then
  /bin/rm -rf "$BACKUP_APP"
fi
BACKUP_APP=""
printf 'Installed %s at %s\n' "$RELEASE_TAG" "$INSTALL_APP"
