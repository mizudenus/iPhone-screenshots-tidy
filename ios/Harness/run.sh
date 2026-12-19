#!/bin/bash
# Stage B1 + C1 + C2 + additive data-layer harness. Compiles the app's Data sources
# for macOS (no PhotoKit, Vision, or SwiftUI) and asserts schema, correction
# persistence, per-app precedence, card snapshots, review ordering, card CRUD,
# usefulness parity with the Python reference, the X0 Markdown/JSON export
# formatter, the X1 batch builder and its all-or-nothing temp-file writes, the
# corrected date/phone validators, v3 candidate generation against the committed
# 47-line reference fixture (entity_probe_lines.json / entity_reference_expected.json,
# read from this directory), the versioned v2/v3 entity/score re-derivation
# including the bounded constraint retry, its attempt cap, and key isolation,
# and the Phase 4 cleanup core: eligibility, the candidate query, the review
# snapshot, the interrupted-batch marker file, PhotoKit-result classification,
# fixed copy, and row removal (asset + FTS in one transaction, cards kept).
# Synthetic fixtures only; output is aggregate pass/fail plus closed-vocabulary
# reason names and scores. No card value is printed; export checks inspect keys,
# sizes, escaping, and parsed structure (C-EXPORT-7), and file-write checks report
# counts and booleans only, never a filename or path.
set -euo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
WORK=$(mktemp -d /tmp/stageb1-harness.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

swiftc -swift-version 5 -o "$WORK/harness" \
  "$REPO/ios/ScreenshotVault/Data/Models.swift" \
  "$REPO/ios/ScreenshotVault/Data/VaultDatabase.swift" \
  "$REPO/ios/ScreenshotVault/Data/SourceAppHeuristic.swift" \
  "$REPO/ios/ScreenshotVault/Data/EntityExtractor.swift" \
  "$REPO/ios/ScreenshotVault/Data/EntityRescore.swift" \
  "$REPO/ios/ScreenshotVault/Data/SourceAppLabel.swift" \
  "$REPO/ios/ScreenshotVault/Data/UsefulnessScorer.swift" \
  "$REPO/ios/ScreenshotVault/Data/Card.swift" \
  "$REPO/ios/ScreenshotVault/Data/Review.swift" \
  "$REPO/ios/ScreenshotVault/Data/ReviewTags.swift" \
  "$REPO/ios/ScreenshotVault/Data/CardExport.swift" \
  "$REPO/ios/ScreenshotVault/Data/CardExportFile.swift" \
  "$REPO/ios/ScreenshotVault/Data/ContentExport.swift" \
  "$REPO/ios/ScreenshotVault/Data/ContentExportFile.swift" \
  "$REPO/ios/ScreenshotVault/Data/Cleanup.swift" \
  "$REPO/ios/ScreenshotVault/Data/SearchSelect.swift" \
  "$REPO/ios/ScreenshotVault/Data/RecentSearches.swift" \
  "$REPO/ios/Harness/main.swift" \
  -lsqlite3

"$WORK/harness"
