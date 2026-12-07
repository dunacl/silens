#!/bin/zsh
# Build the spike tool as SilensSpike.app (ad-hoc signed, hardened runtime) and run it through
# LaunchServices so TCC attributes permissions to the app itself, not to the terminal.
# Usage: Scripts/run-as-app.sh probe --seconds 4
#        Scripts/run-as-app.sh tap org.mozilla.firefox --gain 0.5 --seconds 30
set -euo pipefail
cd "${0:A:h}/.."
swift build -c release 2>&1 | grep -E 'error|Compiling|Build complete' || true
APP=.build/SilensSpike.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/spike "$APP/Contents/MacOS/spike"
cp Support/Info.plist "$APP/Contents/Info.plist"
ENT=()
[[ -n "${SANDBOX:-}" ]] && ENT=(--entitlements Support/sandbox.entitlements)
codesign --force --sign - --options runtime $ENT "$APP" >/dev/null
LOG=$(mktemp -t silens-spike).log
echo "→ running $APP $* (log: $LOG)"
open -n -W --stdout "$LOG" --stderr "$LOG" "$APP" --args "$@"
cat "$LOG"
