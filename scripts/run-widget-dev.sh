#!/usr/bin/env bash
#
# Build Yield (Debug, signed) and run it so its desktop widget can be
# tried: quits any running Yield, builds, makes this build the only copy
# macOS's widget service knows about, restarts that service, and opens
# the app.
#
# Why the clean-up: every build Xcode or release.sh makes (Debug,
# Release, the archive, the export) registers another Yield.app with
# LaunchServices. With several registered, the widget service picks one
# — often an archive copy it isn't allowed to launch — and Yield's
# widget silently drops out of the widget gallery. The widget's buttons
# have the same problem one layer down: the system looks their action up
# under the app's bundle id, and if that resolves to the installed copy
# (a release without the action, or an older one) every click fails with
# "There is no metadata for WidgetCommandIntent in `com.yield`". So the
# installed copy is unregistered too, for as long as the test runs.
# Users only ever have one copy; this is a development problem only.
#
# Usage:
#   scripts/run-widget-dev.sh
#
# Afterwards, to go back to the installed app (opening it registers it
# again):
#   killall Yield; open /Applications/Yield.app
#
set -euo pipefail
cd "$(dirname "$0")/.."

readonly DERIVED="build/derived"
readonly APP="${PWD}/${DERIVED}/Build/Products/Debug/Yield.app"
readonly LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
mkdir -p build/logs

echo "▸ Build (Debug)"
xcodegen generate >/dev/null
if ! xcodebuild -project Yield.xcodeproj -scheme Yield -configuration Debug \
    -derivedDataPath "$DERIVED" build >build/logs/widget-dev.log 2>&1; then
  # `|| true`: with no "error:" line in the log, grep exits 1, and under
  # `set -e -o pipefail` the script stopped here without saying why.
  grep -E "error:" build/logs/widget-dev.log | head -20 >&2 || true
  echo "✗ Build failed. Full log: build/logs/widget-dev.log" >&2
  exit 1
fi

echo "▸ Quit running Yield"
killall Yield 2>/dev/null || true

echo "▸ Forget every other registered copy of Yield, the installed one included"
"$LSREGISTER" -dump 2>/dev/null \
  | sed -nE 's/^path: +(.*\/Yield\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u \
  | while read -r path; do
      [[ "$path" == "$APP" ]] && continue
      "$LSREGISTER" -u "$path" 2>/dev/null || true
    done
# Archives aren't always in the dump under their own path; drop them by name.
for path in build/release/Yield.xcarchive/Products/Applications/Yield.app; do
  [[ -d "$path" ]] && "$LSREGISTER" -u "${PWD}/${path}" 2>/dev/null || true
done
"$LSREGISTER" -f -R "$APP"

echo "▸ Restart the widget and app-action services"
killall chronod 2>/dev/null || true
killall linkd 2>/dev/null || true

echo "▸ Open"
open "$APP"
echo "✓ Running ${APP}"
echo "  Back to the installed app: killall Yield; open /Applications/Yield.app"
