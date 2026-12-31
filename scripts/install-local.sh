#!/usr/bin/env bash
#
# Build Yield from the working tree and install it in /Applications, for
# trying a change on this Mac without cutting a release.
#
# Signed with the same Developer ID as a release, so permissions and
# settings carry over and Sparkle treats it as the same app. Not tested,
# version-bumped, notarized, zipped or published: don't hand the result
# to anyone else. The version stays whatever project.yml says, so the
# next real release replaces it as usual.
#
# The copy it replaces is kept at build/local/previous/Yield.app, so
# going back is:
#   killall Yield; rm -rf /Applications/Yield.app
#   ditto build/local/previous/Yield.app /Applications/Yield.app; open /Applications/Yield.app
#
# Usage:
#   scripts/install-local.sh
#
set -euo pipefail
cd "$(dirname "$0")/.."

readonly TEAM_ID="7G49Y875S8"
readonly SIGN_ID="Developer ID Application: Jeremy Fields (${TEAM_ID})"
readonly DERIVED="build/derived"
readonly OUT="build/local"
readonly ARCHIVE="${OUT}/Yield.xcarchive"
readonly EXPORT_DIR="${OUT}/export"
readonly APP="${EXPORT_DIR}/Yield.app"
readonly INSTALLED="/Applications/Yield.app"
readonly PREVIOUS="${OUT}/previous/Yield.app"
readonly LOG_DIR="build/logs"
readonly LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

step() { printf '\n\033[1;36m▸ %s\033[0m\n' "$*"; }
ok()   { printf '\033[0;32m  ✓ %s\033[0m\n' "$*"; }
fail() { printf '\033[0;31m  ✗ %s\033[0m\n' "$*" >&2; exit 1; }

# A step's output goes to its own log; on failure the errors are shown.
run() {
  local name="$1"; shift
  if ! "$@" >"${LOG_DIR}/local-${name}.log" 2>&1; then
    grep -E "error:" "${LOG_DIR}/local-${name}.log" | head -20 >&2 || true
    fail "${name} failed. Full log: ${LOG_DIR}/local-${name}.log"
  fi
}

mkdir -p "$OUT" "$LOG_DIR"

step "Preflight"
security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID" \
  || fail "No \"${SIGN_ID}\" signing identity in the keychain."
ok "Signing identity found"

step "Archive (Release)"
xcodegen generate >/dev/null
rm -rf "$ARCHIVE"
run archive xcodebuild -project Yield.xcodeproj -scheme Yield -configuration Release \
  -derivedDataPath "$DERIVED" -archivePath "$ARCHIVE" archive
ok "Archived $(git rev-parse --short HEAD)$(git diff --quiet HEAD || echo ' plus uncommitted changes')"

step "Export (developer-id)"
cat > "${OUT}/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>            <string>developer-id</string>
    <key>teamID</key>            <string>${TEAM_ID}</string>
    <key>signingStyle</key>      <string>manual</string>
    <key>signingCertificate</key><string>Developer ID Application</string>
</dict>
</plist>
PLIST
rm -rf "$EXPORT_DIR"
run export xcodebuild -exportArchive -archivePath "$ARCHIVE" \
  -exportPath "$EXPORT_DIR" -exportOptionsPlist "${OUT}/ExportOptions.plist"
run verify codesign --verify --deep --strict "$APP"
ok "Signed with Developer ID"

step "Install"
osascript -e 'quit app "Yield"' >/dev/null 2>&1 || true
for _ in $(seq 1 15); do
  pgrep -f "${INSTALLED}/Contents/MacOS/" >/dev/null || break
  sleep 1
done
pgrep -f "${INSTALLED}/Contents/MacOS/" >/dev/null && fail "Yield didn't quit. Quit it and run this again."
# The widget extension isn't part of the app's process and doesn't quit
# with it. Left running, it keeps serving the desktop from the old copy
# after that copy is moved to build/local/previous, and the widgets go
# blank. The widget service starts the new one on demand.
pkill -f "${INSTALLED}/Contents/PlugIns/" 2>/dev/null || true
had_previous=0
if [[ -d "$INSTALLED" ]]; then
  rm -rf "$PREVIOUS"
  mkdir -p "$(dirname "$PREVIOUS")"
  mv "$INSTALLED" "$PREVIOUS"
  had_previous=1
fi
# If the copy fails (disk full, permissions), put the old app back: the
# script used to stop here with nothing in /Applications at all.
if ! ditto "$APP" "$INSTALLED" 2>"${LOG_DIR}/local-install.log"; then
  rm -rf "$INSTALLED"
  if [[ $had_previous -eq 1 ]]; then
    mv "$PREVIOUS" "$INSTALLED"
    open "$INSTALLED" || true
    fail "Couldn't copy the new build into /Applications; the previous copy is back in place. Log: ${LOG_DIR}/local-install.log"
  fi
  fail "Couldn't copy the new build into /Applications. Log: ${LOG_DIR}/local-install.log"
fi
# Every build registers another Yield.app with LaunchServices (this
# script's, Xcode's DerivedData, other worktrees); leave only the
# installed one, so links and the widget resolve to it.
"$LSREGISTER" -dump 2>/dev/null \
  | sed -nE 's/^path: +(.*\/Yield\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u \
  | while read -r copy; do
      [[ "$copy" == "$INSTALLED" ]] && continue
      "$LSREGISTER" -u "$copy" >/dev/null 2>&1 || true
    done
# Archives aren't always in the dump under their own path; drop them by name.
for copy in "${ARCHIVE}/Products/Applications/Yield.app" "$PREVIOUS"; do
  [[ -d "$copy" ]] && "$LSREGISTER" -u "${PWD}/${copy}" >/dev/null 2>&1 || true
done
"$LSREGISTER" -f -R "$INSTALLED"
# Restart the widget and app-action services so they pick up the new copy.
killall chronod 2>/dev/null || true
killall linkd 2>/dev/null || true
open "$INSTALLED"
ok "Installed ${INSTALLED} ($(defaults read "${INSTALLED}/Contents/Info" CFBundleShortVersionString), Developer ID, not notarized)"
