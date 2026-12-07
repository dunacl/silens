#!/bin/zsh
# Phase 0 re-run on macOS 15 (~15 min). Run from the unzipped folder:  ./macos15-check.sh
# Everything is logged to ./macos15-results.log — send that file back.
set -u
cd "${0:A:h}"
APP="$PWD/SilensSpike.app"
B="$APP/Contents/MacOS/spike"
LOG="$PWD/macos15-results.log"
xattr -dr com.apple.quarantine "$APP" 2>/dev/null
: > "$LOG"

say_step() { print -P "\n%B== $1 ==%b"; echo "\n== $1 ==" >> "$LOG"; }
pause() { print -n "$1  [Enter to continue] "; read -r; }
ask() { print -n "$1 > "; read -r ans; echo "ANSWER ($1): $ans" >> "$LOG"; }
run() { "$@" 2>&1 | tee -a "$LOG"; }

say_step "0. System"
run sw_vers
run uname -m

say_step "1. Devices (spike 2, F3)"
run "$B" devices

say_step "2. Permission prompt (spikes 8, 12)"
pause "Start music or a video in Safari (keep it playing for the rest of the test)."
echo "A permission prompt for SilensSpike should appear. TAKE A SCREENSHOT of it, then click Allow."
LOGAPP=$(mktemp -t silens-spike)
open -n -W --stdout "$LOGAPP" --stderr "$LOGAPP" "$APP" --args probe --seconds 8
cat "$LOGAPP" | tee -a "$LOG"
ask "Exact prompt text, and the System Settings section SilensSpike appears in"
echo "If the verdict above was not GRANTED: enable SilensSpike in System Settings, then:"
pause "Re-running the probe."
open -n -W --stdout "$LOGAPP" --stderr "$LOGAPP" "$APP" --args probe --seconds 5
grep PROBE "$LOGAPP" | tee -a "$LOG"

say_step "3. Process list + grouping (spike 10)"
run "$B" list
ask "Is Safari's audio (com.apple.WebKit.GPU) shown with owner Safari? (y/n)"

say_step "4. Tap round-trip, gain/pan (spike 1)"
echo "Safari playing. Over 30 s: half → normal → quiet → loud → left ear → right ear → normal."
run "$B" tap com.apple.Safari --follow-helpers --gain 0.5 --start handoff --exit handoff --seconds 30 \
    --schedule "8=g1.0,14=g0.2,20=g1.6,24=p-1,27=p1" < /dev/null | grep -E 'tapping|tap |aggregate|rebuild|overloads [1-9]|FAIL|error'
ask "Did each stage sound right? Any clicks, crackles, dropouts?"

say_step "5. Device change (spike 3)"
echo "During the next 30 s, switch the output device in Control Center (and back) if you have a second device."
run "$B" tap com.apple.Safari --follow-helpers --gain 0.5 --start handoff --exit handoff --seconds 30 < /dev/null \
    | grep -E 'tapping|aggregate .* on|rebuild|FAIL|error'
ask "After each switch: back at half volume? Any full-volume leak or long silence? (or 'no second device')"

say_step "6. Crash safety (spike 6)"
echo "10 s quiet, then the spike is killed — Safari should return to normal volume."
"$B" tap com.apple.Safari --follow-helpers --gain 0.3 < /dev/null >/dev/null 2>&1 & P=$!
sleep 10; kill -9 $P; echo "killed"; sleep 5
ask "Did Safari return to normal volume quickly after the kill?"

say_step "7. Alert sounds (spike 7)"
"$B" list --watch > /tmp/silens-watch.log 2>&1 & W=$!
sleep 1.5; osascript -e 'beep'; sleep 2; kill $W 2>/dev/null
grep -E '▶|■' /tmp/silens-watch.log | tee -a "$LOG"

say_step "8. Sandbox (spike 8) — skipped on 15 (not needed for v1)"

print -P "\n%BDone.%b Send back: $LOG (and the prompt screenshot)."
