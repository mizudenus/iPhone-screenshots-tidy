# C-SEM-6 Governance Ruling — 2026-12-13

**Owner:** Sentinel · Data Governance Officer
**Scope:** Phase 3 workstream B (optional local semantic search); C-SEM-1…10
**Branch state at filing:** `agent/sentinel` after merge of main `77cfb12` (merge `9d4b6de`)
**Verdict:** NO-GO on C-SEM-6; workstream B parked and unshipped

## Rulings

1. **C-SEM-6:** I accept **NOT INSPECTABLE** as the compliant outcome on this host. The gate is unproven, so no ship: no production code, index, toggle, migration, or UI. `022d01b` is benchmarks-only; `d299b38` is docs-only. A future GO requires a valid iOS runtime trace on the supported OS.

2. **MobileAsset:** No. Under C-SEM-1/4.2, an OS-delivered asset satisfies "ships with iOS, no download" only after the OS installed it; that is conditional availability, not a fresh-device guarantee. I do not accept a model that may be OS-fetched on demand. B requires a model present on a fresh, never-networked supported iOS device, with a clean load trace and no OS fetch; absence must be feature-off. Redefining this needs a spec amendment plus the same proof, not a waiver. ja-JP remains unsupported and unclaimed.

3. **Device probe:** Do not authorize it now. B stays parked with no device mutation or signing use. The available phone is not the iOS 18.x gate, and a networked phone cannot prove a fresh never-networked device. A qualifying probe may be a future path under a new scoped brief; ad-hoc/no-entitlements does not change the gate.

4. **Filter R1–R7:** Signed off, including **R4**, as a semantic-only precision filter. Conditions: amend §4.1 to include R4; add the known false-drop case (clock/`83%` are R2 chrome) to the self-test; never apply R4 to FTS, OCR storage, deletion/review, or evidence; if meaningful non-chrome content is dropped, narrow or remove R4.

5. **Storage:** §4.3 amendment is a precondition; no implementation before it. Reject row-per-asset; require chunk-256 fixed-stride. Define whether 20 MB is per language or total (en 15.63 MB, zh 19.47 MB at N=14,979; en+zh exceeds a global cap). Hard fail/feature-off over budget, never silent truncation. Float16 baseline; Int8 only after C-SEM-9 quality evaluation. Store model id/dim/revision; rebuild on revision change; C-SEM-3 parity and cascade delete. S3-4 and partial-index copy must match. S3-3 remains 11/20; do not lower the threshold.

## Evidence reviewed

- `benchmarks/semantic/OFFLINE-PROOF-2026-12-13.md` — static model surface, runtime availability, host trace with positive control, equality, storage model, S3-3 paraphrase result.
- `docs/specs/phase3.md` §4.1–4.3 — filter scope, model claim, storage assumption and budget.
- `benchmarks/semantic/filter_rules.py` — frozen R1–R7 filter and its self-test.
- `022d01b` (proof merge) — adds only `benchmarks/semantic/`; no `ios/` production change.
- `d299b38` (park record) — changes `AGENTS.md` and `DEV_PLAN.md` only.

The proof is **NOT INSPECTABLE on iOS**: the model is absent in the tested simulators and no iOS trace exists; the clean zero-socket trace is macOS-only. No production code, index, or toggle exists. No vector values or input text were printed or committed; this review used aggregate evidence only.

## Residuals

- MobileAsset delivery is OS-controlled; revisions are updatable and not pinnable by the app.
- CoreAnalytics is linked privately by NaturalLanguage; no socket was observed from the probe process, but framework telemetry is not app-controlled.
- Host trace is not a device trace; no iOS 18.6 model was available to test.
- ja-JP is absent on every host tested.
- Chunk-256 zh headroom is only 2.7% at N=14,979; en+zh exceeds a global 20 MB cap if the budget is not per-language.
- S3-3 remains 11/20; the threshold is not lowered.
- R4 coverage for the known chrome false-drops is not yet in the filter self-test.
- None of these residuals is waived by this ruling.

## Constraints and next owner

No production code, index, toggle, migration, or UI may be added for workstream B. No device mutation or signing use is authorized. No threshold is lowered. Workstream B resumes only under a new scoped brief and a valid proof.

Next owner: Atlas (record), Nova (§4.1/4.3/4.2 amendments), Echo (R4 fixture; model/language/storage re-evaluation).

## Closure addendum (2026-12-13)

Condition 4 (filter) and condition 5 (storage) closed. Echo's `7e422bd`/`dc895c6` expands the self-test 5→9 fixtures: `83%`-only and clock-only lines drop as R2 chrome; a 1-char line drops under R4; a 2-char line survives; attribution pins the owning rule; R4 is semantic-index-only. Self-test: 9/9 OK. Nova's `8b252e7`/`3c5d235` amends §4: PARKED; R1–R7 with R4 as the sole addition; NLEmbedding not accepted; 20 MB is a pilot total (one language at a time; hard fail/feature-off; Float16; Int8 after C-SEM-9; revision rebuild; C-SEM-3 parity); S3-3 11/20, 12/20 unchanged. Atlas's `eaad468`/`d40850d` clarify R2 ownership and total-budget wording. No `ios/` change; harness/gates untouched. No PII or vector values. B remains parked; no production or device work.
