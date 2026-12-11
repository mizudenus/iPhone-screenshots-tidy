#!/bin/bash
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DD=/tmp/vault-dd-soak
OUT="$REPO/reports/phase1/simulator_soak"
MEDIA=/tmp/soak-media
BUNDLE=com.deechiang.ScreenshotVault
COUNT=${COUNT:-1000}
mkdir -p "$OUT"
# The vault DB holds filenames and OCR text; query it in a temp dir, never in reports/.
DBTMP=$(mktemp -d /tmp/vault-soak.XXXXXX)
trap 'rm -rf "$DBTMP"' EXIT

UDID=$(xcrun simctl list devices available | grep -E "iPhone 16 Pro \(" | grep -oE '[0-9A-F-]{36}' | head -1)
[ -n "$UDID" ] || { echo "no iPhone 16 Pro simulator" >&2; exit 1; }
echo "device: iPhone 16 Pro simulator"

rm -rf "$MEDIA"; mkdir -p "$MEDIA"
SAMPLES=("$REPO"/samples/duolingo/*.PNG)
i=0
while [ "$i" -lt "$COUNT" ]; do
  src=${SAMPLES[$((i % ${#SAMPLES[@]}))]}
  cp "$src" "$MEDIA/$(printf 'IMG_7%04d.PNG' "$i")"
  i=$((i + 1))
done
echo "staged $COUNT media files"

xcrun simctl shutdown "$UDID" 2>/dev/null || true
xcrun simctl erase "$UDID"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl addmedia "$UDID" "$MEDIA"/*.PNG
echo "added media"

cd "$REPO/ios"
xcodebuild -project ScreenshotVault.xcodeproj -scheme ScreenshotVault \
  -destination "id=$UDID" -derivedDataPath "$DD" build 2>&1 | tail -2

APP="$DD/Build/Products/Debug-iphonesimulator/ScreenshotVault.app"
xcrun simctl install "$UDID" "$APP" || { sleep 3; xcrun simctl install "$UDID" "$APP"; }
xcrun simctl launch "$UDID" "$BUNDLE" >/dev/null
sleep 4
xcrun simctl terminate "$UDID" "$BUNDLE" 2>/dev/null || true
xcrun simctl privacy "$UDID" grant photos "$BUNDLE"
xcrun simctl shutdown "$UDID"
TCC=~/Library/Developer/CoreSimulator/Devices/"$UDID"/data/Library/TCC/TCC.db
sqlite3 "$TCC" "update access set auth_version=2, auth_value=2 where client='$BUNDLE' and service like 'kTCCServicePhotos%';"
xcrun simctl boot "$UDID"
xcrun simctl bootstatus "$UDID" -b >/dev/null

rm -f "$OUT/gate.json" "$OUT/app-screenshot.png"
# Remove DB copies left by earlier scripts that retained them.
rm -f "$OUT/vault.sqlite"*
xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" \
  -gate -gate-timeout 3600 -scan-limit "$COUNT" -ocr-concurrency 2

DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)
echo "container: app sandbox"

for _ in $(seq 1 1800); do
  if [ -f "$DATA/Documents/gate.json" ]; then break; fi
  sleep 2
done
sleep 2
xcrun simctl io "$UDID" screenshot "$OUT/app-screenshot.png"
cp "$DATA/Documents/gate.json" "$OUT/gate.json"
cp "$DATA/Library/Application Support/ScreenshotVault/vault.sqlite" "$DBTMP/vault.sqlite"
cp "$DATA/Library/Application Support/ScreenshotVault/vault.sqlite-wal" "$DBTMP/vault.sqlite-wal" 2>/dev/null || true
sqlite3 "$DBTMP/vault.sqlite" "PRAGMA wal_checkpoint(FULL);" >/dev/null 2>&1 || true

echo "== gate.json =="
cat "$OUT/gate.json"
echo
echo "== sqlite =="
sqlite3 "$DBTMP/vault.sqlite" "select 'assets', count(*), sum(state='indexed'), sum(state='failed') from asset; select 'lines', count(*) from ocr_line; select 'duolingo_assets', count(distinct asset_id) from search_fts where search_fts match 'duolingo*';"
if grep -q "\"indexed\" : $COUNT" "$OUT/gate.json" && grep -q "\"searchHits\" : $COUNT" "$OUT/gate.json"; then
  echo "SOAK PASS"
else
  echo "SOAK FAIL"
  exit 1
fi
echo "DONE"
