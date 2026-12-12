#!/bin/bash
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DD=/tmp/vault-dd
OUT="$REPO/reports/phase1/simulator"
BUNDLE=com.deechiang.ScreenshotVault
mkdir -p "$OUT"

# Everything this script prints is server-bound: redact the simulator UDID and
# host paths from streamed command output so stdout stays aggregate-only.
redact() {
  perl -pe '
    s/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/<sim-device>/g;
    s#/(Users|private|var/folders|Volumes)/\S*#<local-path>#g;
    s#/tmp/\S*#<local-path>#g;
    s#[\w./-]+\.(?:png|jpe?g|heic)\b#<image>#gi;
    s#[\w./-]+\.sqlite(?:-wal|-shm)?\b#<db>#gi;
    s/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/<email>/g;
  ' /dev/stdin
}
# One simulator gate at a time (docs/team/PARALLEL.md): concurrent runs erase/boot
# the same UDID and fail with LaunchdSimError 133.
LOCK="$REPO/.locks/sim_gate.lock"
mkdir -p "$REPO/.locks"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "error: another sim gate is running ($LOCK); wait for it to finish" >&2
  exit 1
fi
# The vault DB holds filenames and OCR text; query it in a temp dir, never in reports/.
DBTMP=$(mktemp -d /tmp/vault-gate.XXXXXX)
trap 'rm -rf "$DBTMP"; rmdir "$LOCK" 2>/dev/null || true' EXIT

UDID=$(xcrun simctl list devices available | grep -E "iPhone 16 Pro \(" | grep -oE '[0-9A-F-]{36}' | head -1)
[ -n "$UDID" ] || { echo "no iPhone 16 Pro simulator" >&2; exit 1; }
echo "device: iPhone 16 Pro simulator"

xcrun simctl shutdown "$UDID" 2>&1 | redact 2>/dev/null || true
xcrun simctl erase "$UDID" 2>&1 | redact
xcrun simctl boot "$UDID" 2>&1 | redact
xcrun simctl bootstatus "$UDID" -b 2>&1 | redact >/dev/null

xcrun simctl addmedia "$UDID" "$REPO"/samples/duolingo/*.PNG 2>&1 | redact
echo "added media"

cd "$REPO/ios"
xcodebuild -project ScreenshotVault.xcodeproj -scheme ScreenshotVault \
  -destination "id=$UDID" -derivedDataPath "$DD" build 2>&1 | tail -3 | redact

APP="$DD/Build/Products/Debug-iphonesimulator/ScreenshotVault.app"
{ xcrun simctl install "$UDID" "$APP" 2>&1 | redact; } || { sleep 3; xcrun simctl install "$UDID" "$APP" 2>&1 | redact; }
xcrun simctl launch "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null
sleep 4
xcrun simctl terminate "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null || true
xcrun simctl privacy "$UDID" grant photos "$BUNDLE" 2>&1 | redact
# simctl writes auth_version 1, which iOS 18 tccd still treats as unset; bump it.
xcrun simctl shutdown "$UDID" 2>&1 | redact
TCC=~/Library/Developer/CoreSimulator/Devices/"$UDID"/data/Library/TCC/TCC.db
sqlite3 "$TCC" "update access set auth_version=2, auth_value=2 where client='$BUNDLE' and service like 'kTCCServicePhotos%';" 2>&1 | redact
xcrun simctl boot "$UDID" 2>&1 | redact
xcrun simctl bootstatus "$UDID" -b 2>&1 | redact >/dev/null

rm -f "$OUT/gate.json" "$OUT/app-screenshot.png"
# Remove DB copies left by earlier scripts that retained them.
rm -f "$OUT/vault.sqlite"*
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" -gate 2>&1 | redact

DATA=""
for _ in $(seq 1 30); do
  DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null || true)
  [ -n "$DATA" ] && break
  sleep 1
done
[ -n "$DATA" ] || { echo "error: app data container not found" >&2; exit 1; }
echo "container: app sandbox"

for _ in $(seq 1 150); do
  if [ -f "$DATA/Documents/gate.json" ]; then break; fi
  sleep 2
done
if [ ! -f "$DATA/Documents/gate.json" ]; then
  echo "error: gate.json did not appear within 300s; app may still be scanning" >&2
  xcrun simctl io "$UDID" screenshot "$OUT/app-screenshot.png" 2>&1 | redact || true
  exit 1
fi
sleep 2
xcrun simctl io "$UDID" screenshot "$OUT/app-screenshot.png" 2>&1 | redact
cp "$DATA/Documents/gate.json" "$OUT/gate.json" 2>&1 | redact
cp "$DATA/Library/Application Support/ScreenshotVault/vault.sqlite" "$DBTMP/vault.sqlite" 2>&1 | redact
cp "$DATA/Library/Application Support/ScreenshotVault/vault.sqlite-wal" "$DBTMP/vault.sqlite-wal" 2>/dev/null || true
sqlite3 "$DBTMP/vault.sqlite" "PRAGMA wal_checkpoint(FULL);" >/dev/null 2>&1 || true

echo "== gate.json =="
cat "$OUT/gate.json"
echo
echo "== sqlite =="
sqlite3 "$DBTMP/vault.sqlite" "select 'assets', count(*), sum(state='indexed'), sum(state='failed') from asset; select 'lines', count(*) from ocr_line; select 'duolingo_assets', count(distinct asset_id) from search_fts where search_fts match 'duolingo*';"
if grep -q '"indexed" : 23' "$OUT/gate.json" && grep -q '"searchHits" : 23' "$OUT/gate.json"; then
  echo "GATE PASS"
else
  echo "GATE FAIL"
  exit 1
fi
echo "DONE"
