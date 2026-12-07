#!/bin/zsh
# Long listening run (spikes 1 & 11). Usage: Scripts/soak.sh drift-off   (or drift-on) [minutes, default 30]
set -u
cd "${0:A:h}/.."
MODE=${1:-drift-off}; MIN=${2:-30}
FLAGS=(); [[ $MODE == drift-off ]] && FLAGS=(--no-drift)
LOG="$PWD/logs/soak-$MODE.log"; mkdir -p logs
echo "Soak $MODE for $MIN min → $LOG"
echo "Keep Firefox playing. Note any click/crackle/dropout/echo + rough time. Don't press Ctrl-C; it stops by itself."
.build/release/spike tap org.mozilla.firefox --gain 0.7 $FLAGS --start handoff --exit handoff --seconds $((MIN*60)) < /dev/null > "$LOG" 2>&1 &
P=$!
sleep 2
grep -E 'tapping|aggregate .* on|no audio process|error' "$LOG"
while kill -0 $P 2>/dev/null; do
  sleep 60
  L=$(grep 'callbacks/s' "$LOG" | tail -1 | cut -c1-110)
  echo "$(date +%H:%M) ${L}"
done
echo "Done. Overload seconds: $(grep -c 'overloads [1-9]' "$LOG" 2>/dev/null)"
