#!/bin/zsh
# Run SilensCore unit tests (Swift Testing) with JUnit output and a coverage report.
# Output: build/test-results/*.xml, build/test-results/coverage.txt
set -euo pipefail
ROOT="${0:A:h}/.."
OUT="$ROOT/build/test-results"
mkdir -p "$OUT"
cd "$ROOT/Packages/SilensCore"

# Stale raw profiles from earlier runs would skew the merge.
CODECOV_DIR=$(dirname "$(swift test --show-codecov-path)")
rm -rf "$CODECOV_DIR"

# Warnings are errors (not in Package.swift: see the note there).
swift test --enable-code-coverage --xunit-output "$OUT/silenscore.xml" -Xswiftc -warnings-as-errors

# One test bundle per module: SwiftPM's own JSON covers only one of them, so export across all bundles.
BIN_DIR=$(swift build --show-bin-path)
OBJECTS=()
for bundle in "$BIN_DIR"/*Tests.xctest; do
    OBJECTS+=(-object "$bundle/Contents/MacOS/${${bundle:t}%.xctest}")
done
JSON="$OUT/coverage.json"
xcrun llvm-cov export -format=text -summary-only -instr-profile "$CODECOV_DIR/default.profdata" \
    "${OBJECTS[@]:1}" > "$JSON"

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
