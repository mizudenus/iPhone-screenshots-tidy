#!/bin/bash
# Physical-device gate for Screenshot Vault (Phase 1 exit evidence).
#
# Mirrors scripts/sim_gate.sh safety rules:
#   - the device is selected only through VAULT_DEVICE_ID and is never echoed
#   - only aggregate evidence leaves the device: gate.json + a sanitized log
#   - the vault DB and screenshots stay on the device
#   - one attempt, no automatic retry; failures are reported, not smoothed over
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DD=/tmp/vault-dd-device
OUT="$REPO/reports/phase1/device"
BUNDLE=com.deechiang.ScreenshotVault
# One device run at a time (docs/team/PARALLEL.md).
LOCK="$REPO/.locks/device_gate.lock"
mkdir -p "$REPO/.locks"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "error: another device gate is running ($LOCK); wait for it to finish" >&2
  exit 1
fi
COUNT=${COUNT:-1100}
GATE_TIMEOUT=${GATE_TIMEOUT:-5400}
OCR_CONCURRENCY=${OCR_CONCURRENCY:-2}
RESET_INDEX=${RESET_INDEX:-1}
DEVICE_ID=${VAULT_DEVICE_ID:-}
# Forced-failure retry test (DEBUG evidence hooks only; both default off).
MARK_PENDING=${MARK_PENDING:-0}
FAIL_INJECT=${FAIL_INJECT:-0}
RETRY_FAILED=${RETRY_FAILED:-0}
EXPECT_FAILED=${EXPECT_FAILED:-0}

usage() {
  cat <<'EOF'
Usage: scripts/device_gate.sh [--help]

Runs the capped Phase 1 gate on a physical iPhone and writes aggregate evidence to
reports/phase1/device/ (gitignored). Builds for the device, installs, launches with
DEBUG gate arguments, polls the app data container for Documents/gate.json, then
asserts the indexed count against COUNT (equality on reset runs, `>=` on resume
runs) with exactly EXPECT_FAILED failures (default 0). One attempt only: a
failure is reported, not retried.

Environment:
  VAULT_DEVICE_ID   Required. Any identifier accepted by `xcrun devicectl --device`
                    (UUID, ECID, serial, UDID, or device name). Never echoed and
                    masked out of the retained log.
  COUNT             Expected cumulative indexed screenshots and app scan limit.
                    Default 1100. Max 15000 (the full screenshot library). With
                    RESET_INDEX=0, raise COUNT progressively to resume: only
                    pending assets are OCR'd, and the gate asserts
                    `indexed >= COUNT` with `failed == 0` (the window can include
                    already-indexed assets, so the cumulative count may exceed
                    COUNT). With RESET_INDEX=1 it asserts `indexed == COUNT`.
  GATE_TIMEOUT      App-side gate timeout in seconds. Default 5400 (90 min).
  OCR_CONCURRENCY   OCR worker count passed to the app. Default 2 (allowed 1-4).
  RESET_INDEX       1 (default) clears the app's local OCR index before scanning so
                    `indexed == COUNT` is reproducible; 0 keeps the existing index
                    and resumes (index only the pending delta). Never touches Photos.
  MARK_PENDING      DEBUG evidence: return the n newest indexed assets to pending
                    before the scan (default 0, off). Never wipes the index.
  FAIL_INJECT       DEBUG evidence: fail the first n scanned assets this run
                    (default 0, off). Failures land in the `other` bucket.
  RETRY_FAILED      1 launches with `-retry-failed` (same path as the Retry
                    Failed button). Default 0, off.
  EXPECT_FAILED     Asserted `failed` count for this run (default 0). Set to the
                    FAIL_INJECT value for the injection half of the retry test.

Safety:
  - Never copies vault.sqlite, WAL files, or screenshots off the device.
  - Retains only gate.json and a sanitized log; no device name, UDID, serial,
    local path, filename, or container path is written to reports/.
  - Requires Photos access to be granted to the app on the device already
    (simctl TCC patching is simulator-only).

Exit codes: 0 PASS, 1 gate/build/copy failure, 2 usage or validation error.
EOF
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
  "") ;;
  *) echo "error: unknown argument (use --help)" >&2; exit 2 ;;
esac

if [ -z "$DEVICE_ID" ]; then
  echo "error: VAULT_DEVICE_ID is required; it is never echoed. Use --help for details." >&2
  exit 2
fi

is_int() { [[ "$1" =~ ^[0-9]+$ ]]; }
is_int "$COUNT" || { echo "error: COUNT must be an integer" >&2; exit 2; }
is_int "$GATE_TIMEOUT" || { echo "error: GATE_TIMEOUT must be an integer" >&2; exit 2; }
is_int "$OCR_CONCURRENCY" || { echo "error: OCR_CONCURRENCY must be an integer" >&2; exit 2; }
[ "$COUNT" -ge 1 ] && [ "$COUNT" -le 15000 ] || { echo "error: COUNT must be 1..15000 (cap 15000)" >&2; exit 2; }
[ "$GATE_TIMEOUT" -ge 60 ] || { echo "error: GATE_TIMEOUT must be >= 60" >&2; exit 2; }
[ "$OCR_CONCURRENCY" -ge 1 ] && [ "$OCR_CONCURRENCY" -le 4 ] || { echo "error: OCR_CONCURRENCY must be 1..4" >&2; exit 2; }
[ "$RESET_INDEX" = "0" ] || [ "$RESET_INDEX" = "1" ] || { echo "error: RESET_INDEX must be 0 or 1" >&2; exit 2; }
for v in "$MARK_PENDING" "$FAIL_INJECT" "$EXPECT_FAILED"; do
  is_int "$v" || { echo "error: MARK_PENDING, FAIL_INJECT and EXPECT_FAILED must be integers" >&2; exit 2; }
done
[ "$RETRY_FAILED" = "0" ] || [ "$RETRY_FAILED" = "1" ] || { echo "error: RETRY_FAILED must be 0 or 1" >&2; exit 2; }

command -v xcrun >/dev/null || { echo "error: xcrun not found" >&2; exit 2; }
xcrun devicectl help >/dev/null 2>&1 || { echo "error: devicectl unavailable; install Xcode device support" >&2; exit 2; }

mkdir -p "$OUT"
TMP=$(mktemp -d /tmp/vault-device.XXXXXX)
RAW="$TMP/raw.log"
trap 'rm -rf "$TMP"; rmdir "$LOCK" 2>/dev/null || true' EXIT
: > "$RAW"
LOG="$OUT/gate_run.log"
rm -f "$OUT/gate.json" "$LOG"

say() { echo "$*" | tee -a "$LOG"; }

# Sanitize raw devicectl output: strip the device id, other UUIDs, emails, host
# paths, image/DB filenames, and any Device/Name header values.
redact() {
  DEVICE_ID="$DEVICE_ID" perl -pe '
    BEGIN { $id = $ENV{DEVICE_ID} }
    s/\Q$id\E/<device>/g if length $id;
    s/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/<device-id>/g;
    s/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/<email>/g;
    s#/(Users|private|var/folders|Volumes)/\S*#<local-path>#g;
    s#/tmp/\S*#<local-path>#g;
    s#[\w./-]+\.(?:png|jpe?g|heic)\b#<image>#gi;
    s#[\w./-]+\.sqlite(?:-wal|-shm)?\b#<db>#gi;
    s/^(\s*(?:Device|Name|Hostname)\s*:).*/$1 <device>/;
  ' "$1"
}

PY=$(command -v python3 || true)
[ -n "$PY" ] || { echo "error: python3 not found (needed for evidence validation)" >&2; exit 2; }

say "device: physical iPhone"
say "count requested: $COUNT"

# --- build for device (automatic signing, derived data outside the repo) -------
say "== build =="
if ! ( cd "$REPO/ios" && xcodebuild -project ScreenshotVault.xcodeproj -scheme ScreenshotVault \
        -configuration Debug -destination 'generic/platform=iOS' \
        -derivedDataPath "$DD" -allowProvisioningUpdates build ) >>"$RAW" 2>&1; then
  echo "error: device build failed (signing or compile). Sanitized tail:" >&2
  tail -20 "$RAW" | redact /dev/stdin >&2
  say "gate: FAIL (build)"
  exit 1
fi
APP="$DD/Build/Products/Debug-iphoneos/ScreenshotVault.app"
[ -d "$APP" ] || { echo "error: build product missing" >&2; say "gate: FAIL (build product)"; exit 1; }
say "build: OK"

# --- install + launch ----------------------------------------------------------
say "== install =="
if ! xcrun devicectl --quiet device install app --device "$DEVICE_ID" "$APP" >>"$RAW" 2>&1; then
  echo "error: install failed. Sanitized tail:" >&2
  tail -20 "$RAW" | redact /dev/stdin >&2
  say "gate: FAIL (install)"
  exit 1
fi
say "install: OK"

# Remember any gate.json left from an earlier run; the collected report must be
# strictly newer, so a stale file can never pass as this run's evidence.
PREV_DATE=""
if xcrun devicectl --quiet device copy from --device "$DEVICE_ID" \
      --domain-type appDataContainer --domain-identifier "$BUNDLE" \
      --source Documents/gate.json --destination "$TMP/prev-gate.json" >>"$RAW" 2>&1; then
  PREV_DATE=$("$PY" -c 'import json, sys
try:
    print(json.load(open(sys.argv[1])).get("date", ""))
except Exception:
    print("")' "$TMP/prev-gate.json")
fi

START_ISO=$("$PY" -c 'import datetime as d;print(d.datetime.now(d.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')
say "== launch (gate arguments) =="
LAUNCH_ARGS=(-gate -gate-timeout "$GATE_TIMEOUT" -scan-limit "$COUNT" \
             -ocr-concurrency "$OCR_CONCURRENCY")
[ "$RESET_INDEX" = "1" ] && LAUNCH_ARGS+=(-reset-index)
[ "$MARK_PENDING" -gt 0 ] && LAUNCH_ARGS+=(-mark-pending "$MARK_PENDING")
[ "$FAIL_INJECT" -gt 0 ] && LAUNCH_ARGS+=(-fail-inject "$FAIL_INJECT")
[ "$RETRY_FAILED" = "1" ] && LAUNCH_ARGS+=(-retry-failed)
if ! xcrun devicectl --quiet device process launch --device "$DEVICE_ID" \
      --terminate-existing "$BUNDLE" -- "${LAUNCH_ARGS[@]}" >>"$RAW" 2>&1; then
  echo "error: launch failed. Sanitized tail:" >&2
  tail -20 "$RAW" | redact /dev/stdin >&2
  say "gate: FAIL (launch)"
  exit 1
fi
say "launch: OK"

# --- poll for a fresh Documents/gate.json -------------------------------------
# Only gate.json is fetched; the vault DB and photos stay on the device.
DEADLINE=$(( $(date +%s) + GATE_TIMEOUT + 600 ))
COPIED=0
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  if xcrun devicectl --quiet device copy from --device "$DEVICE_ID" \
        --domain-type appDataContainer --domain-identifier "$BUNDLE" \
        --source Documents/gate.json --destination "$TMP/gate.json" >>"$RAW" 2>&1 \
     && [ -s "$TMP/gate.json" ]; then
    if "$PY" - "$TMP/gate.json" "$START_ISO" "$PREV_DATE" <<'PY'
import datetime as dt, json, sys
gate, start, prev = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    d = json.load(open(gate))
    t = dt.datetime.strptime(d["date"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
    s = dt.datetime.strptime(start, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
except Exception:
    sys.exit(1)
if prev and d["date"] <= prev:
    sys.exit(1)
sys.exit(0 if t >= s - dt.timedelta(seconds=15) else 1)
PY
    then
      cp "$TMP/gate.json" "$OUT/gate.json"
      COPIED=1
      break
    fi
  fi
  sleep 15
done

if [ "$COPIED" -ne 1 ]; then
  echo "error: gate.json did not appear within $((GATE_TIMEOUT + 600))s (or was stale)" >&2
  say "gate: FAIL (no fresh gate.json; app may still be scanning or Photos access is denied)"
  exit 1
fi
say "evidence: gate.json + sanitized log only"

# --- aggregate summary + assertion -------------------------------------------
SUMMARY=$("$PY" - "$OUT/gate.json" "$COUNT" "$RESET_INDEX" "$EXPECT_FAILED" <<'PY'
import json, sys
g = json.load(open(sys.argv[1]))
count = int(sys.argv[2])
reset = int(sys.argv[3])
expect_failed = int(sys.argv[4])
lat = g.get("latencyMs") or {}
p95 = [v["p95"] for v in lat.values() if isinstance(v, dict) and "p95" in v]
p50 = [v["p50"] for v in lat.values() if isinstance(v, dict) and "p50" in v]
backup = g.get("backupExcluded", "absent")
indexed = g.get("indexed") or 0
# Reset runs recreate the index, so indexed must equal the cap. Resume runs
# (RESET_INDEX=0) keep the existing index and require the cap to be covered;
# failed assets count toward coverage so the forced-failure injection run can
# assert its own state (EXPECT_FAILED).
failed = g.get("failed") or 0
ok = (indexed == count) if reset else (indexed + failed >= count)
ok = ok and failed == expect_failed
print(f"scanState {g.get('scanState')}")
print(f"total {g.get('total')} indexed {g.get('indexed')} failed {g.get('failed')} "
      f"pending {g.get('pending')} lines {g.get('lines')}")
print(f"searchHits {g.get('searchHits')}")
print(f"backupExcluded {str(backup).lower() if isinstance(backup, bool) else backup}")
for key in ("failBuckets", "failDomains", "failCodes", "failProbe"):
    if key in g:
        print(f"{key} {json.dumps(g[key], sort_keys=True)}")
for key in ("failCloud", "fallbackAttempted", "fallbackSucceeded", "freeDiskGB"):
    if key in g:
        print(f"{key} {g[key]}")
if p50:
    print(f"p50 max {max(p50):.3f} ms over {len(p50)} fixed queries")
if p95:
    print(f"p95 max {max(p95):.3f} ms over {len(p95)} fixed queries")
print(f"result {'PASS' if ok else 'FAIL'}")
sys.exit(0 if ok else 1)
PY
) && RC=0 || RC=$?

printf '%s\n' "$SUMMARY" | tee -a "$LOG"

# Defense in depth: the retained log must not carry identifiers or paths.
if grep -Eq '/Users/|/private/|/var/folders/|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' "$LOG"; then
  echo "error: evidence sanitization check failed; log not retained" >&2
  rm -f "$LOG" "$OUT/gate.json"
  exit 1
fi

if [ "$RC" -ne 0 ]; then
  echo "GATE FAIL"
  exit 1
fi
echo "GATE PASS"
