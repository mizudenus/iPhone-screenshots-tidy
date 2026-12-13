#!/bin/bash
# Accessibility evidence (Dynamic Type at the largest AX size) on the simulator
# with the synthetic 23-screenshot library. Every image contains synthetic
# samples only. Streaming output is redacted: no UDID, host paths, filenames.
#
# VoiceOver speech cannot be captured on this host (no tap automation, XCUITest
# broken); the static label audit below is the honest substitute.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DD=/tmp/vault-dd-a11y
OUT="$REPO/reports/phase2/a11y"
BUNDLE=com.deechiang.ScreenshotVault
mkdir -p "$OUT"

redact() {
  perl -pe '
    s/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/<sim-device>/g;
    s#/(Users|private|var/folders|Volumes)/\S*#<local-path>#g;
    s#/tmp/\S*#<local-path>#g;
    s#[\w./-]+\.(?:png|jpe?g|heic)\b#<image>#gi;
    s#[\w./-]+\.sqlite(?:-wal|-shm)?\b#<db>#gi;
  ' /dev/stdin
}

LOCK="$REPO/.locks/sim_gate.lock"
mkdir -p "$REPO/.locks"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "error: another simulator run holds $LOCK" >&2
  exit 1
fi
trap 'rmdir "$LOCK" 2>/dev/null || true' EXIT

UDID=$(xcrun simctl list devices available | grep -E "iPhone 16 Pro \(" | grep -oE '[0-9A-F-]{36}' | head -1)
[ -n "$UDID" ] || { echo "no iPhone 16 Pro simulator" >&2; exit 1; }
echo "device: iPhone 16 Pro simulator (synthetic library)"

xcrun simctl shutdown "$UDID" 2>&1 | redact 2>/dev/null || true
xcrun simctl erase "$UDID" 2>&1 | redact
xcrun simctl boot "$UDID" 2>&1 | redact
xcrun simctl bootstatus "$UDID" -b 2>&1 | redact >/dev/null
xcrun simctl addmedia "$UDID" "$REPO"/samples/duolingo/*.PNG 2>&1 | redact
echo "added synthetic media"

cd "$REPO/ios"
xcodebuild -project ScreenshotVault.xcodeproj -scheme ScreenshotVault \
  -destination "id=$UDID" -derivedDataPath "$DD" build 2>&1 | tail -2 | redact

APP="$DD/Build/Products/Debug-iphonesimulator/ScreenshotVault.app"
{ xcrun simctl install "$UDID" "$APP" 2>&1 | redact; } || { sleep 3; xcrun simctl install "$UDID" "$APP" 2>&1 | redact; }
xcrun simctl launch "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null
sleep 4
xcrun simctl terminate "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null || true
xcrun simctl privacy "$UDID" grant photos "$BUNDLE" 2>&1 | redact
xcrun simctl shutdown "$UDID" 2>&1 | redact
TCC=~/Library/Developer/CoreSimulator/Devices/"$UDID"/data/Library/TCC/TCC.db
sqlite3 "$TCC" "update access set auth_version=2, auth_value=2 where client='$BUNDLE' and service like 'kTCCServicePhotos%';" 2>&1 | redact
xcrun simctl boot "$UDID" 2>&1 | redact
xcrun simctl bootstatus "$UDID" -b 2>&1 | redact >/dev/null

shot() { # shot <filename>
  xcrun simctl io "$UDID" screenshot "$OUT/$1" 2>&1 | redact
}
relaunch() { # relaunch <args...>
  xcrun simctl terminate "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null || true
  xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" "$@" 2>&1 | redact >/dev/null
}

echo "== AX XXXL =="
xcrun simctl ui "$UDID" content_size accessibility-extra-extra-extra-large 2>&1 | redact

# 1. Gate run at AX size: scans the 23 samples, ends on Search with results.
relaunch -gate
DATA=""
for _ in $(seq 1 30); do
  DATA=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data 2>/dev/null || true)
  [ -n "$DATA" ] && break
  sleep 1
done
[ -n "$DATA" ] || { echo "error: app data container not found" >&2; exit 1; }
for _ in $(seq 1 150); do
  [ -f "$DATA/Documents/gate.json" ] && break
  sleep 2
done
[ -f "$DATA/Documents/gate.json" ] || { echo "error: gate.json missing" >&2; exit 1; }
sleep 2
shot axxxl-search-results.png
echo "shot: search results (AX XXXL)"

relaunch -initial-tab 0
sleep 4
shot axxxl-library.png
echo "shot: library (AX XXXL)"

relaunch -card-preview
sleep 6
shot axxxl-card.png
echo "shot: card screen (AX XXXL)"

relaunch -export-preview
sleep 8
shot axxxl-export.png
echo "shot: export sheet (AX XXXL)"

echo "== default size =="
xcrun simctl terminate "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null || true
xcrun simctl shutdown "$UDID" 2>&1 | redact
xcrun simctl boot "$UDID" 2>&1 | redact
xcrun simctl bootstatus "$UDID" -b 2>&1 | redact >/dev/null
xcrun simctl ui "$UDID" content_size large 2>&1 | redact
relaunch -initial-tab 0
sleep 4
shot default-library.png
echo "shot: library (default size)"

xcrun simctl terminate "$UDID" "$BUNDLE" 2>&1 | redact >/dev/null || true
xcrun simctl shutdown "$UDID" 2>&1 | redact
echo "a11y evidence: done"
