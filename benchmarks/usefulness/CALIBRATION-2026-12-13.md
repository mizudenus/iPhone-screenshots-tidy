# Usefulness rules v1 — calibration against the full device corpus (2026-12-13)

Scope: does the Phase 2 usefulness score still sort real screenshots correctly now
that the on-device index is complete? Aggregate-only memo. No OCR text, filename,
asset id, entity value, or device identifier appears here or in the tool output.

**Verdict: keep v1 thresholds (keep ≥ 0.75, discard ≤ 0.35). No rule or weight
change is justified by this corpus.** One port defect is large enough to fix before
Phase 2 exit: the iOS entity extractor reports times of day as dates, which makes
the entity component near-constant and produces misleading "contains a date" copy.
That is an extraction bug in `ios/**`, not a threshold problem — owner: Iris.

## Corpus

| item | value |
|---|---|
| source | snapshot of the app's `vault.sqlite` (`devicectl` app-data copy) |
| integrity | `PRAGMA quick_check` → `ok` |
| assets | 14,979 (matches the 2026-12-13 device gate) |
| OCR lines | 547,855 |
| assets with OCR lines | 14,803 |
| assets with zero content lines | 176 |
| assets with a stored score | 13,332 (89%) — the other 1,647 were indexed before the score column existed and were never back-scored (every one of their index timestamps precedes the scored set) |
| human labels | **none** (`asset_decision` has 0 rows) |

The 23 provisional structural labels from Phase 0 key on Phase 0 asset hashes and do
not exist in this index, so all numbers below are either unlabelled distributions or
cross-tabs against **structural proxies** and the app's own independent entity layer.
No human labels were invented.

## Method and proxies

New tool `benchmarks/usefulness/calibrate.py` recomputes every feature in
`usefulness.py` over every asset (read-only on the snapshot), then emits bands,
distributions, cross-tabs, a threshold sweep, and rank statistics.

Structural proxies (layout only, disclosed, **not ground truth**):

- **thin** = content lines ≤ 3 **and** coverage < 1% → `278` assets.
- **substantive** = content lines ≥ 8 **and** coverage ≥ 3.5% → `13,928` assets.
- **middle** = everything else → `773` assets.
- **entity-bearing** = the app's own `asset_entity` rows, written by a detector that
  is independent of the score → `12,937` assets.

## Score distribution and v1 bands

| verdict | assets | share |
|---|---|---|
| keep | 11,579 | 77.3% |
| review | 3,150 | 21.0% |
| discard | 250 | 1.7% |

The score saturates: 9,176 assets (61.3%) at ≥ 0.85, 176 at exactly 0 (the
zero-content screens). Apart from those 176, only 45 assets score below 0.30. The
discard band is small because the corpus contains very little junk — 176 empty
screens plus 74 low-text screens.

On the 13,332 assets that also carry the app's stored score, the Python reference
splits 10,688 keep / 2,432 review / 212 discard (80.2 / 18.2 / 1.6%); the app's
stored bands are 11,016 / 2,114 / 202 (82.6 / 15.9 / 1.5%). The difference is
entity detection, see "Port parity".

## Feature distributions (all 14,979 assets)

| feature | p10 | p25 | p50 | p75 | p90 | p99 | max | mean |
|---|---|---|---|---|---|---|---|---|
| line_count | 12 | 23 | 34 | 44 | 57 | 114 | 340 | 35.5 |
| avg_line_length | 6.75 | 10.58 | 17.44 | 25.70 | 33.64 | 52.73 | 81.4 | 19.28 |
| coverage | 0.072 | 0.152 | 0.313 | 0.528 | 0.688 | 0.976 | 1.000 | 0.353 |
| coverage_estimated | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0.012 |
| repetition_ratio | 0 | 0 | 0.014 | 0.056 | 0.104 | 0.264 | 0.553 | 0.037 |
| dominant_line_share | 0.024 | 0.031 | 0.048 | 0.071 | 0.118 | 0.500 | 1.000 | 0.069 |
| status_share | 0 | 0 | 0.024 | 0.037 | 0.074 | 0.250 | 1.000 | 0.034 |
| keyboard_share | 0 | 0 | 0 | 0 | 0.031 | 0.133 | 0.523 | 0.010 |
| settings_share | 0 | 0 | 0 | 0 | 0 | 0 | 0.200 | 0.0003 |
| chrome_share | 0 | 0 | 0 | 0 | 0 | 0.046 | 0.333 | 0.001 |
| entity_types (Python, calendar-strict) | 0 | 0 | 0 | 1 | 1 | 2 | 4 | 0.47 |

Only 1.2% of assets fall back to the character-count coverage estimate, so the box
coverage is the real signal on this corpus. The thresholds fit the observed ranges:
`DENSE_LINES` 15 sits near p15 of line_count, `DENSE_COVERAGE` 0.20 near p33,
`LONG_LINE` 16 just below the median line length. Saturation comes from volume,
coverage and length all capping high, not from a broken component.

Reason fire rates (assets, v1, capped at 4 per asset): `dense text` 12,971,
`multi-line content` 8,148, `contains a link` 3,164, `contains a date` 2,410,
`contains an amount` 1,168, `low text coverage` 553, `mixed signals` 548,
`very little text` 473, `looks like a status bar` 263, `one line dominates` 223,
`contains an email address` 129, `repeated lines` 94, `contains a phone number` 88,
`short lines only` 50, `dense content` 32, `mostly repeated lines` 14,
`keyboard overlay with little content` 4, `settings-style list` 0,
`navigation chrome only` 0.

The rules that Phase 0 could not exercise do fire here: the status-bar rule fires on
263 assets (60 of the 250 discards, 195 reviews, 8 keeps) and the keyboard overlay on
4. The settings and chrome rules still never fire alone, which is expected: those
screens are short and land in discard on volume/coverage first.

## Cross-tabs against structural proxies

| proxy class | keep | review | discard |
|---|---|---|---|
| substantive (13,928) | 11,537 | 2,391 | **0** |
| middle (773) | 42 | 702 | 29 |
| thin (278) | **0** | 57 | 221 |
| entity-bearing (12,937) | 10,276 | 2,604 | 57 |
| no entity (2,042) | 1,303 | 546 | 193 |

Miscalibration cost, measured:

- **0 of 13,928 substantive assets land in discard**, and no thin asset lands in
  keep. The fail-safe ordering the design promised holds at v1 on real data.
- 221 of 278 thin assets (79.5%) are discarded; the remaining 57 sit in review
  (queue noise, not a loss — nothing is deleted from any band).
- 57 of 12,937 entity-bearing assets (0.44%) are discarded; all 57 are thin or
  middle by layout, none substantive.
- The review queue is 3,150 assets (21%). That is the real cost of v1: a fifth of
  the library is not auto-sorted, so the "keep" band must not be read as "only
  these are useful".

## Threshold sweep

30 combinations, full grid. `subst` = substantive assets in discard (must stay 0),
`entity` = entity-bearing assets in discard, `thin_d` / `thin_k` = thin assets in
discard / keep.

| keep | discard | keep | review | discard | subst | entity | thin_d | thin_k |
|---|---|---|---|---|---|---|---|---|
| 0.60 | 0.10 | 13,733 | 1,070 | 176 | 0 | 0 | 176 | 0 |
| 0.60 | 0.20 | 13,733 | 1,043 | 203 | 0 | 21 | 202 | 0 |
| 0.60 | 0.25 | 13,733 | 1,035 | 211 | 0 | 28 | 208 | 0 |
| 0.60 | 0.30 | 13,733 | 1,025 | 221 | 0 | 36 | 213 | 0 |
| 0.60 | 0.35 | 13,733 | 996 | 250 | 0 | 57 | 221 | 0 |
| 0.60 | 0.40 | 13,733 | 929 | 317 | 1 | 87 | 252 | 0 |
| 0.65 | 0.10 | 13,243 | 1,560 | 176 | 0 | 0 | 176 | 0 |
| 0.65 | 0.20 | 13,243 | 1,533 | 203 | 0 | 21 | 202 | 0 |
| 0.65 | 0.25 | 13,243 | 1,525 | 211 | 0 | 28 | 208 | 0 |
| 0.65 | 0.30 | 13,243 | 1,515 | 221 | 0 | 36 | 213 | 0 |
| 0.65 | 0.35 | 13,243 | 1,486 | 250 | 0 | 57 | 221 | 0 |
| 0.65 | 0.40 | 13,243 | 1,419 | 317 | 1 | 87 | 252 | 0 |
| 0.70 | 0.10 | 12,482 | 2,321 | 176 | 0 | 0 | 176 | 0 |
| 0.70 | 0.20 | 12,482 | 2,294 | 203 | 0 | 21 | 202 | 0 |
| 0.70 | 0.25 | 12,482 | 2,286 | 211 | 0 | 28 | 208 | 0 |
| 0.70 | 0.30 | 12,482 | 2,276 | 221 | 0 | 36 | 213 | 0 |
| 0.70 | 0.35 | 12,482 | 2,247 | 250 | 0 | 57 | 221 | 0 |
| 0.70 | 0.40 | 12,482 | 2,180 | 317 | 1 | 87 | 252 | 0 |
| 0.75 | 0.10 | 11,579 | 3,224 | 176 | 0 | 0 | 176 | 0 |
| 0.75 | 0.20 | 11,579 | 3,197 | 203 | 0 | 21 | 202 | 0 |
| 0.75 | 0.25 | 11,579 | 3,189 | 211 | 0 | 28 | 208 | 0 |
| 0.75 | 0.30 | 11,579 | 3,179 | 221 | 0 | 36 | 213 | 0 |
| **0.75** | **0.35** | **11,579** | **3,150** | **250** | **0** | **57** | **221** | **0** |
| 0.75 | 0.40 | 11,579 | 3,083 | 317 | 1 | 87 | 252 | 0 |
| 0.80 | 0.10 | 10,570 | 4,233 | 176 | 0 | 0 | 176 | 0 |
| 0.80 | 0.20 | 10,570 | 4,206 | 203 | 0 | 21 | 202 | 0 |
| 0.80 | 0.25 | 10,570 | 4,198 | 211 | 0 | 28 | 208 | 0 |
| 0.80 | 0.30 | 10,570 | 4,188 | 221 | 0 | 36 | 213 | 0 |
| 0.80 | 0.35 | 10,570 | 4,159 | 250 | 0 | 57 | 221 | 0 |
| 0.80 | 0.40 | 10,570 | 4,092 | 317 | 1 | 87 | 252 | 0 |

Reading it: the keep threshold only trades keep against review (13,733 → 10,570
across 0.60–0.80) and never touches the error proxies. The discard threshold is the
one with consequences: 0.40 starts discarding substantive assets (1 at every keep
value) and triples discarded entity-bearing assets (57 → 87). Nothing in the data
says 0.75 is wrong and nothing says 0.80 is better; without labels the sweep can
only bound the risk, and it does: **0.35 is the largest discard threshold that keeps
substantive assets out of discard**, and 0.75 keeps 61% of the corpus saturated at
the top either way.

## Rank separation (proxy AUC)

| comparison | AUC | positives | negatives |
|---|---|---|---|
| substantive vs thin | 0.9999 | 13,928 | 278 |
| entity-bearing vs not | 0.6158 | 12,937 | 2,042 |

The first is by construction (the score is partly volume and coverage), so read it
as "the score orders junk last", not as accuracy. The second is the useful number:
the entity layer is nearly independent of the score (AUC 0.62), i.e. entity presence
tells the score almost nothing on this corpus — because the app's detector fires on
86.4% of assets. **No macro-F1, per-class precision/recall, or accuracy against
human labels is published: no human labels exist.**

## Port parity (Python reference ↔ Swift port)

Same 13,332 stored assets, same lines:

| metric | value |
|---|---|
| exact score match (≤ 0.0005) | 27.5% |
| mean absolute delta | 0.026 |
| p95 absolute delta | 0.067 |
| max absolute delta | 0.10 |
| signed mean (Python − Swift) | −0.026 |
| verdict agreement | 97.45% |
| arithmetic rebuilt from Python features with only the entity component swapped (≤ 0.0006) | **98.1%** |

So the Swift scorer implements v1 exactly — weights, capping, repetition, noise,
rounding all match — and the whole visible gap is **entity detection**, whose
`min(1, kinds/3)` term can move a score by up to 0.10 (one full band step near a
threshold). The 2.55% band disagreement is almost entirely review → keep promotions
caused by the entity term.

## The entity layer on the device corpus

| kind | assets (app detector) | assets (Python reference) | rows (app) |
|---|---|---|---|
| date | 12,662 (84.5%) | 2,443 (16.3%) | 24,162 |
| link | 3,261 (21.8%) | 3,165 | 4,588 |
| phone | 1,240 (8.3%) | 97 (0.6%) | 2,094 |
| amount | 1,110 (7.4%) | 1,218 | 2,058 |
| email | 128 (0.9%) | 129 | 197 |

Value shapes (closed vocabulary; values never emitted):

| kind | shape | rows | share |
|---|---|---|---|
| date | time of day / datetime (contains `:`) | 17,480 | 72.3% |
| date | other | 4,203 | 17.4% |
| date | calendar date | 1,988 | 8.2% |
| date | relative/weekday word | 465 | 1.9% |
| date | clock with am/pm | 26 | 0.1% |
| phone | plain digit grouping | 2,050 | 97.9% |
| phone | with `+` prefix | 44 | 2.1% |
| amount | currency symbol | 2,026 | 98.4% |
| amount | currency code | 32 | 1.6% |
| link | scheme URL | 4,588 | 100% |

- **72.3% of `date` rows are times**, and **87.4% of date-bearing assets contain no
  calendar-shaped date at all**. `NSDataDetector`'s `.date` checking type matches
  times of day, so the status-bar clock and message timestamps fire it. The result
  is that "contains a date" is true of nearly every screenshot.
- **Phone detection fires 12.8× more often than the reference validator.** The
  Python validator requires 7–15 digits *with structure*; the Swift path appears to
  accept digit groupings that the port table in `README.md` (§Recommendation item 4)
  says to reject.
- Links and amounts behave: scheme-only URLs, symbol-first amounts, and asset counts
  within 3% of the reference for links (3,261 vs 3,165) and 9% below it for amounts
  (1,110 vs 1,218).

Consequences measured on the live data: the entity term adds a near-constant +0.03
to most scores (and up to +0.10), promoting ≈330 assets from review to keep; and in
the app's stored data `contains a date` is the *primary* reason on 495 assets and
`contains a phone number` on 33 — copy that a user would read as "this screenshot
has a date/phone number" when it usually just has a clock.

## Runtime (Python reference, 14,979 assets)

total 4.44 s, mean 0.297 ms, p95 0.704 ms, max 4.152 ms per asset (single run;
earlier runs 0.30–0.49 ms mean under different machine load). Irrelevant to the iOS
budget (Swift scoring is per asset at index time) but cheap enough to re-run on every
corpus change.

## Recommendations

1. **Keep v1 thresholds and weights.** No label evidence supports a move; the sweep
   shows no error-proxy improvement at any point, and the fail-safe invariants hold
   at 0.75 / 0.35. Do not tune thresholds against proxies.
2. **Fix entity detection in the iOS port (Iris).** Reject `.date` matches that have
   no calendar components (a time-only or weekday-only match is not a date), and
   apply the documented phone validator (7–15 digits plus structure). Then the
   reason copy and the entity term mean what they say. Expect keep to fall ~2
   percentage points and parity with Python to rise; re-run this memo's command
   afterwards to confirm.
3. **Back-scored the 1,647 pre-Stage-A assets** so every asset carries a score
   (today 11% of the library is unscored and cannot be ordered).
4. **Human labels before any future threshold move.** The honest next step is a
   stratified sample (for example 30 per band, drawn from this snapshot, labelled
   from thumbnails on-device by Vera/Atlas under the existing protocol) and a
   labelled evaluation with the same tool. Until then this memo's claims stay
   structural.
5. Nothing here changes deletion safety: the score sorts, it never deletes, and
   discard is a queue position, not an action.

## Reproduce

From the repository root (snapshot and outputs stay in gitignored `.scratch/`):

```sh
# 1. Pull an aggregate-safe snapshot of the device vault (device id stays in /tmp)
DEVICE_ID=$(cat /tmp/vaultdev)
mkdir -p .scratch/calibration
for f in vault.sqlite vault.sqlite-wal vault.sqlite-shm; do
  xcrun devicectl --quiet device copy from --device "$DEVICE_ID" \
    --domain-type appDataContainer --domain-identifier com.deechiang.ScreenshotVault \
    --source "Library/Application Support/ScreenshotVault/$f" \
    --destination ".scratch/calibration/$f"
done
sqlite3 .scratch/calibration/vault.sqlite "PRAGMA quick_check;"   # ok

# 2. Recompute everything (~10 s, read-only; prints counts only)
.venv/bin/python -m benchmarks.usefulness.calibrate \
  --db .scratch/calibration/vault.sqlite \
  --out .scratch/calibration/calibration.json

# 3. Tests
.venv/bin/python -m unittest discover -s benchmarks/usefulness -t . -q   # 17 tests OK
.venv/bin/python -m unittest discover -s phase0/tests -t . -q            # 6 tests OK

# 4. Phase 0 retrieval gate (unchanged code, re-verified)
.venv/bin/python benchmarks/recall_tokens.py --db .scratch/phase0/phase0.sqlite
# rapidocr/2x, rapidocr/raw, vision/2x, vision/raw: 115/115 each; overall 460/460
```

`pytest` is not installed in this venv (`No module named pytest`); `unittest` is the
working runner, as the benchmark README already notes.

The snapshot (`.scratch/calibration/vault.sqlite*`, ~296 MB) was **deleted after the
run**; nothing derived from it was written outside `.scratch/`.

## Limitations

- No human labels: every quality number above is a structural proxy or a
  cross-tab, and the AUCs measure ordering of proxies, not usefulness.
- The proxies reuse line count and coverage, which the score also uses; they are
  disclosed, not independent, and the entity cross-tab is the only independent
  signal here.
- The corpus is one user's library: 86% of it is text-dense, so the discard band
  is only 1.7% and the discard/thin behaviour is measured on 278 assets.
- Duplicate and near-duplicate screenshots are not modelled, on either side.
- The 23-asset Phase 0 evaluation (macro-F1 0.406) remains the only labelled-ish
  number in the repo; it is not comparable to these figures.
