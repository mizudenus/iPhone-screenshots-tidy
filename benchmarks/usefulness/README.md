# Phase 2 usefulness rules v1 + entity extraction (local evaluation)

Deterministic, on-device rules that sort a screenshot into **keep / review / discard**
with generic, user-showable reasons, plus an independent entity extractor
(link / email / phone / date / amount). This directory is the Python reference
implementation and its evaluation harness; Iris ports the rules to Swift for
Phase 2. See `DEV_PLAN.md` §7.1 (Stage A) and §8 (the score only sorts — it never
deletes).

Status: **needs-review**. Rules and harness are complete and measured. The v1
thresholds survived calibration against the real 14,979-asset device corpus
(`CALIBRATION-2026-12-13.md`): keep v1, no threshold change; the open item is the
iOS entity extractor reporting times of day as dates. The 23-sample label set below
is provisional and still needs human review; the device corpus has no human labels.

## Privacy contract

- Runs read-only against the Phase 0 index (`file:...?mode=ro`). No image, Photos
  database, or vault DB is opened.
- Standard output and the JSON report contain only counts, rates, scores, and
  reason strings from a closed vocabulary. OCR text, filenames, asset ids, and
  device identifiers are never printed.
- Labels live in gitignored `.scratch/usefulness/labels.json`; the tools refuse to
  write labels or reports anywhere inside the repo except a `.scratch/` directory.
- Entity `raw` spans are kept only for local validation and are excluded from
  `repr` so a stray debug print cannot leak text.

## Rule list (v1)

Content lines = OCR lines containing at least one letter or digit. "Effective
length" counts Latin/digit characters as 1 and CJK/kana/hangul as 2, because a
three-glyph CJK line is real content, not a three-character stub (the Phase 0
corpus is 54% CJK-containing lines; median visible length is 3).

| Signal | Definition | Normalised subscore | Weight |
|---|---|---|---|
| volume | content line count | `min(1, n / 15)` | 0.22 |
| length | mean effective line length | `min(1, avg / 16)` | 0.16 |
| coverage | Σ bbox `w*h` (normalised), capped at 1 | `min(1, coverage / 0.20)`; falls back to `chars / 4000` when <50% of lines carry boxes | 0.22 |
| entities | validated kinds present (0–5) | `min(1, kinds / 3)` | 0.10 |
| repetition | `1 - distinct/total` after punctuation strip | `max(0, 1 - repetition / 0.50)` | 0.10 |
| noise | max of status / settings / keyboard / chrome penalties | `1 - noise_penalty` | 0.20 |

`score = Σ weight × subscore`, clamped to [0, 1]. Weights sum to 1.0.

Noise penalties (share is over content lines):

| Noise | Detection | Penalty |
|---|---|---|
| status bar | exact clock (`9:41`), percent, LTE/5G/Wi-Fi, battery/charging lines | `min(1, share / 0.5)` |
| settings list | exact iOS settings vocabulary (`Settings`, `Privacy`, `Bluetooth`, …) | `min(1, share / 0.5)` |
| keyboard | key tokens (`q`…`m`, `space`, `return`, `123`) or single **ASCII** letters; overlay = share ≥ 0.30 **and** ≤ 4 non-key lines above y = 0.60 | overlay → 1.0; otherwise `min(1, share / 0.6) × 0.4` |
| chrome | exact `cancel`/`done`/`next`/… tokens | `min(1, share / 0.8) × 0.5` |

Verdicts: `keep` ≥ **0.75**, `discard` ≤ **0.35**, else `review`. A screen with zero
content lines is `discard` at 0.0 (early return).

Reason strings (closed set, at most 4, verdict-explaining order — never raw text):
`dense text`, `multi-line content`, `dense content`, `short lines only`,
`very little text`, `low text coverage`, `mostly repeated lines`, `repeated lines`,
`one line dominates`, `looks like a status bar`,
`keyboard overlay with little content`, `settings-style list`,
`navigation chrome only`, `contains a link`, `contains an email address`,
`contains a phone number`, `contains a date`, `contains an amount`, `mixed signals`.

Thresholds are a v1 default chosen a priori (keep demands solid volume, length,
and coverage; borderline screens go to `review`, matching Stage A design). They
are **not** fitted to the 23 labels.

## Labelled set and label protocol

`label_helper.py` prints an opaque id (`A01`…, sorted by asset hash so content
order is hidden) plus a **layout-only** fingerprint: content lines, coverage %,
top/bottom/mid band counts, min/max line centre, largest vertical gap, distinct
indents, median/max line height, max line width. No OCR text and no filenames.
`--assign A03=keep …` writes `.scratch/usefulness/labels.json` keyed by local
asset id; `--export-map` can write the local id→path map for a human pass and
must stay in `.scratch/`.

Adjudication rubric used (structural, layout-only): **keep** = wide multi-block
content (max width ≥ 70% of screen, ≥ 32 lines, coverage ≥ 14%); **review** =
narrow (< 50% width) or sparse (< 32 lines, max gap > 20%, coverage < 14%);
**discard** = the lowest-density outlier (30 lines, 11.6% coverage, 32% width).

Result: **15 keep / 7 review / 1 discard** over the 23 Phase 0 samples.

Caveats, stated plainly:

- These are **provisional structural labels**, not human content review. AGENTS.md
  forbids opening screenshots or OCR text in model context, so the labels were
  adjudicated from geometry alone. Vera/Atlas should redo them from the thumbnails
  on-device before trusting per-class numbers.
- The Phase 0 corpus is 23 screens from a single app (Duolingo) with no settings,
  keyboard, near-empty, or entity-bearing screens, so it cannot exercise most of
  the rules. Device-corpus calibration is required.
- Line count and coverage appear in both the fingerprint and the rules (disclosed).
  Max width and vertical gap are label-only signals, keeping the instruments
  partly independent.

## Measured results — Vision/raw, 23 assets, 903 OCR lines

Command and output are in "Reproduce" below. Score range 0.687–0.790 (median
0.758); 21 assets fall in 0.70–0.80 and 2 in 0.60–0.70. The spread is only 0.103:
volume saturates (every sample has ≥ 27 lines ≥ `DENSE_LINES` 15), so coverage
(11.6–20.7%) and length drive the ranking.

| class | precision | recall | F1 | n |
|---|---|---|---|---|
| keep | 0.818 | 0.600 | 0.692 | 15 |
| review | 0.417 | 0.714 | 0.526 | 7 |
| discard | 0.000 | 0.000 | 0.000 | 1 |

macro-F1 **0.406**, accuracy **0.609**. Confusion (rows = true):

| true \ pred | keep | review | discard |
|---|---|---|---|
| keep | 9 | 6 | 0 |
| review | 2 | 5 | 0 |
| discard | 0 | 1 | 0 |

Predicted counts: 11 keep / 12 review / 0 discard. The rules never discard on this
corpus — the safety-preferred failure mode (DEV_PLAN §7.1: high precision on
"not useful"), but also evidence that the discard band is uncalibrated.

Mean signals by true class:

| class | lines | eff. length | coverage | repetition | status | keyboard |
|---|---|---|---|---|---|---|
| keep | 40.6 | 6.24 | 0.172 | 0.034 | 0.025 | 0.019 |
| review | 36.4 | 5.65 | 0.154 | 0.021 | 0.028 | 0.011 |
| discard | 30.0 | 5.30 | 0.116 | 0.000 | 0.033 | 0.000 |

Reason fire rates: `dense text` 23/23; no negative reason fired because the corpus
contains no status-bar-only, keyboard, settings, or near-empty screens. Runtime:
total **3.747 ms**, mean **0.163 ms**, p95 **0.189 ms**, max **0.308 ms** per asset
(Python, 23 assets; total ranged 3.7–6.9 ms across runs; scores are deterministic,
runtime is not).

## Entity extraction

Extraction patterns are permissive; every candidate passes an independent strict
validator (URL parser + host/TLD checks, email address parser, phone digit/structure
rules, calendar date check, Decimal amount parse). Cross-engine agreement is the
second precision proxy.

Real corpus (Vision/raw and RapidOCR raw): **zero candidates for all five kinds** —
the language-study screens contain no links, emails, phones, dates, or amounts. The
excluding path is the iOS default (Vision raw), so entity rules are inert here by
data, not by bug. On these samples, entity **precision is therefore not estimable**
(zero candidates, zero denominator); the fixtures below measure the extractor.

Vision 2× (not the default) surfaced **4 amount candidates, 4 validator-valid, 0
cross-confirmed by raw** — a format-valid but unconfirmed false-positive pattern
(cross-confirmed precision 0/4); do not use 2× for entity capture without
cross-confirmation.

Synthetic entity fixtures (`entity_fixtures.py`, 39 cases = 20 positive entity
instances + 19 near-miss negatives; strings are written in the module, no data):

| kind | precision | recall | F1 | tp | fp | fn |
|---|---|---|---|---|---|---|
| url | 1.000 | 1.000 | 1.000 | 4 | 0 | 0 |
| email | 1.000 | 1.000 | 1.000 | 4 | 0 | 0 |
| phone | 1.000 | 1.000 | 1.000 | 2 | 0 | 0 |
| date | 1.000 | 1.000 | 1.000 | 5 | 0 | 0 |
| amount | 1.000 | 1.000 | 1.000 | 5 | 0 | 0 |
| micro | 1.000 | 1.000 | 1.000 | 20 | 0 | 0 |

Two near-miss candidates were produced and both were rejected by the validator. The
suite is deliberately clean — it measures the contract, not noisy OCR; real precision
on entity-rich screenshots is still unmeasured.

## Engine sensitivity

Vision/raw has 903 lines and median coverage 0.171 (0.116–0.207); RapidOCR/raw has
625 lines and median coverage 0.108 (0.068–0.134). With the same thresholds,
RapidOCR scores 0.60–0.70 → all `review` (keep recall 0, macro-F1 0.156). The
Vision engine is the iOS path (ENGINE_DECISION), so Vision numbers are canonical;
RapidOCR fallback needs its own coverage calibration or the same cross-engine
confirmation rule.

## Recommendation for iOS parity (Iris)

Port `usefulness.py` literally; do not re-derive thresholds.

1. Mirror every constant: `KEEP_THRESHOLD=0.75`, `DISCARD_THRESHOLD=0.35`,
   `DENSE_LINES=15`, `LONG_LINE=16`, `STUB_LINE=3.5`, `DENSE_COVERAGE=0.20`,
   `LOW_COVERAGE=0.035`, `HIGH_REPETITION=0.50`, `MILD_REPETITION=0.30`,
   `DOMINANT_LINE_SHARE=0.45`, noise shares 0.20/0.30/0.30/0.40,
   keyboard band 0.60 / max 4 above, weights 0.22/0.16/0.22/0.10/0.10/0.20.
2. Feed Vision `VNRecognizedTextObservation` boxes (normalised, origin top-left after
   the existing y-flip) so coverage matches. If boxes are missing for >50% of lines,
   use the `visibleCharacters / 4000` fallback.
3. Effective length: count CJK/kana/hangul twice; single-glyph lines must not be
   treated as keyboard keys (only single ASCII letters are).
4. Entities: `NSDataDetector` for link/date/phone, `NSRegularExpression` for email and
   amount, then validate (URLComponents host + TLD, 7–15 phone digits with structure,
   `Calendar` date check, `Decimal` parse). Normalise `www.` away and compare phone
   digits. Cap `kinds/3`.
5. Reasons: map the closed vocabulary to user copy with Nova; never interpolate OCR
   text into a reason. Cap at 4, verdict-explaining order.
6. Unit-test the Swift port against `entity_fixtures.py` cases and the reason
   vocabulary; add a fixture that asserts no reason contains digits or `@`.
7. Recalibrate thresholds on the device corpus before Phase 2 exit; done once at
   14,979 assets (`CALIBRATION-2026-12-13.md`, keep v1). The score only sorts;
   deletion stays behind text review and confirmation.
8. Entity detection must match the reference shapes: a `.date` match with no
   calendar components is a time of day, and phones need 7–15 digits with
   structure. The device corpus showed 72% of stored dates were times and phone
   detection fired 12.8× more than the reference. Fix before trusting the
   "contains a date/phone number" copy.

## Reproduce

From the repository root (main checkout, where `.scratch/phase0/phase0.sqlite` lives):

```sh
# 1. Layout fingerprints (opaque ids; no text)
.venv/bin/python -m benchmarks.usefulness.label_helper \
  --db .scratch/phase0/phase0.sqlite

# 2. Author labels locally (gitignored)
.venv/bin/python -m benchmarks.usefulness.label_helper \
  --db .scratch/phase0/phase0.sqlite \
  --labels .scratch/usefulness/labels.json \
  --assign A01=review A02=keep ...

# 3. Evaluate
.venv/bin/python -m benchmarks.usefulness.evaluate \
  --db .scratch/phase0/phase0.sqlite \
  --labels .scratch/usefulness/labels.json \
  --out .scratch/usefulness/report.json

# 4. Unit tests (pytest is not installed in this venv; unittest works)
.venv/bin/python -m unittest discover -s benchmarks/usefulness -t . -q

# 5. Calibrate on a local snapshot of the app's vault DB (aggregate only;
#    see CALIBRATION-2026-12-13.md for the devicectl copy commands)
.venv/bin/python -m benchmarks.usefulness.calibrate \
  --db .scratch/calibration/vault.sqlite \
  --out .scratch/calibration/calibration.json
```

The Phase 0 gate is untouched: no `phase0/**` code changed, and
`.venv/bin/python -m unittest discover -s phase0/tests -t . -q` reports 6 tests OK.

## Limitations and next steps

- Human-reviewed labels on the device corpus; then set thresholds from the observed
  score distribution and publish before/after per-class metrics. The 2026-12-13
  calibration (`CALIBRATION-2026-12-13.md`) had no human labels and therefore
  published proxies only.
- Add noise archetypes (keyboard, settings, lock screen, one-time code) to the fixture
  suite; the rules fire none of them on the Phase 0 corpus.
- Entity precision on real entity-bearing screenshots (receipts, tickets, articles)
  remains unmeasured; the 2×/raw disagreement shows cross-confirmation is required.
- Duplicate/near-duplicate detection (pHash) is still outside these rules; DEV_PLAN
  §7.1 lists it as Stage A input.
