#!/bin/bash
# Stage B1 + C1 data-layer harness. Compiles the app's Data sources for macOS (no
# PhotoKit, Vision, or SwiftUI) and asserts schema, correction persistence,
# per-app precedence, card snapshots, review ordering, card CRUD, and usefulness parity with the Python reference.
# Synthetic fixtures only; output is aggregate pass/fail plus closed-vocabulary
# reason names and scores.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d /tmp/stageb1-harness.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

swiftc -swift-version 5 -o "$WORK/harness" \
  "$REPO/ios/ScreenshotVault/Data/Models.swift" \
  "$REPO/ios/ScreenshotVault/Data/VaultDatabase.swift" \
  "$REPO/ios/ScreenshotVault/Data/SourceAppHeuristic.swift" \
  "$REPO/ios/ScreenshotVault/Data/EntityExtractor.swift" \
  "$REPO/ios/ScreenshotVault/Data/SourceAppLabel.swift" \
  "$REPO/ios/ScreenshotVault/Data/UsefulnessScorer.swift" \
  "$REPO/ios/ScreenshotVault/Data/Card.swift" \
  "$REPO/ios/ScreenshotVault/Data/Review.swift" \
  "$REPO/ios/Harness/main.swift" \
  -lsqlite3

"$WORK/harness"
