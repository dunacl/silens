#!/bin/zsh
# Best-effort runtime check of the Core Audio APIs Silens depends on, on whatever macOS this runs on
# (CI uses it on macos-15: the deployment target we cannot test by hand). CI runners have no audio
# hardware and no audio-capture permission, so this checks "callable without crashing", not audio.
set -uo pipefail
cd "${0:A:h}/../Spikes"
swift build -c release 2>&1 | tail -1
B=.build/release/spike
FAIL=0
step() { echo "\n== $1"; }

step "macOS"; sw_vers

step "process objects (kAudioHardwarePropertyProcessObjectList, 14.2+)"
if $B list; then echo "✓ list"; else echo "✗ list failed"; FAIL=1; fi

step "private responsibility function (F1 grouping)"
if nm -gU /usr/lib/system/libquarantine.dylib 2>/dev/null | grep -q responsibility_get_pid_responsible_for_pid \
   || dyld_info -exports /usr/lib/system/libquarantine.dylib 2>/dev/null | grep -q responsibility_get_pid_responsible_for_pid; then
  echo "✓ symbol present"
else
  echo "⚠ symbol not found on this OS → grouping falls back (WebKit apps collapse into one row)"
fi

step "devices"
$B devices || echo "⚠ no devices (expected on CI runners)"

step "process tap + aggregate (CATapDescription, AudioHardwareCreateProcessTap)"
OUT=$($B probe --seconds 2 < /dev/null 2>&1); echo "$OUT"
if print -r -- "$OUT" | grep -q 'tap .* created'; then echo "✓ tap creation works"
else echo "⚠ tap not created (no permission / no device on runner?)"; fi

exit $FAIL
