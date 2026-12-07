#!/bin/zsh
# Run SilensCore unit tests (Swift Testing) with JUnit output and a coverage report.
# Output: build/test-results/*.xml, build/test-results/coverage.txt
set -euo pipefail
ROOT="${0:A:h}/.."
OUT="$ROOT/build/test-results"
mkdir -p "$OUT"
cd "$ROOT/Packages/SilensCore"

swift test --enable-code-coverage --xunit-output "$OUT/silenscore.xml"

JSON=$(swift test --show-codecov-path)
python3 - "$JSON" <<'PY' | tee "$OUT/coverage.txt"
import json, sys, os
data = json.load(open(sys.argv[1]))["data"][0]
rows, tc, tt = [], 0, 0
for f in data["files"]:
    name = f["filename"]
    if "/Tests/" in name or "/.build/" in name:
        continue
    l = f["summary"]["lines"]
    rows.append((os.path.relpath(name), l["covered"], l["count"]))
    tc += l["covered"]; tt += l["count"]
for name, c, t in sorted(rows):
    print(f"{100*c/max(t,1):6.1f}%  {c:4d}/{t:<4d}  {name}")
print(f"{100*tc/max(tt,1):6.1f}%  {tc:4d}/{tt:<4d}  TOTAL (lines)")
PY
