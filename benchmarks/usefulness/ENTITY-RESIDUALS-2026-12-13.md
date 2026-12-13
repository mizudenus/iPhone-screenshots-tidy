# Entity residuals — decision memo (2026-12-13)

Scope: residuals Vera measured after the entity fix and re-derivation (`main`
c956242): **phone 658 assets (4.39%) vs 97 reference (0.65%)**, **date 1,707
(11.40%) vs 2,443 (16.31%)**. Aggregate-only; probe inputs are synthetic fixtures
authored in `benchmarks/usefulness/`. Read: `entities.py`, `EntityExtractor.swift`
(read-only, not edited), `CALIBRATION-2026-12-13.md`, `test_rules.py`.

## Decision

**Fix both. One root cause: the port uses `NSDataDetector` as the candidate
*generator*, while the reference uses anchored regexes.** The validators already
agree (99.53% verdict agreement); only which spans reach them differs. Align
generation, keep `isCalendarDate` and `validatedPhone` unchanged, no schema change.

Evidence: 47 synthetic lines (21 date / 18 phone / 8 negative) through the *real*
Swift validators (`probe_detector.swift`, `probe_lines.json`,
`probe_residuals.py`):

| | reference | port today | proposed rule (simulated) |
|---|---|---|---|
| date lines detected (of 21) | 20 | 11 | **20** |
| phone lines detected (of 18) | 5 | 15 | **5** |
| detected lines the reference never produces | — | 0 date / 10 phone | **0** |
| false positives on the 8 negative lines | 0 | 0 | **0** |

Probe ratios track the device (date 0.55 of reference vs 0.70 on device; phone
3.0× vs 6.8×). The probe fixes mechanism, not frequency.

## 1. Phone — align, do not accept 6.8×

The copy "contains a phone number" is user-facing and fires on order numbers,
codes, IDs; the entity term moves a score by up to +0.10 (one band step) on ~560
extra assets with no label evidence; parity is the only target measurable without
human labels.

**Acceptance rule for Iris** (all three, in `EntityExtractor.extract`):

1. Generate candidates with the reference shape over each line, not the detector
   span: `(?<![\d.\-/])(?:\+\d{1,3}[\s.\-]?(?:\(\d{1,4}\)[\s.\-]?)?\d(?:[\d\s.\-]{4,16})\d|\(?\d{3,4}\)?[\s.\-]\d{3}[\s.\-]\d{4})(?![\d.\-/])`
2. Apply the existing `validatedPhone` to that span; store the span, never the
   enclosing detector range.
3. Reject 7–9-digit candidates unless they carry a `+` (the reference cannot
   otherwise produce them: national branch needs 3-4/3/4 = 10+ digits,
   international branch needs `+`).

Measured: 15 → 5 stored, exactly the reference's 5; zero reference-generated shapes
lost (10_digits 3/3, 11_digits 1/1, 12_digits 1/1). The 12 rejected candidates split
8 at 7–9 digits and 4 at 10–12 digits the reference never generates (3-4-4 national
trunk, `1-800-…`, 4-3-3 grouping).

**Tradeoff.** A whole-line 7–9-digit group is an order number or code far more often
than a phone. The rule also drops two shapes that are real phones and that the
reference misses: national-trunk international (`0xx …`, 11 digits) and `1-800-…`.
If wanted, add them to `entities._PHONE` **and** the Swift rule in one change so
parity stays measurable — never one side only. ">=10 digits with separators" was
measured too: it keeps both real shapes but re-admits a 4-3-3 order-number shape
(probe 8 vs reference 5), i.e. measurable against nothing.

## 2. Date — replace the detector's date path, keep the validator

The hypothesis "the detector misses bare month+day" is **false on this host**:
`Dec 25` mid-sentence fires and is accepted. The failures are the detector's
*spans*, which an anchored validator must reject:

| mechanism (9 probe misses) | n |
|---|---|
| span includes the words before the date (`Due 2026-12-13`, `Due Dec. 25`) | 5 |
| span includes a time (`… 2026-12-13 09:41`, `Dec 25 at 10:30`) → `:` kills the span | 3 |
| no detector match (`Dec 2026`, no day; reference also rejects) | 1 |

**Acceptance rule for Iris:**

1. Drop `.date` from the detector types, delete that path, and run the two reference
   regexes per OCR line:
   - `\b(?:Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\.?\s+\d{1,2}(?:,?\s+\d{2,4})?\b`
   - `\b\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}\b`
2. Gate every match with the **existing, unchanged** `isCalendarDate`.
3. Keep the detector for `.link` only (links are fine: 3,261 vs 3,165).

**Why time rows cannot return.** Neither regex expresses a bare clock; `isCalendarDate`
still rejects `:`, relative words (`today`, `in 3 days`), weekday-only text, and
still requires a 1990–2100 year. Measured: 20/20 reference dates accepted, 0 of 8
negatives, 0 of 18 phone/amount lines. Vera's certified properties survive by
construction. Dropping the detector path also avoids storing two rows for one date
(`Fri, Dec 25` and `Dec 25` both match, and `add()` dedupes on raw `kind|value`).

## 3. What decides the magnitude

The probe gives mechanism plus the simulated rule through the real validators; it
does **not** give device frequency — the 296 MB snapshot was deleted, so read-only
`calibrate` has no input, and **nothing here licenses a claim that the fix lands the
device on 16.31% / 0.65%.** Deciding evidence: one read-only `calibrate` re-run on a
fresh snapshot after the fix **and** the re-derivation. Its `entity_index` block
already reports `assets_by_kind` and `entity_value_shapes`; no new tool is needed.
If phone lands above the bar, a digit-length bucket in `calibrate.classify_value`
(5 lines, mine) shows which shape survived.

## 4. Acceptance bar (recommend to Atlas)

- `probe_residuals` on the committed fixture: `date_port` 20, `date_port_only` 0,
  `phone_port` 5, `phone_port_only` 0, `negative_port_fp` 0. Today it prints
  11 / 0 and 15 / 10 — the failing test this change closes.
- Iris adds the 47 fixture lines to the iOS test target, asserting `extract()`
  returns the reference dates/phones. The fixture is the contract.
- Vera, fresh snapshot after fix + re-derivation: phone assets **≤ 130** (reference
  97), date assets **2,400–2,460** (reference 2,443), date-without-calendar-shape
  **≤ 7.3%** (must not rise), time rows **0**, NULL scores **0**, calibrate
  `verdict_agreement ≥ 99.0%`, `mean_abs_delta ≤ 0.01`.
- Gates unchanged: sim 23/23, 20 keys, p95 < 30 ms; `phase0/tests` 6 OK;
  `benchmarks/usefulness` OK. No FTS or search change, so no before/after recall or
  latency is due. Frozen usefulness weights untouched.

## 5. Phase 3 X1

**Does not block.** Verified in code: nothing outside `VaultDatabase` and
`EntityRescore` reads `asset_entity` (no `Features/**` reader), so multi-card export
has no entity dependency; residuals reach the user only through reason copy and band
placement. Follow-up fix.

Changing candidate generation makes 14,979 stored rows stale, so the one-time pass must be
re-armed (done marker in `meta`, bounded retry list, C-REDERIVE-1…6, 512 MB write
floor). That is a vault mutation on single-instance hardware: give it its own device
window, not the X1 checks; re-arming is Sentinel-scoped.

## Reproduce

```sh
cd .worktrees/echo
swiftc -O ios/ScreenshotVault/Data/EntityExtractor.swift \
  benchmarks/usefulness/probe_detector.swift -o /tmp/probe_detector
.venv/bin/python -m benchmarks.usefulness.probe_residuals \
  --probe /tmp/probe_detector --json .scratch/usefulness/residuals.json
# lines 47; date_ref 20 date_port 11 date_port_only 0 date_sim 20
# phone_ref 5 phone_port 15 phone_port_only 10 phone_sim 5; negative_port_fp 0
.venv/bin/python -m unittest discover -s benchmarks/usefulness -t . -q   # 17 OK
.venv/bin/python -m unittest discover -s phase0/tests -t . -q            # 6 OK
```

## Risks and limitations

- Probe is synthetic and context-controlled; `NSDataDetector` is cue-sensitive
  (`Call 555-0142` fires, `Order 555-0142` does not), so shape counts bound what
  *can* fire, not frequency. The reference is a proxy: its misses (national-trunk,
  toll-free) are inherited and documented, and with no human labels "6.8× is wrong"
  rests on shape plausibility plus a measurable parity target.
- `Apr 31` / `Feb 30` pass both sides (month-day is range-checked, not
  calendar-checked). Pre-existing, parity-neutral, out of scope.
- Dropping the detector's date path loses free-form dates the regexes cannot express
  ("Christmas Day", "next Friday"); neither is a calendar date, and the reference
  agrees.
