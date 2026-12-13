#!/bin/bash
# Build the throwaway C-SEM-6 probe. Nothing is added to the app target.
# Outputs go to a git-ignored scratch dir; the repo keeps only source.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${OUT:-$HERE/../../../.scratch/semantic-probe}"
mkdir -p "$OUT"

SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"

echo "== macOS host probe (first signal) =="
swiftc -O "$HERE/NLProbe.swift" -o "$OUT/nlprobe_mac"
echo "built $OUT/nlprobe_mac"

echo "== iOS simulator probe (arm64, deployment target 18.0) =="
xcrun -sdk iphonesimulator swiftc \
  -target arm64-apple-ios18.0-simulator \
  -sdk "$SDK" -O "$HERE/NLProbe.swift" -o "$OUT/nlprobe_sim"
codesign -s - -f "$OUT/nlprobe_sim" >/dev/null 2>&1
echo "built $OUT/nlprobe_sim (ad-hoc signed, no entitlements)"

echo "run: xcrun simctl spawn booted $OUT/nlprobe_sim inspect"
