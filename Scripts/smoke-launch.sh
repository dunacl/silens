#!/bin/zsh
# Launch the built app for a few seconds and fail if it crashes or exits on startup.
# Usage: Scripts/smoke-launch.sh path/to/Silens.app [seconds]
set -uo pipefail
APP=${1:?path to Silens.app}; SECS=${2:-8}
BIN="$APP/Contents/MacOS/Silens"
LOG=$(mktemp -t silens-smoke)
sw_vers
"$BIN" > "$LOG" 2>&1 &
PID=$!
sleep "$SECS"
if kill -0 $PID 2>/dev/null; then
  kill $PID; wait $PID 2>/dev/null
  echo "✓ Silens stayed up for ${SECS}s on macOS $(sw_vers -productVersion)"
  exit 0
fi
wait $PID; CODE=$?
echo "::error::Silens exited during startup (status $CODE) on macOS $(sw_vers -productVersion)"
cat "$LOG"
ls -t ~/Library/Logs/DiagnosticReports/Silens* 2>/dev/null | head -1 | xargs -I{} sh -c 'echo "--- crash report {}"; head -80 "{}"'
exit 1
