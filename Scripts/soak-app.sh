#!/bin/zsh
# Soak test for the real app (Phase 3: 24 h, no glitches, no leaks).
# Samples Silens and coreaudiod CPU / memory every minute; at the end (Ctrl-C or after HOURS),
# summarises growth and the engine's log (IO overloads, rebuilds, failures).
# Usage: Scripts/soak-app.sh [HOURS=24]
set -uo pipefail
HOURS=${1:-24}
OUT="${0:A:h}/../build/soak/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$OUT"
CSV="$OUT/samples.csv"
START=$(date '+%Y-%m-%d %H:%M:%S')
echo "time,silens_cpu,silens_rss_mb,silens_threads,coreaudiod_cpu,coreaudiod_rss_mb" > "$CSV"
echo "→ soak for $HOURS h; samples in $CSV (Ctrl-C to stop early)"

sample() {
    local s c
    s=$(pgrep -x Silens | head -1); c=$(pgrep -x coreaudiod | head -1)
    [[ -z "$s" ]] && { echo "$(date +%H:%M:%S) Silens is not running!"; return; }
    local sl=(${=$(ps -o %cpu=,rss= -p $s)}) cl=(${=$(ps -o %cpu=,rss= -p $c)})
    local threads=$(ps -M -p $s | tail -n +2 | wc -l | tr -d ' ')
    printf "%s,%s,%.1f,%s,%s,%.1f\n" "$(date +%H:%M:%S)" "${sl[1]}" "$((sl[2] / 1024.0))" "$threads" \
        "${cl[1]}" "$((cl[2] / 1024.0))" >> "$CSV"
}

summary() {
    echo "\n── summary ($START → $(date '+%H:%M:%S'))"
    python3 - "$CSV" <<'PY'
import csv, sys
rows = list(csv.DictReader(open(sys.argv[1])))
if len(rows) < 2: print("not enough samples"); sys.exit()
def col(k): return [float(r[k]) for r in rows]
for k, label in [("silens_rss_mb", "Silens memory MB"), ("coreaudiod_rss_mb", "coreaudiod memory MB"),
                 ("silens_threads", "Silens threads")]:
    v = col(k); print(f"{label:22} start {v[0]:7.1f}  end {v[-1]:7.1f}  max {max(v):7.1f}  growth {v[-1]-v[0]:+.1f}")
for k, label in [("silens_cpu", "Silens CPU %"), ("coreaudiod_cpu", "coreaudiod CPU %")]:
    v = col(k); print(f"{label:22} mean {sum(v)/len(v):6.2f}  max {max(v):6.2f}")
PY
    /usr/bin/log show --info --style compact --start "$START" --predicate 'subsystem == "cl.hint.Silens"' > "$OUT/engine.log" 2>/dev/null
    echo "IO overloads (glitches): $(grep -c 'IO overload' "$OUT/engine.log")"
    echo "rebuilds:                $(grep -c 'rebuilding' "$OUT/engine.log")"
    echo "failures:                $(grep -c 'failed' "$OUT/engine.log")"
    echo "full log: $OUT/engine.log"
    exit 0
}
trap summary INT TERM
# Idle sleep would pause the audio and the sampling: keep the Mac awake while this script runs.
caffeinate -i -w $$ &

END=$(( $(date +%s) + HOURS * 3600 ))
while (( $(date +%s) < END )); do
    sample
    sleep 60
done
summary
