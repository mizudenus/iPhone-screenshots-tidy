# Screenshot Vault — work log

Append-only chronological record of merges, gates, and decisions. Moved verbatim from
`DEV_PLAN.md` §19 on 2026-12-14; append new entries at the bottom. Entries are historical
snapshots — current truth lives in `docs/plan/PLAN.md` and `AGENTS.md`.


### 2026-12-12 — parallel wave 1

- Local-only git on `main`; writers use one worktree each under `.worktrees/` (see
  `docs/team/PARALLEL.md`). Qoder Team object is still unpublished; direct supervised agent
  sessions are the working mechanism.
- Merged: Nova's search UX spec (`docs/specs/search-ux.md`); Sentinel's aggregate audit
  (`reports/governance/audit-2026-12-12.md`); sanitized gate logging; Echo's reproducible
  1,000-asset latency harness (`benchmarks/latency_1000/`, measured worst p95 14.3 ms against
  the 30 ms gate, synthetic data only) and the aggregate token-recall script (460/460 on the
  current Phase 0 index); Iris's search failure state, creation-date metadata, full
  token/prefix highlighting, vault backup exclusion, and removal of path/error text from
  `gate.json`.
- In flight: Phase 0 detailed artifacts moved to gitignored `.scratch/phase0` (Sentinel B1,
  merged); the Phase 0 engine memo curated to aggregate-only and named a tracked exception;
  remaining search-spec deltas integrated (50+ cap, partial-index footer, corrected
  zero-result copy, S1/S2 loading, accessibility IDs, `backupExcluded` gate field).
- Simulator gate re-PASSED on 2026-12-12 on merged `main`: 23/23 indexed, 0 failed, 939
  OCR lines, 23 hits, `backupExcluded: true` (first runtime proof of the backup fix), worst
  p95 0.24 ms. Evidence in `reports/phase1/simulator/` (aggregate-only, ignored).
- Next: Sentinel closure audit of B1/B2/W2/W3, then the capped 1,100-asset real-device run.
  Phase 1 exit still requires 1,000 screenshots indexed on device, the on-device Duolingo
  query, p95 < 30 ms, and visible/retryable failures.
- Governance: `.scratch/` is gitignored; `reports/` stays aggregate-only; the tracked
  exception is `reports/governance/`. Signing team ID remains in the local-only project file
  (W1) pending a decision.


### 2026-12-12 — device gate wave 2

- Device-gate evidence trap fixed (`9d287f0`): the script accepted a `gate.json` up to two
  minutes older than the launch, so the 1,100 run collected the previous 5-asset smoke's
  report while the real scan was still running. The script now remembers the pre-launch
  report's date, requires the collected report to be strictly newer, and tightens the clock
  tolerance to 15 s.
- Capped 1,100-asset device run completed (aggregate evidence archived in
  `reports/phase1/device/run-2026-12-12-1100/`): args/reset worked (1,100 attempted,
  0 pending in batch), but 552 indexed / 548 failed / 13,878 pending, 17,250 OCR lines,
  50 hits, `backupExcluded: true`, worst p95 3.49 ms. Failure cause unknown; error text stays
  in the on-device DB.
- Iris added DEBUG aggregate failure buckets (`6c85e38`) so the next gate reports counts per
  bucket (`photoKitNetwork`, `imageUnavailable`, `photoMissing`, `database`, `vision`,
  `cancelled`, `other`) with no error strings exported.
- Nova's spec ruling merged (`d4e879d`): system search-bar hint accepted as a Phase 1
  limitation; S0 copy, results identifier, and one-per-settle VoiceOver announcement merged
  from Iris (`80e90fc`). Vera re-ran the simulator gate on merged main: PASS, 23/23, 0 failed,
  939 lines, 23 hits, `backupExcluded: true`, worst p95 0.45 ms.
- S0 runtime screenshot blocked on this host (no XCUITest; accessibility input denied).
  Iris adding a DEBUG `-initial-tab` launch argument so Vera can capture the empty-query
  state without input tooling.
- Blocker: the physical iPhone was locked again at the next launch attempt; the diagnostic
  device run needs the phone unlocked and awake for its duration.


### 2026-12-13 — device gate wave 3: Phase 1 device gate PASS

- Root-caused the device failures from two local crash-log parses (aggregate only, temp
  copies deleted): both app crashes were `0x8BADF00D` scene-update watchdog terminations
  with the main thread blocked in PhotoKit's Core Data XPC (`AppModel.performScan()` →
  `Collection.map` → `PhotoLibrary.meta(for:)` over all 14,978 assets). Fix (`4838688`):
  `PhotoLibrary.scanMetas(limit:)` enumerates and maps metadata off-main and stops at
  `scanLimit`; `screenshotAssets()` removed. `swiftc -typecheck` clean.
- Added DEBUG error-surface instrumentation (Iris, `b5e4bdd`): `failDomains`, `failCodes`,
  `failCloud`, then `failProbe` {inCloud, local, unknown}, `fallbackAttempted`,
  `fallbackSucceeded`, `freeDiskGB`; aggregate-only, messages never exported.
- COUNT=300 run: 22 indexed / 278 failed, all `CloudPhotoLibraryErrorDomain:1005`.
- Added a one-shot `PHAssetResourceManager` original-resource fallback with ImageIO
  downsampling, off-main (`c4b33b7`, `8c8afeb`). Next run: 201/300, `fallbackAttempted` 99 /
  `fallbackSucceeded` 0, `freeDiskGB` 0 — the phone had under 1 GB free and iCloud-original
  fetches were refused.
- After freeing ~2 GB on the phone: COUNT=300 → **300/300 indexed, 0 failed, 12,053 lines,
  p95 2.1 ms** (archived `reports/phase1/device/run-2026-12-12-300-pass/`). Fallback not
  exercised (`fallbackAttempted` 0): failures were disk-space refusals, not app defects.
- Simulator regression on the fallback build: PASS, 23/23, 939 lines, 23 hits,
  `backupExcluded: true`, worst p95 0.14 ms.
- Full capped gate: **COUNT=1100 → PASS**, 1,100/1,100 indexed, 0 failed, 40,181 OCR lines,
  `searchHits` 50 for `duolingo`, `backupExcluded: true`, worst p95 6.54 ms, `freeDiskGB` 1.
  Evidence: `reports/phase1/device/run-2026-12-13-1100-pass/` (aggregate-only).
- `gate.json` is now 20 keys; `scripts/device_gate.sh` prints fail buckets/domains/codes,
  probe, fallback, and disk aggregates. Phase 1 exit criteria on device are met; Vera to
  re-issue the exit review.

### 2026-12-13 — Phase 2 kickoff: capture + filter

- Phase 1 exit is signed: Vera's review is READY TO SIGN (`reports/phase1/exit-review-2026-12-13.md`,
  gitignored) and Sentinel's privacy co-sign is tracked
  (`reports/governance/phase1-exit-cosign-2026-12-13.md`, `94d8b9b`, merged `1dc43a5`).
  The simulator bundle was regenerated from one run and its log masked to aggregate-only.
- Phase 2 = capture + filter (DEV_PLAN §11 row 2). Wave 1 briefs issued in parallel:
  - Nova: `docs/specs/capture-filter.md` — card model, review queue, usefulness
    explanation, source-app badge + correction, share-sheet export UX, CF-* acceptance
    criteria.
  - Iris: Stage A data layer — low-disk preflight guard (2 GB threshold, warned-run
    evidence: CPL 1005 mass failures at 0 GB), DEBUG `-fail-inject <n>` forced-failure
    path for Retry testing, entity extraction (NSDataDetector → `asset_entity`), and
    source-app heuristics with confidence.
  - Echo: usefulness rules v1 + entity-extraction evaluation in `benchmarks/usefulness/`,
    aggregate-only, evaluated against a locally labeled set under gitignored `.scratch/`.
- Queued after integration: Vera reviews and runs the simulator gate + forced-failure
  retry test; Sentinel audits the new PII/entity and share-sheet surfaces before the
  export UI is accepted. Device-dependent items (full-library pass, on-device
  forced-failure test, VoiceOver/Dynamic Type) remain queued on phone availability —
  the free signing profile expires 2026-12-18.

### 2026-12-13 — Phase 2 wave 1 integrated

- Merged: Nova's capture/filter spec (`16858d5`), Echo's usefulness rules + entity harness
  (`68ff61a`), Iris's Stage A data layer (`ce37054`), Sentinel's scope review
  (`reports/governance/phase2-scope-review-2026-12-13.md`).
- Iris evidence on Stage A: simulator gate PASS (23/23 indexed, 0 failed, 939 lines,
  23 hits, `backupExcluded=true`, 20-key `gate.json`, worst p95 1.45 ms); `-fail-inject 3`
  produced 20 indexed / 3 failed with domain `InjectedFailure`, and `-retry-failed`
  recovered 23/23; all 23 assets gained entities (32 rows) and a source guess.
- Echo evidence: 14 unit tests pass; Phase 0 recall unchanged (460/460); macro-F1 0.406
  against a provisional structural label set — thresholds need calibration on the real
  1,100-asset corpus; no discard examples in the corpus yet.
- Sentinel ruling: APPROVED WITH CONDITIONS — C-ENTITY-1…4 (no silent entity reads;
  corrections persist over re-index; post-Stage A gate; benchmarks stay local),
  C-EXPORT-1…7 (one card/one file, no write before Share, protected temp file cleanup,
  allowlisted serialization, share sheet as only egress, matching privacy copy, no values
  in test output), C-SRC-1…4 (keyword-only; bands not raw scores; correction wins; no
  evidence export). Doc corrections D1–D6 applied to `DEV_PLAN.md`/`AGENTS.md`; D5
  (spec wording) routed to Nova.
- Vera is re-gating the merged build and running the forced-failure retry test; device
  items stay queued pending phone availability (signing expires 2026-12-18).
- Stage A verification (Vera, 2026-12-13): **PASS** — simulator gate on merged Stage A
  23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded=true`, worst p95 0.405 ms;
  `-fail-inject 3` → 20 indexed / 3 failed (`other=3`, `InjectedFailure=3`);
  `-retry-failed` → 23/23 recovered with entity rows and guess fields regenerated
  (aggregates 29/20→32/23 rows, 20→23 guess fields). Low-disk warning renders at a 1 GB
  override and not at normal space. CF-11: zero deletion calls; CF-23: hits unchanged.
  Evidence: `reports/phase2/stage-a-verification-2026-12-13.md` (gitignored).
  Phase 1's forced-failure retry gap is closed; device items stay queued.

### 2026-12-13 — device full-library campaign (starts)

- `scripts/device_gate.sh` COUNT cap raised from 1,100 to 15,000 and the help text now
  documents resume mode: `RESET_INDEX=0` re-registers up to COUNT (newest first) and OCRs
  only the pending delta. (The assertion was corrected after the first probe — see the
  probe result below.) This is the campaign mechanism for the 13,878 pending assets.
- The phone is available for device runs. Campaign strategy: progressive COUNTs without
  reset (e.g. 1,300 → 3,000 → 6,000 → … → 14,978), one gate run per chunk, evidence
  archived per chunk. The app disables the idle timer while scanning, but chunks stay
  scoped to keep each run supervised; the free signing profile still expires 2026-12-18.
- Probe run (COUNT=1300, RESET_INDEX=0, concurrency 2) launched to measure delta
  throughput and confirm resume behavior before sizing later chunks.
- Probe result (COUNT=1300, RESET_INDEX=0, concurrency 2): the OCR side was clean —
  1,650 cumulative indexed, 0 failed, 57,390 lines, all fail buckets empty, 50 hits on the
  fixed query, `backupExcluded=true`, worst p95 8.98 ms, `freeDiskGB` 1. The gate FAILed
  only its `indexed == COUNT` assertion, because a resume window can include already
  indexed assets (1,650 > 1,300). Net-new delta was 550 assets in ~24 min of scanning
  (~23 assets/min at concurrency 2). Evidence: `reports/phase1/device/run-2026-12-13-1650-progress/`
  (gitignored).
- Fix: `scripts/device_gate.sh` now asserts `indexed >= COUNT` and `failed == 0` for
  resume runs (`RESET_INDEX=0`); reset runs keep `indexed == COUNT`. Help text and header
  updated. One attempt per run, no retry, unchanged.
- Serialization: `scripts/sim_gate.sh` and `scripts/device_gate.sh` now take
  `.locks/{sim,device}_gate.lock` (mkdir-based, EXIT-released) and fail fast if another
  run holds it. Vera's earlier BLOCKED sim gate and a later LaunchdSimError 133 were both
  concurrent-simulator collisions, not code failures (PARALLEL.md:65).
- Chunk 2 launched: COUNT=4,500, RESET_INDEX=0, concurrency 4, gate timeout 2 h. Expected
  delta <= 2,850 assets; ETA 1–2 h if concurrency scales, ~2 h otherwise. Risk noted:
  `freeDiskGB` is 1 (below the 2 GB guard, inside the documented CPL 1005 zone); failures
  stay retryable and the probe showed 0. Free up phone storage before the final full run.

### 2026-12-13 — Phase 2 Stage C1 merged (review UI, capture, cards, per-app correction)

- Merged `9c584ff` (Iris `16cbf56`): Review tab (R0 list, R1 item, keep/review/"Not
  useful" labels, 5 s single and batch undo, batch confirm), capture sheet with kind
  templates and editable fields, card screen with provenance and Update source app /
  delete-card, source-app correction sheet with per-app confirmed rules
  (`source_app_rule` table), and card source-app snapshots.
- Precedence implemented once and reused: per-app confirmed > per-asset override >
  heuristic, in `sourceLabel`, `reviewRow`, and `createCard`. Rule keys are the
  normalized heuristic category only; `unknown`/empty cannot seed a rule. Snapshots
  store label/band/corrected/scope, never the raw score. No export/share/pasteboard
  path exists yet (X0 is Stage C2).
- Iris evidence: `swiftc -typecheck` clean; Stage B1+C1 harness 158/158; simulator
  gate 23/23, 0 failed, 939 lines, 23 hits, `backupExcluded=true`, 20 keys, worst
  p95 0.189 ms; Review tab is tag 3 (Library 0, Search 1, Scan 2), screenshots in
  `reports/ios/` (gitignored). Merged-main harness re-run by Atlas: 158/158.
- Caveats routed: no fresh R1/C1/C2 simulator screenshots on this host (no tap
  automation; build/typecheck/audit only) — Vera to confirm; CF-6 per-line confidence
  wording and the 0.35–0.39 "Not useful" band edge — Nova ruling requested; both
  flagged to Sentinel for the C1 surface review.
- In flight: Vera re-verifies B1+C1 on merged main (sim gate with the new lock);
  Sentinel reviews C1 governance surfaces and the reset-clears-rules question;
  device campaign chunk 2 (COUNT=4,500) scanning.

### 2026-12-13 — Nova rulings applied (CF-6 confidence split; usefulness bands)

- CF-6 reworded: the per-line OCR percentage stays on the C0 detail OCR list only; C1,
  C2, review, and export never show OCR confidence (no aggregate, percentage, accuracy
  label, or VoiceOver mention). Source-app confidence remains Likely/Maybe/no chip (CF-12).
- §7 bands: the UI renders the scorer's verdict verbatim; rules v1 own the cut points
  (likely ≥ 0.75, not useful ≤ 0.35, needs a look between). The old 0.40 example was
  illustrative and is gone.
- Boundary correction: 0.35 is Not useful; 0.36–0.39 is Needs a look. The harness fixture
  now pins 0.75/0.74/0.36/0.35/0.34 → likely/look/look/notUseful/notUseful (158 checks,
  PASS). Iris's "0.35–0.39 renders Not useful" caveat was imprecise; no code defect.

### 2026-12-13 — Sentinel Stage C1 ruling merged; conditions applied

- Sentinel ruling (`98b91f8`, merged `cdd6be8`): **APPROVED WITH CONDITIONS** for
  Stage C1 — no privacy blocker, no new egress, `card.asset_id` stays internal, per-app
  precedence verified at every call site, snapshots carry no raw score. Reset semantics:
  the explicit DEBUG `-reset-index` wipe is acceptable under C-ENTITY-2 (C-RESET-1 keeps
  it DEBUG-only; normal re-index/retry preserves overrides, rules, and decisions).
- Conditions applied in `0bbb9eb` (typecheck clean, harness 158/158): C-UI-9 fixed
  failure copy in `AssetDetailView` and `ScanView` (raw `asset.error` no longer rendered),
  C-CARD-6 corrected the `createCard` comment (PhotoKit identifier stored only in the
  internal `asset_id`). C-UI-8 stands: the two forward-looking share/export phrases stay
  (they match Nova's C2 copy) and no share, pasteboard, or file-writer path exists until
  X0 is reviewed under C-EXPORT-1…7.
- Known limitation from the ruling: per-app rules are keyed on the heuristic category, so
  a re-index that changes an asset's category can stop a rule from applying there; the
  per-asset override remains the precise fix.

### 2026-12-13 — Vera signs off B1 + C1 at 0bbb9eb

- Stage B1 re-gate (lifts the earlier BLOCKED status): simulator gate PASS on
  `0bbb9eb` — 23/23 indexed, 0 failed, 939 lines, 23 hits, 20 keys,
  `backupExcluded=true`, worst p95 0.205 ms; harness 158/158. Fresh DB: 23 scored,
  23 reasoned, 20/3/0 bands, 0 cards/decisions/rules/overrides. Report:
  `reports/phase2/stage-b1-regate-2026-12-13.md` (gitignored).
- Stage C1 verification: **PASS** at `0bbb9eb` (same gate numbers; C-UI-9 app change
  covered). Sentinel conditions all PASS: C-CARD-6, C-UI-8 (no share/pasteboard/file
  writer; only the DEBUG `gate.json` write), C-UI-9, C-RESET-1. CF-1…CF-24 in
  `reports/phase2/stage-c1-verification-2026-12-13.md`; CF-14–CF-17 wait for X0/C2.
- Residual risks routed: CF-2 (kind suggestion is line-heuristic, not entity-driven) —
  Nova ruling requested; CF-5 (R1 save banner lacks View card) — Iris fix; CF-20
  (Library still renders a raw `localizedDescription` banner; card-load failure has no
  in-place retry) — sanitize before C2/export acceptance. "Use the guess" category-scope
  confirmation also sent to Nova.
- Gate-stdout hygiene: `scripts/sim_gate.sh` now pipes every simctl/xcodebuild/cp output
  through the same redaction the archived log uses (`110eabb`); no UDID or host path
  reaches chat/tool output.

### 2026-12-13 — Nova dispositions for C1 residual risks

- CF-2: line-heuristic kind suggestion is correct for Phase 2 (stored entities cover only
  link/email/phone/date/amount, so an entity-primary rule could never suggest Quote or
  Translation). Spec §9.2 and CF-2 reworded to say the suggestion follows deterministic
  OCR-text signals; entities inform chips only (`a84fdd6`).
- CF-5: applies to R1 as well — the review-item capture banner gains **View card** with the
  same copy and a single VoiceOver announcement.
- "Use the guess" scope: per-category semantics confirmed. The correction sheet must show
  **Your choice applies to all {Category} screenshots, not just this one.** with the actions;
  {Category} uses the display names, never internal keys or the chosen app name. The
  old "Future guesses for this app" copy is removed. Spec §8 also corrected to a curated
  on-device app list (the app must never enumerate installed apps; Sentinel C-SRC-5).
- Iris fix batch launched on `agent/iris` (R1 View card, scope caption, CF-20 Library
  banner sanitization + card-load retry). On merge, Vera re-gates the new HEAD (any
  app-source change needs a fresh gate).
- C1 fix batch merged: `92f5ad9` → `6ccdf99` (R1 View card, category-scope caption
  with display names, Use-the-guess clears sentence, Library banner fixed copy, scan
  failure copy without error interpolation, card-load Try Again, C2 provenance no longer
  says "this app"). Harness 158 → 171 checks, PASS on merged main; Iris gate on the final
  branch HEAD: 23/23, 0 failed, 939 lines, 20 keys, p95 0.291 ms.
- Vera is re-gating `6ccdf99` (any app-source change needs a fresh gate); Nova is blessing
  the new copy strings. Known residual: scan progress banner and Library grid still show
  the screenshot's own filename (normal browsing UI, not error text) — Vera to judge scope.
- Nova blessed the fix-batch copy with exact replacements (`e05b2f0`, strings only,
  typecheck clean, harness 171/171): clears line "Use the guess also clears your choice for
  all {Category} screenshots.", save confirmation "Your choice is saved for all {Category}
  screenshots.", card provenance reduced to "Set by you." (scope stays in the sheet — a
  card is a portable artifact), Library "Couldn't load your library. Your screenshots are
  unchanged.", scan failures name the object, vault banner reassures screenshots unchanged.
- Stage C2 (export X0) started on `agent/iris` from `e05b2f0`: one card → one file,
  nothing written before Share, FileProtection.complete temp file deleted after the sheet
  closes, §10.1/§10.2 allowlist serializers with pure macOS-harness tests, share sheet as
  the only egress, §10 privacy copy. Sentinel's C2 review and Vera's CF-14…17 + Files
  round-trip run after merge.

### 2026-12-13 — B1 + C1 signed at e05b2f0

- Vera delta re-gate at `e05b2f0`: **PASS** — 23/23 indexed, 0 failed, 0 pending,
  939 lines, 23 hits, exactly 20 keys, `backupExcluded=true`, worst p95 **0.417 ms**
  (gate 30 ms), `freeDiskGB` 125; harness 171/171. Fresh-vault aggregates: 23 scored,
  23 reasoned, bands 20/3/0, 0 cards/decisions/rules/overrides. Static audit unchanged:
  zero `performChanges`/`deleteAssets`; no share/pasteboard/file writer (C2 in flight);
  the only `.write(to:)` is the DEBUG `gate.json`.
- Ledger: CF-2, CF-5, CF-20 PASS (residual), C-UI-9, C-CARD-6, C-UI-8, C-RESET-1 PASS.
- Copy: Nova's seven exact strings are applied at `e05b2f0`; blessing recorded in the Nova
  session and here — the report's "pending" note is closed by this entry.
- Atlas ruling on CF-20 residual: the scan failure row showing the screenshot's own
  filename is acceptable (the user's own on-device content in normal UI; failure text is
  fixed copy). Library grid filename text is outside CF-20's scope. No new condition.
- Gate-stdout hygiene complete: every simctl/xcodebuild/cp/io output in `sim_gate.sh` now
  passes through redaction (`110eabb`, `9445f44`).
- Runtime-UI limitation stands: R1 banner, correction-sheet states, and card retry are
  build/typecheck/harness-verified only (this host cannot tap-automate).
- Open: Stage C2 export review (Iris in flight), device campaign chunk 2, remaining
  uncommitted docs (`AGENTS.md`, `DEV_PLAN.md`, `scripts/device_gate.sh`).

### 2026-12-13 — Phase 2 Stage C2 (export X0) merged

- Merged `0e4b68d` (Iris `2f80f2b`): pure §10.1/§10.2 serializers
  (`Data/CardExport.swift`, allowlist only — no asset id, identifiers, paths, OCR ids,
  boxes, scores, or internal keys), X0 sheet (`Features/CardExportSheet.swift`) with
  in-memory previews and byte counts, one protected temp file per Share action
  (`.completeFileProtection`, backup-excluded, deleted on completion/appear/disappear
  with a stale sweep), single-item share sheet, empty-card disable, §10 privacy copy,
  and three DEBUG preview routes for screenshot evidence.
- Evidence: typecheck clean; xcodebuild succeeds; harness 229/229 (including explicit
  forbidden-key absence in both formats); Iris gate at `2f80f2b` PASS (23/23, 0 failed,
  939 lines, 23 hits, 20 keys, p95 0.654 ms); runtime check: no export file exists after
  opening both previews without tapping Share (C-EXPORT-2).
- Merged-main harness re-run by Atlas: 229/229. Vera gates `0e4b68d` and runs the
  CF-14…CF-17 ledger (tap-dependent items marked NOT INSPECTABLE if unautomatable);
  Sentinel reviews the export surface and the DEBUG evidence route; Nova rules on the
  three new strings and the escaping split.
- Nova C2 rulings applied at `34e6990` (copy-only delta over the gate baseline):
  byte caption pluralizes ("1 byte" / "N bytes"); `CardExport.escapedBody` also escapes
  thematic breaks (3+ of `-`/`*`/`_`) and setext underlines (a line of only `=`) with a
  leading backslash while leaving list markers as typed. No schema, filename, ordering,
  file-write, or sharing path changed. Evidence: iphoneos typecheck clean, harness
  233/233 (4 new checks). Vera and Sentinel were told to cite `34e6990` (or both
  revisions); gate evidence from `0e4b68d`/`2f80f2b` remains valid since no behavioral
  path moved.
- Sentinel C2 ruling: APPROVED WITH CONDITIONS at `0e4b68d` (C-UI-8/C-UI-9 confirmed
  at `e05b2f0`). New conditions: C-EXPORT-8 (preview route could open a user card) —
  fixed at `5a2722b`: the route reuses a card only when its title is the synthetic
  marker and never opens a user-authored card (typecheck clean, harness PASS);
  C-EXPORT-9 (body escaping) — thematic breaks and setext underlines now escaped at
  `34e6990`; list markers deliberately left as typed per Nova. Await Sentinel's
  residual-scope statement before closing.
- C-EXPORT-9 narrowed by Sentinel to one stale comment; fixed at `e945580` (the
  `inlineSpecials` doc falsely claimed `. - + ! ?` were escaped at line start —
  they are deliberately not). Spaced thematic breaks accepted as rendering-only.
  Sentinel cited C2 APPROVED WITH CONDITIONS at `0e4b68d` and `34e6990`; C2
  acceptance now rests on Vera's gate plus Sentinel's closing ack of `5a2722b`.
- Sentinel final C2 ruling: **APPROVED**, no open conditions (`5a2722b`; residue comment
  fixed at `e945580`). Evidence includes: 233/233 harness, static egress scan 0 hits,
  unsigned Release build with 0 `-export-preview` and 0 synthetic-title strings (route
  fully compiled out of Release). Vera's `0e4b68d` gate remains the release gate.
- Vera's C2 report (at `0e4b68d`): gate PASS (23/23, 20 keys, p95 0.533 ms), harness
  229, CF-14…17 PASS on static/build/harness evidence; share handoff, post-share
  cleanup, airplane-mode identity, and Files round-trip NOT INSPECTABLE (no tap
  automation). C-EXPORT-3 PARTIAL (no launch sweep) — fixed at `f710a6c`:
  `ScreenshotVaultApp.init()` sweeps `tmp/CardExport` every launch; `removeStaleFiles`
  no longer creates the dir. Typecheck clean, harness 233.
- Vera's updated C2 report: **C2 PASS at `f710a6c`** (gate 23/23, 0 failed, 939 lines,
  23 hits, 20 keys, backupExcluded=true, p95 0.444 ms; harness 233; intermediate gates at
  `0e4b68d` and `e945580` also PASS). Launch-sweep runtime-verified: a planted synthetic
  stale export file is gone after a normal launch. Preview route shows synthetic card only.
  Tap-dependent items (share handoff, post-share cleanup, airplane-mode identity, Files
  round-trip) remain NOT INSPECTABLE on this host — documented limitation, not a pass.
- **Stage C2 closed**: Sentinel APPROVED (no open conditions), Vera PASS at `f710a6c`.
  Standing Phase 2 backlog: device campaign to 14,979, on-device retry/VoiceOver/Dynamic
  Type checks, Echo real-corpus calibration, docs commit pending user approval.
- Device campaign chunk 2 (COUNT=4500, concurrency 4): host wrapper hit the 7,200 s
  background ceiling because `device_gate.sh` polls for `GATE_TIMEOUT + 600` s (7,800 s
  at the default), so the poller always dies before collection; the app kept scanning
  on-device. Lesson: for long chunks, launch the script detached (nohup) and watch
  `Documents/gate.json` on the device for a fresh `date`, instead of holding a background
  poller against the task ceiling. gate.json is only rewritten at gate end, so stale
  evidence is distinguishable by `date`.
- **Device full-library pass — PASS (2026-12-13 04:26Z)**: 14,979/14,979 indexed,
  0 failed, 0 pending, 547,855 OCR lines, `duolingo` 50 hits, backupExcluded=true,
  p50 max 4.710 ms / p95 max 4.824 ms (5 queries, gate 30 ms), 20 keys, all fail
  buckets zero. Evidence: `reports/phase1/device/run-2026-12-13-0426-full/` (gitignored).
  Operational note: iOS suspends the app while the phone is locked; one chunk paused
  at 10,647 and finished after unlock + relaunch. Remaining device work before
  2026-12-18: forced-failure retry test, VoiceOver + Dynamic Type checks.
- **On-device forced-failure retry test — PASS (2026-12-13)**: phase A `-mark-pending 3`
  + `-fail-inject 3` → 14,976 indexed / 3 failed (domain `InjectedFailure`, bucket
  `other=3`); phase B `-retry-failed` → 14,979 indexed / 0 failed, same 547,855 lines.
  The full index was never reset. Evidence: `reports/phase1/device/run-2026-12-13-0459-
  retry-inject/` and `run-2026-12-13-0504-retry-recover/` (gitignored). Script fix at
  `01a692c` (EXPECT_FAILED wasn't passed to the summary). Remaining Phase 2 items:
  VoiceOver/Dynamic Type evidence, Echo calibration on the complete corpus.
- Dynamic Type evidence (2026-12-13): `scripts/a11y_shots.sh` (commit) captures Search,
  Library, Card, and export sheet at AX XXXL on the synthetic library — no clipping or
  unreachable controls; truncation only (title, tile captions, long values) and all
  screens scroll. Static audit: 92 identifiers, 10 explicit labels, no Dynamic Type
  caps, 5 adaptive reads at .accessibility3+. VoiceOver speech/focus NOT INSPECTABLE on
  this host (no tap automation) — device task for a human pass. Report + images:
  `reports/phase2/a11y/` (gitignored).
- **Phase 2 exit state (2026-12-13)**: all Phase 2 exit criteria met — 14,979 indexed
  on-device, Duolingo query passes, post-scan p95 4.8 ms, failures visible and retried
  (device forced-failure test), C2 export signed. Open: Echo's real-corpus calibration
  (in flight) and the human VoiceOver pass (device task). Phase 3 scoping started with
  Nova (docs/specs/phase3.md: multi-card export + optional on-device semantic search).
- **Usefulness calibration integrated (2026-12-13, `38af394`)**: Echo's aggregate-only
  memo (`benchmarks/usefulness/CALIBRATION-2026-12-13.md`) plus read-only
  `calibrate.py` (17 tests OK). Verdict: keep v1 (keep 0.75, discard 0.35 — the largest
  discard threshold that keeps 0/13,928 substantive assets out of discard). Swift
  scorer matches the reference arithmetic 1:1 (98.1% rebuild); the 2.55% band gap is
  entity detection. Device-corpus entity defect → Iris: `.date` matches with no
  calendar components are times of day (72.3% of date rows), `phone` fires 12.8× the
  reference (missing the 7–15-digit-with-structure validator), and 1,647 pre-Stage-A
  assets have no stored score. No human labels exist; threshold moves stay blocked
  until a human labelling pass, and that remains a human (not bot) task.
- **Phase 3 scoping (2026-12-13)**: Nova's `docs/specs/phase3.md` merged at `6cc6571`,
  Atlas rulings folded at `f9ad9e2` (50-card cap; Cards list in the Library toolbar;
  Related results off for the pilot; N files over zip; Float16 ≤20 MB with Int8
  fallback). Sentinel's scope review (`reports/governance/phase3-scope-review-
  2026-12-13.md`, merged `0f5f464`) is APPROVED WITH CONDITIONS: X1 gets
  C-EXPORT-17…20 (preflight, batch integrity/names, lifecycle/one sheet, aggregate
  evidence); semantic search gets C-SEM-6…10 and must not ship until the OS
  NLEmbedding load path is proven offline (static + network trace, else NOT
  INSPECTABLE). Iris's entity/score re-derivation is flagged: Sentinel reviews that
  diff under C-REDERIVE-1…6 before merge.
- **Entity/score re-derivation built (2026-12-13, `review/entity-rescore` @ `3415fd7`,
  unmerged)**: calendar-only `.date` validation and the reference `.phone` validator
  (7–15 digits + structure), plus a one-time v2 pass that rebuilds `asset_entity` and
  usefulness scores from stored OCR lines for every indexed asset (meta done marker +
  resumable cursor, 50/transaction, guarded by `ocr_at`, scan-pause, off-main). No new
  permission, network, schema, or gate key. Verified here: harness 325/325, typecheck
  exit 0 (host SDK 27.2; 18.5 not installed), xcodebuild iOS 18.6 sim OK; Iris's
  synthetic 5-asset sim smoke: stale vault re-scored on relaunch, idempotent. Compute
  ~265 ms/1,000 assets at 6 lines; expect ~30–60 s for 14,979 (I/O estimate). **Sentinel
  review of `3415fd7`: BLOCKED** on three fixes — free-space check + aggregate progress
  counts (C-REDERIVE-5), constraint-skipped assets must be retried rather than skipped
  by the cursor (C-REDERIVE-3), and `runAll` must count failures instead of swallowing
  them. Iris's fix at `47a3277`: disk-tight pause/resume + aggregate `Stats` (considered/
  applied/skipped/failed/retries) published on the model; per-asset write outcomes with a
  meta retry list (id→attempts, cap 3, done marker only when empty); SQLite code carried
  on `DatabaseError` so constraint classification actually fires. Harness 365/365,
  typecheck exit 0. Sentinel re-review found two edge cases (unbounded sweep transaction;
  cursor written before the retry list) — fixed at `9e6fb27` (sweep capped at the batch
  limit; retry list persisted first; harness 383/383), **Sentinel APPROVED with no new
  conditions, merged on main at `9e6fb27`**. Vera re-gated (2026-12-13): **sim gate PASS**
  (23/23, 20 keys, p95 0.531 ms; 23-asset launch pass completed, 0 NULL scores, no extra
  keys); **device resume gate PASS** (14,979/14,979, 0 failed, 547,855 lines, 50 hits, 20
  keys, backupExcluded true, worst p95 3.887 ms; COUNT=14979 — a COUNT=15000 run has
  healthy app evidence but fails the wrapper's coverage assertion, so resume gates must
  pass the exact library total). **Device completion BLOCKED on free space**: the phone
  reports `freeDiskGB` 1, below the 2 GB threshold we reused from the PhotoKit-fetch
  guard, so the one-time pass correctly paused before its first batch (no done marker,
  no cursor/retry, 1,647 NULL scores remain, pre-fix entity rows). Vera did not lower the
  threshold or use the DEBUG override. **Sentinel AMENDED C-REDERIVE-5 as 5a**
  (2026-12-13, recorded `reports/governance/phase3-scope-review-2026-12-13.md` @ Sentinel
  `15c77f5`, main `396999f`): the pass pauses only below a **512 MB byte-level**
  write-only floor (`volumeAvailableCapacityForImportantUsage`, not the whole-GB integer,
  so a reported 1 GB is evaluated honestly); the 2 GB PhotoKit/scan floor stays unchanged
  and still governs every image fetch/index run. One pass-specific constant/predicate
  only — no new gate key, permission, table, or evidence field. Iris implemented it
  (`EntityRescore.diskFloorBytes = 512_000_000` + pure `isDiskTight(freeBytes:)`,
  `AppModel.currentFreeDiskBytes()`/`entityRescoreDiskIsTight()`; DEBUG override becomes
  bytes, so `0` pauses and `1` may run; override is never completion evidence), **merged
  on main at `c956242`** (harness 387/387; typecheck 0 errors, pre-existing warning kinds
  only; xcodebuild iOS 18.6 sim BUILD SUCCEEDED). **Vera's post-change gates (2026-12-13):
  PASS.** Sim gate: 23/23, 20 keys, `backupExcluded` true, p95 0.326 ms, 23-asset launch
  pass complete, 0 NULL. Device gate with `RESET_INDEX=0 COUNT=14979`: 14,979/14,979
  indexed, 0 failed, 547,855 lines, 50 hits, exactly 20 keys, `backupExcluded` true, p95
  3.743 ms, `freeDiskGB` 1 (≥1 GB from the byte source, above the 512 MB floor; no
  override). Completion from a deleted temp DB: `entities_rescored_v2` present, retry key
  empty `{}`, NULL scores **0** (was 1,647). Post-fix entity assets: date 1,707 (11.40%),
  phone 658 (4.39%), link 3,309, email 130, amount 1,167; date assets without a calendar
  shape 7.26% (was 87.43%) and no time-of-day/clock/relative rows. Swift/Python parity:
  87.17% exact, 99.53% verdict agreement. **Residuals routed:** phone is still 6.8× the
  reference (658 vs 97 assets) because NSDataDetector emits separator-formatted 7–9-digit
  candidates the reference pattern never generates — Echo decides candidate-generation
  alignment; date recall (1,707 vs 2,443) gets the same review. Cursor key retained and
  retry key present-but-empty after completion are harmless nits. Mid-pass kill/resume
  stays **NOT INSPECTABLE** (pass completed inside the gate window; recreating a mid-pass
  state would mean mutating the vault) — no resume claim is made. **Sentinel CONFIRMED
  C-REDERIVE-5a executed within scope** at `c956242` (byte floor, floor isolation, no new
  key/permission/schema/evidence field, 20 keys; independent harness 387/387): amendment
  recorded as satisfied. Sentinel's follow-ups: (1) Vera's metric label — answered: the
  7.26% is a **stored-row** metric over the 1,707 date-bearing assets, and all 141 "other"
  rows are weekday-prefixed calendar dates (2,114 stored date rows: 1,973 `calendar_date`,
  141 weekday-prefixed, 0 time-of-day/datetime, 0 clock, 0 relative/weekday-only; 124
  explained assets, 0 unexplained), i.e. expected trim behavior, not a v2 guard violation;
  (2) Echo's residual brief must stay local-only and
  aggregate; precision before recall with adversarial synthetic cases (amounts, order/
  account numbers, timestamps); any date broadening must preserve the calendar guard and
  the 7.26% improvement with a regression set; a rule change bumps the extraction version
  and re-derives (no mixed rules); entity rows stay out of exports and UI without Sentinel
  review; no new entity kinds/tables/columns/evidence fields.
- **Entity residual decision (2026-12-13, Echo, merged `885c7f5`)**: one root cause for
  both residuals — the port uses `NSDataDetector` as the candidate *generator* while the
  reference uses anchored regexes; the validators already agree (99.53% verdict
  agreement). 47-line synthetic probe (fiction ranges only) through the real Swift
  validators: date lines 11→20 of 20 reference, phone 15→5 of 5 reference, 0 port-only
  shapes either kind, 0 false positives on 8 negative lines. Recommended fix: generate
  phone candidates with the reference `_PHONE` shape and reject 7–9 digits without `+`;
  drop the detector's `.date` path and run `_DATE_MONTH`/`_DATE_NUMERIC` per line under
  the unchanged `isCalendarDate`; keep the detector for `.link`. Version bump + re-armed
  one-time pass (`entities_rescored_v3` done key) required because 14,979 stored rows
  become stale; bounded/512 MB-floor/aggregate-only pass unchanged. **Acceptance bar:**
  probe date 20 / port-only 0, phone 5 / port-only 0, negatives 0; then Vera on a fresh
  snapshot after fix + re-derivation — phone assets ≤ 130 (ref 97), date 2,400–2,460
  (ref 2,443), date-without-calendar ≤ 7.3% and not rising, time rows 0, NULL scores 0,
  `verdict_agreement` ≥ 99.0%, `mean_abs_delta` ≤ 0.01. **X1 does not depend on it** (no
  `Features/**` reader of `asset_entity`). Sequencing: X1 lands first; the entity fix
  gets its own commit and its own device window (vault mutation on single-instance
  hardware). **Sentinel APPROVED WITH CONDITIONS (2026-12-13, independently reproduced
  the probe):** (a) add `entities_rescored_v3`/`_v3_cursor`/`_v3_retry`, never delete or
  reset v2 keys; the v3 pass reuses the approved envelope unchanged (bounded batches,
  per-asset guard, retry cap 3, 512 MB byte floor, off-main, scan pause, aggregate-only,
  stored lines only); add a v3 key-isolation test (v2 marker must not short-circuit v3
  and vice versa) plus idempotent re-run; any further rule change needs a new version and
  device window. (b) Probe contract exact (20/0, 5/0, negatives 0) as an iOS test-target
  contract (synthetic fixtures only); existing suites (harness 387+, usefulness 17,
  phase0 6, typecheck 0 errors); device fresh-snapshot bar as above **and, if phone > 97,
  aggregate shape/digit-length buckets explaining the overage**; 20 gate keys,
  `backupExcluded` true, p95 < 30 ms, v3 marker set, v3 retry empty, v2 keys retained,
  snapshot deleted; record that `isCalendarDate` is month/day range validation
  (1990–2100), so `Apr 31`/`Feb 30` remain a disclosed limitation. (c) Own device window
  after X1 confirmed. (d) State the supported date grammar explicitly (English month +
  numeric only; day-month order, localized months, free-form phrases no longer detected)
  and the phone tradeoff (drops national-trunk `0xx…` and `1-800-…`); add an
  overlap/duplicate test (`Fri, Dec 25`, repeated values) with correct `line_id`; no new
  network/permission/entitlement/framework/table/column/gate key, entity rows out of
  exports. Record wording corrected in the memo (`83e181f`: "candidate generation", not
  "validators"). Iris implements only after X1 lands.
- **Phase 3 X1 built (2026-12-13, `agent/iris` @ `0856506`, unmerged, pending Sentinel)**:
  Cards screen in the Library toolbar (not a tab), newest-first list, explicit multi-select
  capped at 50 (44 pt marks, no Select All), "Export N…" bottom bar, batch sheet "Export N
  cards" with Markdown/JSON, count + total bytes, privacy footer; N=1 routes to the X0
  sheet and single-card filename. Pure `CardExport.batch/documents` (selection-order names
  `screenshot-vault-card-YYYY-MM-DD-NN`, cap/empty checks, existing serializer reused);
  `CardExportFile.writeBatch` writes N protected, backup-excluded temps all-or-nothing;
  `ActivityShareSheet` now takes `[URL]` (X0 passes exactly one) and presents one sheet.
  Evidence: harness 430/430 (43 new aggregate-only checks), typecheck 0 errors (two
  pre-existing warning kinds), xcodebuild iOS 18.6 BUILD SUCCEEDED; synthetic-data
  screenshots for the Cards list, 3-selected, batch sheet, N=1 X0 sheet, 50-selected cap;
  temp dir empty after dismiss/relaunch. NOT INSPECTABLE and not claimed: real share
  handoff / one sheet with N items, post-share cleanup after a genuine dismissal,
  airplane-mode identity, Files round-trip, forced failure panel, disabled-at-zero visual,
  VoiceOver/Dynamic Type on the new screens. Gate: sim/device runs stay on merged main;
  X1 does not touch gate keys (20). **Sentinel reviewed `0856506` (independent harness
  430/430; static scan clean): APPROVED WITH CONDITIONS — no code defect.** Conditions:
  (1) record-only C-EXPORT-1 wording amendment (single-card "one item"; batch = one share
  action carrying N ≤ 50 file items) — Nova updating `docs/specs/phase3.md`; (2) X1-4
  PARTIAL until `CardExportFile.writeBatch` failure cleanup has a harness test (valid
  first file + invalid second → throws, 0 prefix files remain) — Iris extracting
  `CardExportFile` to a Foundation-only `Data/` file so the harness can compile it;
  (3) X1-5 real share/cancel with N>1 stays NOT INSPECTABLE unless Vera can run it;
  (4) X1-6 airplane-mode identity is code-inspected only (no network API in the diff);
  (5) guard the N=1 route — `CardExport.documents` rejects a single-card batch
  (`CardExportError.singleCard`), tests for 1/2/50/51. Non-blocking: `recentCardsLimit`
  5,000 bound documented; X0's `try?` backup-exclusion unchanged.
- **Phase 3 X1 condition closure and merge (2026-12-13)**: Iris closed conditions 2 and 5
  at `d58a051` (parent `0856506`; 7 files, +252/−98). `CardExportFile` moved to a
  Foundation-only `Data/CardExportFile.swift` so the harness exercises the shared
  write/cleanup path; protection constants are `#if os(iOS)` (iOS keeps `.protectionKey:
  .complete` and `[.atomic, .completeFileProtection]` exactly; the non-iOS branch omits
  them because macOS rejects them with NSFileWriteNoPermission 513). New harness checks:
  writeBatch 2 valid → 2 files in order/2 URLs; sweep → 0; [valid, invalid
  `…-02/nested.md`] → throws NSCocoaError 4 (first write happened), 0 prefix files, nothing
  returned; 1→`singleCard` (md+json), 2→2, 50→ok, 51→`tooManyCards`. Harness 447/447;
  teeth check (deleting the catch) 446/1 with the exact failure; typecheck 0 errors;
  xcodebuild iOS 18.6 SUCCEEDED with `CardExportFile.o` in the app target. **Sentinel
  re-reviewed `0856506..d58a051`, independently ran 447/447 and reproduced the teeth
  check: APPROVED — merge both; the `#if os(iOS)` seam is accepted** (harness exercises
  control flow; production constants build-checked by xcodebuild). Evidence labels for
  Vera: X1-4 file-cleanup runtime-tested, UI failure/no-share half code-inspected only;
  X1-5 real share/cancel NOT INSPECTABLE unless achievable; X1-6 code-inspected only;
  protection constants runtime-exercised only by the sim/device write. Merged on main at
  `0427afc` (`--no-ff`, merge commit) on top of `f63985c`; merged-tree harness re-run
  447/447. **Vera's gate on `0427afc`: PASS** — sim 23/23 indexed, 0 failed, 939 lines,
  23 hits, exactly 20 keys, `backupExcluded` true, worst p95 **0.194 ms** (lineage
  0.326 ms); five synthetic preview screenshots (Cards list, 3-selected, batch sheet
  "Export 3 cards" / 3 files / 926 bytes / Markdown default / `-01` name, N=1 X0 sheet,
  50-cap); temp export dir 0 files before dismissal and after terminate+relaunch.
  X1 labels accepted as ruled: X1-1 PASS (static+harness; runtime 3/50), X1-2 PARTIAL
  (format switching code+harness, not tap-captured), X1-3 PASS, X1-4 PARTIAL (file
  cleanup runtime-tested, UI half code-inspected), X1-5 NOT INSPECTABLE (no tap
  automation; one controller with N URLs is static-only), X1-6 static PASS / airplane
  runtime NOT INSPECTABLE, iOS protection constants not runtime-exercised on this host.
  Human-only: real N>1 share/cancel, VoiceOver/Dynamic Type. Entity v3 build (Iris) runs
  in `agent/iris`; its device window follows on single-instance hardware.
- **Entity v3 candidate-generation fix merged (2026-12-13, main `68bbc7c`)**: Iris's
  `8f12be8` (parent `0427afc`; 8 files) + wording/test fixup `09f5b6c` (doc comment +
  harness only). Extractor: detector narrowed to `.link`; phone candidates generated by
  the reference `_PHONE` shape (lookaround digit guards) gated by the unchanged
  `validatedPhone` plus the 7–9-digit-without-'+' rejection; dates generated by
  `_DATE_MONTH`/`_DATE_NUMERIC` per line gated by the unchanged `isCalendarDate`; spans
  stored (not detector ranges); conflict resolution reserves every span (valid or
  rejected) so overlaps/repeats cannot duplicate rows. Rescore: `Keys` struct with
  `v2Keys` (kept readable, never written) and `v3Keys` (`entities_rescored_v3`/
  `_v3_cursor`/`_v3_retry`), `activeKeys = v3Keys`; envelope unchanged. DB selector takes
  the generation; no schema change. Harness: verbatim 47-line synthetic fixture +
  reference-derived expected table (20/21 dates, 5/18 phones, 0/8 negatives), exact spans,
  8 rejected shapes, overlap/dedupe with line_id, **reachable rejected-span reservation
  case** (a 16-digit `+` phone candidate rejected over the reference cap suppresses the
  valid numeric date nested inside it; the independent trailing date survives with its
  line_id), and v2/v3 key isolation. **Echo APPROVED** (patterns byte-equivalent, guard
  redundant against reference shapes, expected JSON re-derived from `entities.py` with 0
  mismatches; no FTS impact). **Sentinel CONFIRMED** the exact-rule diff vs conditions
  (a)–(d), independently re-ran 649/649, and required only two non-blocking wording
  fixes (phone limitation narrowed to the 3-4-4 trunk / 1-800 / 4-3-3 / bare ten-digit
  shapes; `Apr 31`/`Feb 30` caveat scoped to month-name dates). Merged-tree harness
  649/649 (Atlas). Vera's separate device window runs on `68bbc7c`: fresh snapshot; bar =
  phone ≤130 (shape buckets if >97), date 2,400–2,460, date-without-calendar ≤7.3% (expect
  ~0) and not rising, time rows 0, NULL 0, verdict_agreement ≥99.0%, mean_abs_delta
  ≤0.01, 20 keys, backupExcluded true, p95 <30 ms, v3 marker set, v3 retry empty, v2 keys
  retained, snapshot deleted; kill/resume likely NOT INSPECTABLE.
- **Entity v3 device window PASS (2026-12-13, `68bbc7c`)**: sim gate 23/23, 0 failed, 939
  lines, 23 hits, 20 keys, `backupExcluded` true, p95 0.330 ms; sim DB `entities_rescored_v3`
  set, retry absent (erased sim has no v2 keys). Device `RESET_INDEX=0 COUNT=14979`:
  14,979/14,979 indexed, 0 failed, 547,855 lines, exactly 20 keys, `backupExcluded` true,
  p95 3.825 ms, no override. Temp snapshots (quick_check ok, deleted): v3 done set, v3
  retry `{}`, v3 cursor present; **v2 done/cursor/retry unchanged (salted SHA-256 3/3)**;
  NULL scores 0. Entity rows/assets: date **3,180 / 2,441** (ref 2,443; bar 2,400–2,460),
  phone **71 / 56** (ref 97; bar ≤130 — now below reference, a recall gap not an
  overage), amount 2,155/1,166, email 199/130, link 4,687/3,309. Calibration:
  `verdict_agreement` **0.9992**, `mean_abs_delta` **0.000931**, all 3,180 date rows
  `calendar_date`, date-without-calendar assets **0.0%**, time-of-day/clock/relative
  rows **0**. Every bar PASS; kill/relaunch mid-pass NOT INSPECTABLE (observed mid-flight
  with cursor present and completed inside the window; re-arming would mutate v3 meta
  keys — no resume claim). Disclosed: month-name dates are day-range validated
  (`Apr 31`/`Feb 30` pass); numeric dates calendar-validated. Phone 56 vs 97 stays an
  optional Echo follow-up direction, not a blocker. Phase 3 X1 and entity v3 are both
  signed; remaining are human-only checks and workstream B under C-SEM-6.
- **Sentinel closed v3 (2026-12-13)**: execution within the approved envelope confirmed;
  tree identical to `09f5b6c` post-merge; 649/649 re-run; both gate files exactly 20 keys;
  no DB artifacts retained; the four phone/date limitation wording corrections are in;
  mid-pass resume NOT INSPECTABLE (not a bar item); phone recall below reference remains
  Echo's retrieval-fidelity lane.
- **C-SEM-6 offline proof merged (2026-12-13, `022d01b`, Echo)**: verdict **NOT
  INSPECTABLE / NO-GO on iOS**. Static: `sentenceEmbedding` ios 14.0+, NaturalLanguage has
  no CFNetwork/URLSession linkage, weights are an OS MobileAsset (`sentence.dat`,
  2,634,568 B) outside the framework bundle. Runtime: model **absent** on iOS 18.6 (22G86)
  and iOS 27.2 sims (0 `AssetsV2` dirs); macOS 27.2 loads en 512/rev 1, zh-Hans 640, ja
  absent. Trace (`lsof -a -i -p`, 20 ms, with a working positive control: 36 sockets on
  loopback vs 0 for the embeds) is clean only on macOS — host ≠ device, so no iOS claim.
  Equality: Float16 byte-identical across processes, 200 embeddings 345 ms. Storage at
  N = 14,979: row-per-asset f16 **20.50 MB FAIL** (SQLite spills > ~1,004 B); chunk-256
  passes 15.63 en / 19.47 zh; Int8 7.96/9.88 — §4.3 must be amended before any
  implementation. S3-3 synthetic paraphrase hit@10 **11/20** vs the 12/20 threshold
  (wording-sensitive; failures are abstract nominal pairs). Content-line filter R1–R7
  frozen; R4 (normalized length < 2) is an addition needing Sentinel sign-off.
  Disclosed residuals: MobileAsset delivery is OS-controlled; a revision bump can change
  vectors; `sentenceEmbedding` returns nil rather than throwing on iOS 18.6; CoreAnalytics
  is linked privately (no socket seen); the trace observes the app process, not daemons.
  **Semantic search is parked**: no production code, index, or toggle exists. Thresholds
  and human labels stay frozen. **Sentinel's ruling (2026-12-13)**: NOT INSPECTABLE
  accepted as the compliant C-SEM-6 outcome; an OS-delivered MobileAsset is conditional
  availability, not a "fresh, never-networked device" guarantee, so B requires a model
  present on such a device plus a clean iOS runtime trace (a spec amendment, not a
  waiver); no device probe authorized, no device mutation or signing use, ja-JP
  unsupported; filter R1–R7 signed off including R4 as a **semantic-only** precision
  filter — amend §4.1 to include R4, add its known chrome false-drops to the self-test,
  never apply R4 to FTS/OCR/deletion/evidence; §4.3 amendment is a precondition (reject
  row-per-asset, require chunk-256 fixed stride; Atlas ruled the 20 MB ceiling is a pilot
  TOTAL, so at most one language index is enabled at a time and en 15.63 + zh 19.47 cannot
  coexist; hard fail/feature-off over budget, never truncation; Float16 baseline, Int8 only
  after C-SEM-9); S3-3 stays 11/20 and the threshold is not lowered. Sentinel's tracked
  closure addendum (`reports/governance/csem6-ruling-2026-12-13.md`, `17d28b5`) records
  conditions 4/5 closed — filter self-test 9/9 (`dc895c6`), spec §4 amended (`3c5d235`
  plus Atlas clarity `eaad468`), no `ios/` change in the chain. Workstream B resumes
  only under a new scoped brief; otherwise it stays unshipped. Phase 3 delivery is
  therefore X1 + entity v3.

### 2026-12-13 — Phase 4 scoping (reviewed deletion) — draft merged

- Nova's `docs/specs/phase4.md` merged at `a386148` (draft; Sentinel's C-DEL scope review
  is the gate). Spec only: no deletion code, no `performChanges`, no schema change, no new
  permission, no tab change. One Atlas integration edit fixed the p95 attribution
  (Phase 2 exit 4.8 ms; entity-v3 window 3.825 ms).
- **Atlas rulings (spec §8 numbering):** (1) entry is a **Cleanup** action in the Review
  footer — no fifth tab, `-initial-tab` untouched; (2) cap **50**, matching export, enforced
  at selection and before execution; (3) Not-useful assets with no OCR text and no
  non-empty card are **excluded** (nothing to review), and a card-linked but unscored
  asset is **held until scoring**; (4) **Keep wins** over card linkage — excluded until the
  user changes the label; (5) **no in-app undo** — Recently Deleted is the only recovery
  path; (6) **no per-asset deletion log**; the early `delete_log` sketch is superseded by
  privacy minimization, deletion leaves no history row; (7) remove the deleted asset's own
  rows in one transaction per asset, **including the FTS rows**, cards and all other vault
  rows untouched; (8) per-asset delete from detail or search stays **out of scope**.
  `asset_decision` cascades with the asset; no tombstone unless Sentinel requires one.
- Sentinel asked for canonical C-DEL-1…n and rulings on: `.limited` Photos access
  (proposal: cleanup requires `.authorized`), iCloud-only originals offline (failure is
  reported; no network access added), Recently Deleted retention copy (never name a day
  count), interrupted-batch reconciliation (transient pending-batch marker vs a
  PhotoKit-missing reconciliation pass), audit vs no record, tombstone vs row removal.
- No bot may implement any of this until Sentinel approves the scope and Atlas gives a
  go-ahead; device deletion runs need explicit user approval and synthetic fixtures.

### 2026-12-13 — Phase 4 scope APPROVED WITH CONDITIONS (C-DEL-1…7)

- Sentinel's review `reports/governance/phase4-scope-review-2026-12-13.md` merged at
  `f844cce`: **APPROVED WITH CONDITIONS**, scope only — no production code,
  `performChanges`, schema, permission, tab, or gate-key change approved by the review
  itself. Canonical conditions: **1** confirmed selection only (two candidate classes,
  Keep/Review and no-content excluded, Keep wins, card-linked unscored held until scoring,
  50-cap, no Select All, one batch, one `performChanges`); **2** per-item text review with
  an off-by-default ack, one alert, cancel/background performs nothing; **3** aggregate-only
  evidence, no per-asset log, `delete_log` superseded, gate stays 20 keys, no DEBUG deletion
  key; **4** Recently Deleted only — no undo/restore/empty/permanent delete, no day count
  (approved copy exact); **5** `.authorized` required, `.limited` blocked, re-check before
  T2 and the change, no add-usage/entitlement/network, offline iCloud failure = stayed;
  **6** protected backup-excluded transient marker (PhotoKit IDs only, no new table/column)
  plus marker-scoped launch reconciliation, no broad missing-asset sweep, no auto-resume;
  **7** row removal (asset + cascade + FTS, per-asset transaction), no tombstone, cards
  survive.
- Nova folded all seven into `docs/specs/phase4.md` with the canonical text verified
  token-identical to the review (`89ee12e`, merged `190c0d4`); the §3.2 class-B row now
  requires a score and D1 gained a card-linked-unscored fixture.
- Iris implementation is in progress under these conditions; no PhotoKit deletion is run
  in the build task. Integration requires Sentinel's code-scope review; a runtime deletion
  test requires a dedicated synthetic library, and a device deletion run needs explicit
  user approval on top of it.

### 2026-12-13 — Phase 4 code-scope review + closure (C4-1…C4-10)

- Iris's implementation on `agent/iris` (`cf26749`, footer copy `8f64ac3`) has one
  `performChanges` site (`CleanupPhotoLibrary.deleteConfirmedAssets`, `deleteAssets`,
  nil fetch options, `.authorized` only), marker-before-PhotoKit ordering, presence
  before/after classification, row removal only on PhotoKit-absence evidence, and
  marker-scoped launch reconciliation.
- Sentinel's code-scope review (`reports/governance/phase4-code-scope-review-2026-12-13.md`,
  merged `a1fb7fd`; delta addendum `3a9f3ab`) ruled **APPROVED WITH CONDITIONS** C4-1…C4-8:
  re-verify the reviewed batch inside the run before any mutation; invalidate acks on
  snapshot change; a failed marker clear must not report the marker gone; never clear the
  marker when rows were not removed; exact Recently Deleted copy with exact-string
  assertions; SQL/Swift card-content parity; no trapping duplicate-ID uniquing; pin
  requestFailed+absence as a claim bucket, not a retention bucket. Rulings: requestFailed
  + successful absence removes rows (test-pinned); the clear-flag gap is real (C4-3);
  trapping initializers are not shippable; eligibility parity held except malformed
  fields_json.
- Iris closed C4-1…C4-8 at `71bb35f` (harness 869/869, typecheck 0, Debug/Release
  BUILD SUCCEEDED). Nova ruled the C4-5 copy in spec §8 ruling 14 (`89e6ca5`, merged
  `74505b8`): footer and index-failure body are the exact approved sentence
  "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to
  restore them."; `unverified` stays as pre-existing §3.6 tier-4 status copy. Nova also
  replaced the Review-tab footer with the shipped line (`9d6c55b`; code `8f64ac3`) and
  refreshed the capture-filter quotes (`d291d61`).
- Sentinel's re-review (`reports/governance/phase4-code-scope-rereview-2026-12-14.md`,
  merged `3b1720a`) **CLOSED C4-1…C4-8** (C4-6 partial only for damaged cards) and opened
  two blockers: **C4-9** — a malformed card row must decode fail-closed (content-free),
  never abort the whole C0 candidate read; **C4-10** — the orchestrator must keep
  main-actor state on the main actor and run row removal off it (strict-concurrency warns
  at `AppModel.swift:803`; `removeDeletedAssets` uses `queue.sync`). Re-review evidence:
  independent harness 869/869, Debug+Release builds with `CODE_SIGNING_ALLOWED=NO`.
- Pre-device gate: Vera measures C0 candidate-read latency on a synthetic 14,979-row
  vault (provisional budget p95 ≤ 500 ms, p50 ≤ 250 ms) after merge; no PhotoKit deletion
  is authorized by either review.
- **C0 latency budget (Atlas, 2026-12-14): RATIFIED** p50 ≤ 250 ms / p95 ≤ 500 ms for
  the C0 candidate read on the synthetic 14,979-row vault, realistic mix as the gate
  profile and dense-eligible as an upper-bound diagnostic only (Vera's harness,
  `benchmarks/cleanup_latency/`, merged `130fc72`). Early evidence at `71bb35f`:
  realistic p50 34–36 ms, p95 39–48 ms (PASS, ≈10× headroom); dense p50 234.6 ms,
  p95 309.4 ms (PASS, 6% p50 headroom). No LIMIT rewrite is required before device use
  unless the merged-main rerun exceeds the budget; device numbers stay unmeasured until
  the approved synthetic-library run.

### 2026-12-14 — Phase 4 reviewed deletion MERGED (`1c90ee3`)

- Sentinel's closure review (`reports/governance/phase4-c4-9-c4-10-closure-2026-12-14.md`,
  merged `67920b2`) is **APPROVED** for `6ecdaff` — C4-9 (tolerant per-card decode:
  a damaged card is content-free, never an abort and never eligibility) and C4-10
  (`@MainActor` orchestrator, async `removeRows` on a detached task; strict-concurrency
  warning gone) closed; C4-1…C4-8 regression-checked intact. Sentinel independently
  reran the harness (895/895) and Debug+Release builds.
- `agent/iris` merged at `1c90ee3`; merged-main harness re-run by Atlas: 895/895 PASS.
  The Cleanup flow is the app's only `performChanges` site and remains spec- and
  code-scope conformant; no PhotoKit deletion has been run anywhere.
- Remaining Phase 4 evidence: Vera's formal C0 rerun on merged main with Echo's hardened
  benchmark (oracle teeth, iteration floor, realistic-only exit, db-path safety), the
  D1–D8 aggregate checks, and the sim gate. Device deletion is deferred behind explicit
  user approval on a synthetic library; tap/VoiceOver/Dynamic Type/Recently Deleted
  placement stay human/NOT INSPECTABLE.
- **Phase 4 aggregate evidence complete (2026-12-14).** Vera on merged main (`1817041`,
  hardened harness): sim gate PASS (23/23 indexed, 0 failed, 939 lines, 23 hits,
  gate.json exactly 20 keys, backupExcluded true, p95 0.31 ms); D1 C0 PASS with the
  plan-derived oracle 10/10 (realistic 1,980 eligible, returned 500, first_call 36.1 ms,
  p50 35.8, p95 41.2, p99/max 80.8 against the ratified 250/500 budget; dense diagnostic
  p50 231.3, p95 240.1; iterations < 20, non-temp paths, and markerless files all exit 2
  untouched); D2–D7 PASS (single `performChanges` site, no purge, card rows survive,
  marker ordering, privacy sweep, exact copy). Echo's hardened harness merged at
  `1817041`. Remaining: human-device checks (tap paths, VoiceOver, Dynamic Type,
  Recently Deleted placement) and any device deletion run — still blocked on explicit
  user approval on a synthetic library (signing expires 2026-12-18).
- **Phase 4 R1 (2026-12-14).** Owner feedback on the shipped flow: Cleanup must behave
  like Photos' delete (any text-reviewable screenshot selectable) and C0 must offer
  Select All with a Keep/back-out path. Nova's amendment `b1b5cc1` ruled by Sentinel
  `18c8af7` (`reports/governance/phase4-r1-scope-review-2026-12-14.md`): **APPROVED WITH
  CONDITIONS**, A-1…A-5 under R1-1…R1-9, merged `11c8517`. Binding points: candidate =
  indexed with non-whitespace OCR or a non-empty saved card (C4-9 tolerant read; damaged
  card alone = zero-content); zero-content unselectable, counted, filter-reachable;
  Kept selectable only by explicit tap, never bulk-selected, exact T1 line, strict
  exclusion as fallback; Select All in-memory only (0 PhotoKit/vault/marker writes),
  exact filter-specific count/order, ≤50 including existing Kept selections, 51st
  manual refused, no silent growth; filter change in select mode clears selection/acks
  with the list-changed notice (Sentinel's preferred branch). Canonical C-DEL-1 replaced
  by Sentinel's §7 paragraph pre-code (Nova), D9–D12 amended + D13 added. 50-cap
  unchanged (Atlas ruling 16); "restore" = Keep/back-out before the single confirm;
  Recently Deleted only, no in-app restore. Iris implements only after the amendment;
  Sentinel code-scope, Vera D9–D13 + first-page p95 ≤ 500 ms re-measure, then a
  synthetic-fixture device run of the new flow (already-approved scope).

### 2026-12-14 — Phase 4 R1: Photos-like cleanup, ruled and in implementation

- Product-owner feedback on the shipped Cleanup flow: any text-reviewable screenshot should be
  selectable (Photos parity), and C0 needs Select All plus a Keep/back-out path.
- Nova's spec amendment `b1b5cc1`; Sentinel's scope review
  `reports/governance/phase4-r1-scope-review-2026-12-14.md` (`18c8af7`) is APPROVED WITH
  CONDITIONS — A-1…A-5 under R1-1…R1-9 — merged `11c8517`.
- Canonical C-DEL-1 replaced verbatim with Sentinel's §7 paragraph; §3.2–§3.4, §6.8, §7
  (D9–D13), and §9 updated (Nova `a2ee2ec`, merged `51d194b`; Atlas independently verified the
  paragraph is byte-identical under whitespace normalization).
- AGENTS.md and DEV_PLAN.md record the ruling (`ce54a9f`). Iris's R1 implementation is in flight on
  `agent/iris`; no R1 code is on main.
- Documentation restructure this date: PLAN / REQUIREMENTS / TECH_DESIGN / WORKLOG split out of
  DEV_PLAN v2; DEV_PLAN becomes an index + decision log.

### 2026-12-14 — Phase 4 R1 merged and gated

- Wave head frozen at `717c6a8` (Iris's `1f7b400` + docs-only main). Atlas pre-verified:
  harness 1009/1009, typecheck 0 errors (iPhoneOS 27.2 SDK), merge-tree clean.
- Sentinel's single wave-boundary review
  (`reports/governance/phase4-r1-wave-review-2026-12-14.md`, `a753eff`) is **APPROVED**:
  R1-1…R1-9 closed for statically/harness-verifiable parts; O-1…O-4 are non-blocking
  observations.
- O-1 fixed by Iris at `2ddd547`: Select All walks the active filter in shipped keyset
  order to `min(50, eligible)`, bounded by a page budget and a non-advancing-cursor break,
  generation-guarded, in-memory only; the cap notice appears only when the cap actually
  blocked the fill. Harness 1040/1040 (+31 D9.9 checks, with teeth checks failing the old
  condition and the one-page walk); typecheck 0 errors; Debug build succeeded.
- Echo rewrote `benchmarks/cleanup_latency/` for the R1 first-page pair
  (`cleanupCounts` + `cleanupPage(.all, nil, 200)`) at `8b7d39c`, keeping the plan-derived
  oracle, ≥20-iteration floor, realistic-only exit, and DB-path refusal; realistic run
  p50 50.4 / p95 64.9 ms, full keyset walk match, negative checks exit 2.
- Main: R1 `0d98c13`, ruling `519c3e5`, benchmark `db5504c`, O-1 `6045d3b`.
- Vera's gate at `6045d3b` is **PASS WITH GAPS**: harness 1040/1040; sim gate 23/23,
  0 failed, 939 lines, 23 `duolingo` hits, exactly 20 keys, `backupExcluded` true, worst
  p95 0.631 ms; C0 realistic p50 44.9 / p95 46.7 ms (bar 250/500), dense diagnostic
  85.2/87.5 ms; seven synthetic preview screens; guardrail audit one `performChanges`
  site, identifiers-only marker, no new permission/network/schema. Gaps: tap paths,
  Recently Deleted, VoiceOver, Dynamic Type, `.limited` state, device C0 are
  NOT INSPECTABLE. No device deletion was run.

### 2026-12-14 — Phase 4 R2 (tag groups, selection action) merged and gated

- Product-owner ask: a screenshot's tag stays editable, tags sit on top and group the
  list, multi-select/Select All work with and without a chip, and Cleanup is an action on
  the selection instead of a footer entry. Nova folded this into the binding spec
  (§3.3 grid + chips, §3.4 badge vocabulary, §3.7 identifiers/VoiceOver, §9 R2 row).
- Iris rebuilt Review as a paged chip-grid (`8866bbc`, harness 1203/0, typecheck 0
  errors against iPhoneOS 27.2 SDK, sim gate 23/23): chips All · Unreviewed · Keep ·
  Needs a look · Not useful with exact counts summing to All, default Unreviewed;
  zero-content reachable only via the "N have no text to review." entry (not a chip,
  never selectable); 200-tile keyset paging; toolbar tag menu for batch tag changes;
  3-slot select bar (Keep back-out · Select All · **Review N…**, disabled at 0); footer
  Cleanup entry removed; browse tap enters select mode and seeds T1 with that one item.
  `cleanup.filter.*` identifiers replace `review.chip.*`.
- Echo re-pointed the gated C0 benchmark to the real R2 first-page pair
  (`reviewSelectionCounts` + `reviewChipPage(.unreviewed, nil, 200)`) and the Select-All
  walk at `aea2085` (merged `d7a923e`): 13/13 oracle, teeth checks (wrong chip page,
  cap-room 49) exit 1, safety negatives exit 2.
- Vera's full gate at `d7a923e` is **PASS**: own C0 first paint p50/p95/p99 48.78/56.60/62.90 ms and
  Select-All walk 73.92/80.84/87.25 ms (bars 250/500), sim gate green, guardrails intact.
- O-1 (tile VoiceOver strings not the §3.7 wording) fixed by Iris at `5881426` (merged
  `9e6c582`), +24 harness checks. Vera's delta gate at `9e6c582` is **PASS**: harness
  1227/0, sim 23/23, 939 lines, 23 hits, exactly 20 gate keys, `backupExcluded` true,
  worst p95 0.223 ms.
- Dispositions: O-2 (unreachable `.inCard` filter row, harness-asserted) documented
  residual; O-3 (Select All under a non-newest sort fills the rendered/loaded tiles
  rather than every matching row) accepted as the rendered-scope reading, keyset paging
  retained; O-4 (overlay labels "Screenshot"/"Checked"/"Not checked", §3.7 silent)
  non-blocking, Nova to confirm wording.
- NOT INSPECTABLE: every tap path, real PhotoKit deletion and Recently Deleted,
  VoiceOver speech/focus, Dynamic Type runtime, `.limited` as a real permission state,
  device C0/frame pacing. The R2 device build is installed on the connected iPhone; the
  six-fixture tap pass (unlock → Review → chips → Select All → Review N… → per-item
  reviewed → Delete → iOS confirm → Recently Deleted) remains with the product owner.
  No deletion has been run.

### 2026-12-14 — Phase 4 R2.1: per-item acknowledgement removed

- Product-owner ruling: Delete must be available directly with Keep; the per-item
  **I reviewed this** toggle is not wanted. Atlas surfaced the C-DEL-2 impact and asked;
  the owner chose "keep T1, enable Delete": T1 still shows every selected screenshot's
  date/tag, recognized text, saved cards, and **Keep in Photos**, and
  **Delete N screenshots…** is enabled on entry for a non-empty, reviewable batch (1–50).
- Nova amended the binding spec (`4945653`): §3.1/§3.4/§3.7/§3.8 T1 rows, §4 safety rows,
  §6 C-DEL-1 tail clause and the whole C-DEL-2 paragraph, §6.8 A-3, §7 D2/D11/D15/D16,
  §8 rulings 17/19/22, §9 approval row. `cleanup.review.ack` is retired; T1 VoiceOver
  focus goes to Keep in Photos / Delete, which announces enabled.
- Iris (`ab85946`) removed the toggle, `ackBinding`, `allReviewed`, `CleanupCopy.ackTitle`,
  the `CleanupSelection.acknowledged` API, both `retainedAcknowledgements` overloads, and
  the review-state helpers; `canDelete` = non-empty and `CleanupBatch.isReviewable`; the
  same gate guards `requestConfirm`. Harness −11 ack checks +4 `isReviewable` gate checks
  → 1220/0; typecheck 0 errors (iPhoneOS 27.2 SDK); Debug build OK; her own sim gate PASS.
- Merged `0c047fb` (code) and `855c044` (spec). Atlas on merged main: harness 1220/0,
  typecheck 0 errors, sim gate PASS (23/23, 939 lines, 23 hits, 20 keys,
  `backupExcluded`).
- Vera's independent gate at `855c044` is **PASS**: harness 1220/0; typecheck 0 errors;
  sim gate PASS with a fresh `gate.json` (worst p95 0.617 ms); four fresh synthetic T1
  screens (no toggle, Delete enabled on entry at 1 and 2 items, Kept line intact, T2 copy
  unchanged); static audit — one `performChanges`, cap 50, `.limited` blocked at four
  layers, pre-confirm `verifyCleanupBatch` and orchestrator C4-1 re-verify intact, no
  plist/entitlement/DDL/network diff. C0 declared delta (no query/SQL/schema change).
- NOT INSPECTABLE: every tap path, the SwiftUI alert handoff, the PhotoKit system dialog,
  real deletion and Recently Deleted, VoiceOver speech/focus, Dynamic Type, `.limited` as
  a real state, device pacing. The six-fixture device tap pass stays with the product
  owner; no deletion has been run. The C-DEL-1 clause change is carried in Sentinel's
  final sign-off diff.

### 2026-12-14 — Phase 4 R2.1 device tap pass: product-owner reported PASS

- After the unlocked-phone relaunch of the `1a6ef62` Debug build, the product owner ran
  the R2.1 tap pass on the six synthetic fixtures and reported it **PASS** ("consider
  this part passed"). Covered by the owner report: Review chips, single/multi selection,
  Select All, **Review N…**, T1 with text and **Delete** enabled on entry, the single
  confirm alert, the iOS system dialog, real PhotoKit deletion landing in Recently
  Deleted, and the Keep / Done back-outs.
- Evidence class: **owner-confirmed human evidence — NOT INSPECTABLE by bots.** Bots
  cannot tap the device; no simulator/device screenshot or count was taken from this run
  and none is claimed. Per the aggregate-only rule, no per-asset log is kept.
- Effect on the plan: the Phase 4 device-side deletion evidence is closed on the owner
  report (no deletion code or guardrail changed). Still open as human tasks: VoiceOver
  speech/focus, Dynamic Type AX-XXXL, real N>1 share/cancel and airplane-mode identity,
  and signing renewal before 2026-12-18.

### 2026-12-14 — Next phase chosen: Phase 5 minimal editor (spec first)

- After the owner reported the R2.1 device pass, Atlas asked which phase follows; the
  product owner chose **Phase 5 — minimal editor** (crop / annotate / redact) over Phase 6
  release hardening. Phase 6 remains unscoped and carries the 2026-12-18 signing deadline.
- Charter rule applies: spec before code. Nova drafts `docs/specs/phase5.md`; no editor
  code until the spec is approved. The hard constraints stand — no image or thumbnail
  storage in the vault, no Photos mutation, no new permission/entitlement/network/third-
  party SDK without an explicit privacy review; the share sheet stays the only egress.
- Still open human tasks: VoiceOver speech/focus, Dynamic Type AX-XXXL, real N>1
  share/cancel and airplane-mode identity, signing renewal before 2026-12-18.

### 2026-12-15 — UX simplification (3 tabs) + combined screenshot-content export

- Product-owner ask: the 4-tab shell was not user-friendly, and the remembered requirement
  to export screenshot text content to a file before deleting originals was missing. After a
  real-app comparison (Apple Photos, OCR/text-scan apps) the owner accepted the plan: then
  "ok, use above info to update related docs/ then implemente the change".
- Accepted plan: **three tabs — Library (0) · Review (1) · Cards (2)**; Search moves into
  Library as the system search bar; Scan becomes a sheet opened from a Library status pill
  (plus Review's empty-state **Open Scan** and Search's **View scan**); auto-scan runs once
  per launch when Photos access is already granted (never prompts; DEBUG opt-outs `-gate`,
  `-no-auto-scan`, preview args, low-disk, already scanning). Review select bar becomes
  **Keep · Export N… · Review N…** with Select All/Deselect All in the toolbar
  (`ReviewSelectionBar`; `CleanupActionBar` unchanged for CleanupView). New combined
  content export: **one Markdown file** (`screenshot-vault-contents-YYYY-MM-DD.md`) holding
  each of 1–50 selected screenshots' OCR text and saved cards, reusing X0 escaping/field
  allowlist, no identifiers, protected/backup-excluded temp file in `tmp/ContentExport/`,
  written only on **Share…**, swept on dismissal and launch. Detail gets **Export text** and
  **Save as card**; C0-empty copy reads "Index your screenshots in the Library first. Nothing
  is deleted automatically."
- Code (uncommitted working tree on `main`): new `Data/ContentExport.swift`,
  `Data/ContentExportFile.swift`, `Features/ContentExportSheet.swift`; edited
  `App/AppModel.swift` (selectedTab comment, showsScanSheet, autoScanIfNeeded,
  loadContentExportItems), `App/RootView.swift` (3-tab shell, Scan sheet, gate selects tab 0),
  `App/ScreenshotVaultApp.swift` (content-export launch sweep), `Features/LibraryView.swift`
  (search + status pill), `Features/SearchView.swift` (`SearchContent`), `Features/ScanView.swift`
  (`scan.done`), `Features/ReviewView.swift` (export bar, toolbar Select All, sheet,
  Open Scan), `Features/CleanupChrome.swift` (`ReviewSelectionBar`),
  `Features/AssetDetailView.swift` (Export text, Save as card), `Features/CardsListView.swift`
  (comment), `Data/Cleanup.swift` (empty copy), `Harness/run.sh` + `Harness/main.swift`
  (content-export checks + copy), `ScreenshotVaultUITests/DuolingoGateUITests.swift`
  (rewritten for pill → Scan sheet; XCUITest still cannot run on this host), regenerated
  `ScreenshotVault.xcodeproj/project.pbxproj` via xcodegen.
- Docs updated: `AGENTS.md`, `DEV_PLAN.md`, `docs/plan/PLAN.md`, `REQUIREMENTS.md` (F5.5,
  F9.1–F9.5), `NFR.md`, `docs/tech/TECH_DESIGN.md`, `TEST_PLAN.md`, this log; specs amended
  under product-owner direction while Nova is dormant (Nova copy review pending final
  sign-off): `phase4.md` (C0-empty row + UX revision note), `search-ux.md` (Search tab
  retired; View scan opens the Scan sheet), `phase3.md` (Cards is a tab), `capture-filter.md`
  (3-tab numbering, Save as card, Open Scan sheet), new `docs/specs/content-export.md`.
- Evidence: harness **1251/1251** (0 failed); `swiftc -typecheck` against iPhoneOS 27.2 SDK
  **0 errors**; simulator gate **PASS** — 23/23 indexed, 0 failed, 939 OCR lines,
  `duolingo` 23 hits, exactly 20 aggregate keys, `backupExcluded: true`, worst p95
  1.124 ms (`streak`; `duolingo` p95 0.425 ms), `freeDiskGB` 112; fresh
  `app-screenshot.png` visually verified (Library search field `duolingo`,
  "23 screenshots", result rows, 3-tab bar Library · Review · Cards). The gate ran with
  `-gate`, so auto-scan was opted out and the gate drove its own scan; the first
  `.notDetermined` launch did not prompt or scan.
- Device check (2026-12-15, unlocked physical iPhone, new Debug build installed, `-gate`
  resume run `RESET_INDEX=0 COUNT=23` so the real index was not reset): **PASS** —
  14,979/14,979 indexed, 0 failed, 0 pending, 548,026 OCR lines, `duolingo` 50 hits,
  exactly 20 aggregate keys, `backupExcluded: true`, worst p95 14.595 ms over the five fixed
  queries (gate 30 ms), `freeDiskGB` 1, all fail buckets/domains/codes and cloud/fallback
  counters zero. No deletion was run; this `-gate` run opts out of auto-scan, and taps /
  share handoff / VoiceOver / Dynamic Type remain human checks.
- NOT INSPECTABLE by bots: every tap path (status pill, Scan sheet Done, Select All in
  toolbar, Export N…, Export text, Share…), the real share handoff / Files round-trip /
  airplane-mode identity, auto-scan on a real `.authorized`/`.limited` launch, VoiceOver
  speech/focus, Dynamic Type at runtime, `.limited` as a real state, real PhotoKit deletion
  and Recently Deleted.
- Governance: no new permission, entitlement, background mode, network API, schema/index, or
  gate key; `gate.json` stays 20 aggregate keys; one `performChanges` site; C-DEL-1…7
  untouched. Sentinel remains dormant until final product sign-off. Not committed.

---

## Appendix A — Reference implementations from initial research

(Moved from the original plan. Ideas only; no code copied from GPL sources.)

| Project | What to borrow | License |
|---|---|---|
| [gyotaku](https://github.com/xevrion/gyotaku) | OCR → FTS5 → thumbnails → incremental desktop indexing; performance targets | GPL-3.0 (ideas only) |
| [Yank](https://github.com/koksalmehmet/yank) | SwiftUI + Vision OCR + searchable store + tags on iPhone | MIT |
| [Rewind](https://github.com/Boxxelf/Rewind) | PhotoKit screenshots + Vision + staged deletion UX | MIT |
| [RapidOCR](https://github.com/RapidAI/RapidOCR) | ONNX OCR engine for Phase 0 benchmark / fallback | Apache-2.0 |
| [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) | High-accuracy OCR, layout/table extraction, PaddleOCR-VL | Apache-2.0 |
| [Docling](https://github.com/docling-project/docling) | Layout/table → Markdown | MIT |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite + FTS5 on iOS | MIT |

---


## Appendix B — What we took from each plan

(Moved from the original plan; provenance of the v2 redraw.)

| Topic | Claude plan | Gemini plan | Redrawn decision |
|---|---|---|---|
| Runtime | Fully on-device | Thin iOS + Python backend | On-device default; Python lab/optional service |
| OCR | Vision multi-pass; RapidOCR ONNX fallback | RapidOCR/PaddleOCR backend; Vision pre-pass | Vision production; RapidOCR/PaddleOCR Phase 0 benchmark + optional escalation |
| Source app | Core ML thumbnail classifier | Heuristics + VLM using UI cues | Heuristics + aliases first; Core ML second; VLM optional |
| Filter | Rules then Core ML | Rules then local LLM/VLM | Rules then Core ML; VLM optional |
| Storage | SQLite FTS5, no full image | SQLite FTS5 + FastAPI | Same on-device storage; Python service optional |
| Deletion | User review + PhotoKit confirmation | Fast purge + verified purge | Adopt both: fast purge for junk, verified purge for useful, text review mandatory |
| Sync | CloudKit later, sync-ready schema | Not detailed | Adopt sync-ready schema from day one |
| Phases | 0–6, ~3.5–4 months | 4 phases | 0–6 with explicit gates; ~3.5–4 months |
| First step | 50–100 screenshots, Phase 0 | Validate Python engine first | Same: Phase 0 Python lab before Swift UI |

---


### 2026-12-15 — Use case 01 search rebuild (card grid, multi-select, drag-select, Manual check)

- Product-owner wireframe (`ios-image-app-usecase1-wireframe.html`) applied to search
  results: 2-column card grid, header "N results for “query”", Select mode with
  Select all/Clear all, tap or horizontal drag multi-selection, bottom bar
  **N selected of M · Manual check › · Export content · Delete**, Manual check pager
  detail with Flag | Confirm.
- Guardrail adaptations: Export opens the existing combined Markdown
  `ContentExportSheet`; Delete seeds the existing T1 `CleanupView(seededIDs:)` flow
  (text review → confirm → iOS dialog → Recently Deleted, no in-app undo); Flag/Confirm
  toggle existing review labels; no filenames/sizes; Kept never bulk-selected; 50-cap.
- New pure Data rules in `ios/ScreenshotVault/Data/SearchSelect.swift`
  (`SearchSelectionRules`, `SearchCopy`); `SearchResultsScreen` in `SearchView.swift`;
  Manual check support in `AssetDetailView.swift`; `AppModel.loadSearchResultDetails`.
- Evidence (working tree, uncommitted): harness **1308/0** (+57 checks); typecheck
  iPhoneSimulator27.2 SDK 0 errors; simulator gate **PASS** (23/23, 0 failed, 939 OCR
  lines, 23 hits, 20 keys, `backupExcluded` true, worst p95 0.592 ms); six synthetic
  preview screenshots verified (`reports/phase1/simulator/previews/`).
- NOT INSPECTABLE by bots: every tap path, drag-to-select, share handoff, real deletion,
  VoiceOver, Dynamic Type, `.limited` as a real state. Nova copy review pending final
  sign-off. Nothing committed.


### 2026-12-15 (later) — Use case 01 full interface rebuild (3-col grid, chips, half-sheet options)

- Wireframe rebuild follow-up: 3-column thumbnail grid, sort/filter chips (screenshots
  active, newest/oldest menu, source-app filter menu), long-press to enter select mode,
  select top bar Cancel · "Select"/"N selected" · Select all/Clear all, Manual check
  "Mark as checked", Export options half-sheet, delete seeds T1 review flow (no in-app
  undo).
- Guardrail adaptations: Images/Both and PDF/ZIP tiles disabled with "Not in this build"
  (image export needs privacy review); delete still goes through text review + iOS
  confirm + Recently Deleted.
- Evidence: harness **1322/0**; typecheck 0 errors (iPhoneSimulator27.2 SDK); sim gate
  **PASS** (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true, worst
  p95 13.916 ms); preview screens re-verified. NOT INSPECTABLE: taps, long-press,
  drag-select, menus, share handoff, real deletion, VoiceOver, Dynamic Type. Nothing
  committed.

## 2026-12-15 (later) — Single Library shell

Removed the 3-tab shell (`RootView` presents `LibraryView` directly; no tab bar, no Review/Cards tabs). Harness 1322/1322, typecheck 0 errors, sim gate PASS (23/23, 939 lines, 23 hits, 20 keys), screenshot verified without tab bar. Body files for Review/Cards retained but unreachable.

### 2026-12-15 — Select-mode scroll fix + detail entry

- Replaced grid DragGesture with horizontal-only UIPanGestureRecognizer (`SweepPanRecognizer`) on the enclosing UIScrollView so vertical scrolling works in select mode.
- Removed `Manual check ›` select-bar button and visible "Manual check" title; tapping a card in browse mode opens detail with `02 / 23` position, Prev/Next, Flag | Mark as checked. Select bar keeps Export content + Delete (same label font).
- Evidence: harness 1323/1323, typecheck 0 errors, sim gate PASS (23/23, 939 lines, 23 hits, 20 keys), select + detail previews verified.

### 2026-12-15 — Denser grid

4-column scaled-down tiles with one-line `Source · Date` caption in browse and select modes; removed separate select hint block. Harness 1326/1326, typecheck 0 errors, sim gate PASS, previews verified.

### 2026-12-15 — Plain-text-only export

Combined export now writes only OCR text per screenshot, blank line between screenshots, `.txt` file; removed headers, dates, counts, cards, escaping. Sheet copy/summary updated. Harness 1322/1322, typecheck 0 errors, sim gate PASS, export preview verified.

### 2026-12-19 — Recent search cache (top 5, editable)

- New `Data/RecentSearches.swift` (pure rules: trim, blank-ignore, case-insensitive dedupe, newest-first, cap 5; edit sanitizer; remove) and `AppModel` persistence in local `UserDefaults` (`search.recentSearches.v1`; no network, schema, logging, or gate key).
- Library shows up to five "Recent searches" chips under the search bar when the query is empty; tapping a chip runs the search. **Edit** opens a sheet to rename, remove, or clear entries. Queries recorded on keyboard submit, opening a result, entering select mode, or reusing a chip.
- Evidence: harness 1333/1333, typecheck 0 errors (iPhoneSimulator27.2 SDK), sim gate PASS (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true). Previews verified: `library-recents.png`, `library-recents-edit.png`. Tap/edit/persistence paths NOT INSPECTABLE by bots.
