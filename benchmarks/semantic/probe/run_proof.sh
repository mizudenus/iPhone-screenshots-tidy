#!/bin/bash
# Reproduce the C-SEM-6 runtime evidence: availability, trace, control,
# cross-run equality, paraphrase eval. Aggregate output only; OCR text and
# vector components never reach stdout.
#
# Usage: bash run_proof.sh [SIM_UDID]   (defaults to the booted simulator)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
OUT="${OUT:-$HERE/../../../.scratch/semantic-probe}"
mkdir -p "$OUT/trace"
PY="$REPO/.venv/bin/python"
SIM="${1:-$(xcrun simctl list devices booted | awk '/iOS/ {getline; print $0}' | grep -oE '[0-9A-F-]{36}' | head -1)}"

bash "$HERE/build_probe.sh" >/dev/null
MAC="$OUT/nlprobe_mac"
SIMBIN="$OUT/nlprobe_sim"

echo "== 1. availability on the host =="
"$MAC" inspect > "$OUT/inspect-mac.txt" 2>&1
grep -E "^SENT_AVAILABLE_|^SENT_DIMENSION_|^CTX_HAS_ASSETS_" "$OUT/inspect-mac.txt"

echo "== 2. availability on the iOS simulator runtime =="
xcrun simctl spawn "${SIM:-booted}" "$SIMBIN" inspect > "$OUT/inspect-sim.txt" 2>&1
grep -E "^OS_BUILD|^SENT_AVAILABLE_|^CTX_HAS_ASSETS_" "$OUT/inspect-sim.txt" | head -12

echo "== 3. positive control: loopback HTTP must be seen by the sampler =="
"$PY" "$HERE/trace_probe.py" --launcher host --probe "$MAC" --mode control \
  --label control-macos --out "$OUT/trace/control-macos.json" >/dev/null
grep -E "samples|connected_rows|control_hits" "$OUT/trace/control-macos.json"

echo "== 4. traced embed, two separate processes (equality + no sockets) =="
"$PY" "$HERE/trace_probe.py" --launcher host --probe "$MAC" --mode embed \
  --vec-out "$OUT/vec_a.f16" --label embed-macos-a --out "$OUT/trace/embed-a.json" >/dev/null
"$PY" "$HERE/trace_probe.py" --launcher host --probe "$MAC" --mode embed \
  --vec-out "$OUT/vec_b.f16" --label embed-macos-b --out "$OUT/trace/embed-b.json" >/dev/null
"$PY" - "$OUT" <<'EOF'
import json, struct, sys
out = sys.argv[1]
def rd(p):
    b = open(p, "rb").read()
    return struct.unpack("<%de" % (len(b) // 2), b)
a, b = rd(out + "/vec_a.f16"), rd(out + "/vec_b.f16")
for tag in ("a", "b"):
    d = json.load(open(out + "/trace/embed-%s.json" % tag))
    print(tag, "samples=%d sockets=%d non_loopback=%d load_ok=%s dim=%s" % (
        d["samples"], d["socket_rows"], d["non_loopback_connected_rows"],
        d["probe"].get("LOAD_OK"), d["probe"].get("MODEL_DIMENSION")))
print("dim=%d exact_equal=%s max_abs_diff=%s" % (len(a), a == b, max(abs(x-y) for x, y in zip(a, b))))
EOF

echo "== 5. traced embed attempt on the iOS simulator runtime =="
"$PY" "$HERE/trace_probe.py" --launcher sim --device "${SIM:-booted}" --probe "$SIMBIN" \
  --mode embed --label embed-sim --out "$OUT/trace/embed-sim.json" >/dev/null
grep -E "samples|connected_rows|LOAD_OK|exit_code" "$OUT/trace/embed-sim.json"

echo "== 6. S3-3 paraphrase eval on the host model =="
"$PY" "$HERE/../paraphrase_set.py" --out "$OUT/paraphrase.json" >/dev/null
"$MAC" eval "$OUT/paraphrase.json" > "$OUT/eval.txt" 2>&1
grep -E "^RANKS=|^HIT_AT_|^PROBES=|^P50_RANK=|^MAX_RANK=|^CANDIDATES=" "$OUT/eval.txt"

echo "== 7. storage footprint =="
mkdir -p "$OUT/vsql"
"$PY" "$HERE/../storage_model.py" --dir "$OUT/vsql" | tail -5

echo "artifacts: $OUT"
