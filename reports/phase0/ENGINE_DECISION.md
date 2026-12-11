# Phase 0 — OCR engine decision

Date: 2026-12-11
Dataset: 23 real iPhone screenshots (1125×2436) from the local sample set. Japanese
lesson content, Simplified Chinese app UI, and a Latin-brand header. All samples were
expected to match `duolingo`.

## Result

| Engine / variant | OCR contains "duolingo" | FTS retrieved | OCR failures | Median ms | p95 ms | Avg lines |
|---|---|---|---|---|---|---|
| Vision / raw | 23/23 | 23/23 | 0 | 562 | 645 | 39.3 |
| Vision / 2× | 23/23 | 23/23 | 0 | 709 | 771 | 39.7 |
| RapidOCR / raw | 23/23 | 23/23 | 0 | 730 | 896 | 27.2 |
| RapidOCR / 2× | 23/23 | 23/23 | 0 | 717 | 865 | 27.5 |

Extra search stress test: 115 content tokens sampled per engine/variant (longest
alphabetic and CJK tokens from each screenshot's own OCR text) were queried against that
engine's index. Recall was **115/115 (100%)** for all four variants, confirming FTS
indexing and retrieval work beyond the brand-name gate.

Seven additional stress queries return zero because those strings do not occur in this
screenshot set, not because indexing failed. Spanish, French, and Chinese-UI-only samples
are still missing, so cross-language recall is only partially exercised (ja + zh + en
here).

## Quality observations

- **Vision merge** recovers complete Japanese answer sentences that RapidOCR fragments
  or drops (e.g. a full sentence vs. partial kana fragments).
  It captures roughly 45 unique CJK/kana characters per image vs 29 for RapidOCR.
- **RapidOCR** produces cleaner Chinese UI lines on these screenshots and fewer
  duplicates; its per-line confidence (≈0.94) is not comparable to Vision's (≈0.69),
  so confidence is not used as a cross-engine threshold.
- **Vision merge duplicates lines** across language passes (the same on-screen line is
  emitted by more than one language pass). Recall is unaffected, but detail-screen
  display needs a fuzzy, near-bounding-box dedupe before production polish.
- **2× upscale/contrast gives no recall gain** and costs ~26% more Vision latency.
  Screenshots are already high-resolution; preprocessing should be a conditional retry,
  not the default.

## Decision

1. **iOS production default: Apple Vision on the raw image**, merged passes for
   Latin, zh-Hans, and ja-JP. Native, no model assets, ~0.6 s/image on this Mac.
2. **No 2× preprocessing by default.** Retry with preprocessing only for small images
   or when line coverage is abnormally low.
3. **RapidOCR is not bundled in v1.** Keep it in the Python lab as an offline fallback
   for zero-result re-indexing and as a second opinion on hard screenshots.
4. **PaddleOCR/VLM stay optional**, only if a future language set fails the gate.
5. **Confidence is not a gate.** Use recovery + retrieval; revisit calibration later.
6. **Fix fuzzy dedupe of merged Vision lines before the detail screen ships.**
7. **Expand the benchmark** to 50–100 screenshots including es/fr and native Chinese UI
   when available; the current 23 satisfy the Duolingo gate but not the full matrix.

## Phase 1 entry

Proceed to the iOS MVP: PhotoKit screenshots-only ingestion, incremental Vision OCR,
SQLite FTS5 search, and a searchable library UI. Exit criteria remain 1,000 screenshots
indexed, search under 30 ms, the Duolingo query passing on-device, and failed assets
visible and retryable.

Evidence: gate summary produced by the Phase 0 harness. Detailed per-image artifacts are
retained locally under the gitignored scratch area and are not committed.

Privacy note: this memo records aggregate counts, latencies, and pass/fail only; verbatim
OCR text, sample filenames, and local paths are intentionally omitted.
