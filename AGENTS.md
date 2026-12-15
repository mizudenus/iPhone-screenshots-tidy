# Screenshot Vault — agent team charter

The durable, shared operating contract for every agent or bot working in this
repository. Read this before changing code, plans, or designs.

## Product north star

A local-first iPhone app for screenshots: find any screenshot by the text inside it,
capture the useful content into editable cards, organize it, and only then offer reviewed
deletion of the originals. Apple Photos text search is known to miss screenshots (the
Duolingo case), so this app owns its OCR and its own full-text index.

## Current state (2026-12-12)

- Phase 0 is complete. Real gate: 23/23 Duolingo screenshots recovered by both Vision and
  RapidOCR and returned by FTS5. 115/115 content-token recall. See
  `reports/phase0/ENGINE_DECISION.md`.
- Decision: iOS uses Apple Vision on raw images, merged Latin/zh-Hans/ja-JP passes.
  No 2× preprocessing by default. RapidOCR stays an offline Python fallback.
- Phase 1 scaffold exists in `ios/` (SwiftUI, PhotoKit, Vision, SQLite FTS5). It
  typechecks against the iOS 18.5 SDK; the database and the OCR→FTS pipeline pass macOS
  harness tests.
- Simulator gate PASSED on 2026-12-11 and re-PASSED on 2026-12-12 on merged `main` with
  the search-state deltas and vault backup exclusion: iPhone 16 Pro simulator / iOS 18.6,
  clean Photos library with the 23 samples, `indexed 23 / failed 0`, 939 OCR lines,
  `duolingo` returns 23, `backupExcluded: true`, worst p95 0.24 ms. See
  `reports/phase1/simulator/` (`gate.json` is aggregate-only). Reproduce with
  `scripts/sim_gate.sh` (headless, DEBUG `-gate` launch argument).
- Search UX wave (2026-12-12): Nova's spec ruling merged (system search-bar hint accepted
  as a Phase 1 limitation, §11.1); Iris's S0 copy, `search.state.results` identifier, and
  single settled-search VoiceOver announcement merged; DEBUG `-initial-tab` and aggregate
  `failBuckets` added. Re-gated on the merged build: 23/23, 939 lines, 23 hits,
  `backupExcluded: true`, worst p95 0.85 ms, and the S0 screen visually verified
  (`search-empty.png`). `gate.json` now has 13 keys (adds integer-only `failBuckets`).
- Physical-device gate (2026-12-13): **PASS**. Full capped run: 1,100/1,100 indexed,
  0 failed, 40,181 OCR lines, `searchHits` 50 for the fixed `duolingo` query,
  `backupExcluded: true`, worst p95 6.54 ms (gate 30 ms), `freeDiskGB` 1. Evidence:
  `reports/phase1/device/run-2026-12-13-1100-pass/` (aggregate-only, gitignored).
- Phase 1 exit (2026-12-13): Vera's review (`reports/phase1/exit-review-2026-12-13.md`,
  gitignored) is **READY TO SIGN**; all four device criteria PASS. Sentinel co-signed the
  privacy exit (`reports/governance/phase1-exit-cosign-2026-12-13.md`, tracked).
- Phase 2 started (2026-12-13): Stage A merged at `ce37054` (low-disk preflight guard,
  DEBUG `-fail-inject`, `asset_entity` extraction, keyword-only source-app guesses).
  Sentinel's scope review (`reports/governance/phase2-scope-review-2026-12-13.md`) is
  APPROVED WITH CONDITIONS; export UI must meet C-EXPORT-1…7 before acceptance. Still
  queued: device full-library pass, on-device retry/VoiceOver/Dynamic Type checks; signing
  expires 2026-12-18.
- Device diagnosis chain (2026-12-12/13): (1) main-actor `meta(for:)` over all 14,978
  assets caused `0x8BADF00D` scene-update watchdog kills — enumeration now runs off-main
  and stops at `scanLimit` (`PhotoLibrary.scanMetas(limit:)`); (2) the remaining per-asset
  failures were `CloudPhotoLibraryErrorDomain:1005`, an iCloud-original fetch refused
  because the phone had under 1 GB free — after freeing ~2 GB, 300/300 and then 1,100/1,100
  indexed cleanly. The fast path keeps `isNetworkAccessAllowed` to materialize offloaded
  originals for OCR; a one-shot `PHAssetResourceManager` fallback exists but was not
  needed on the passing runs (`fallbackAttempted` 0). `gate.json` now has 20 keys
  (aggregate counters only: `failDomains`, `failCodes`, `failCloud`, `failProbe`,
  `fallbackAttempted`, `fallbackSucceeded`, `freeDiskGB`).
- Scan crash fix (kept): `pendingIDs(limit: Int.max)` trapped on `Int32`; LIMIT
  binds now use `sqlite3_bind_int64`. XCUITest cannot run on this host
  (macOS 27.2 + Xcode 27.2 testmanagerd handshake; older notes said 16.4 — the host
  toolchain is 27.2); the simctl gate is the evidence path.
- Latency evidence: the reproducible synthetic harness in `benchmarks/latency_1000/`
  (1,000 assets / 40,000 lines) measures worst p95 12.7 ms against the 30 ms gate; the
  real-OCR harness measured 1.59 ms over 39,983 lines; the full device pass measured
  worst p95 6.54 ms over 40,181 indexed lines.
- No screenshot is ever deleted automatically. No image is copied into the vault by
  default. No uploads — the user-initiated single-card share sheet is the only egress.
- Phase 2 kickoff (2026-12-13): wave 1 merged — Nova's capture/filter spec
  (`docs/specs/capture-filter.md`), Iris's Stage A data layer, Echo's usefulness rules
  (`benchmarks/usefulness/`; labels are provisional and need calibration on the real
  corpus). Vera re-gates the merged build and runs the forced-failure retry test;
  Sentinel conditions stand for the export UI and correction persistence.
- Phase 2 progress (2026-12-13): B1 + C1 signed at `e05b2f0` (gate 23/23, harness 171).
  Stage C2 single-card export closed — Sentinel APPROVED, Vera PASS at `f710a6c` (gate
  23/23, 20 keys, p95 0.444 ms, harness 233; launch sweep runtime-verified). Tap-dependent
  export checks (share handoff, post-share cleanup, airplane-mode identity, Files
  round-trip) are NOT INSPECTABLE on this host — no tap automation — and must not be
  reported as passes. Device campaign: full library 14,979/14,979 indexed, 0 failed, 547,855 OCR lines
  (p95 max 4.8 ms post-scan); forced-failure retry PASS; Dynamic Type AX-XXXL evidence
  captured. VoiceOver speech/focus remains a human device task (NOT INSPECTABLE by bots).
- Phase 2 entity fix (2026-12-13): Echo's device-corpus calibration (`38af394`) upheld
  usefulness v1 and exposed the iOS extractor marking times of day as dates and phones
  12.8× the reference. Iris fixed both validators and added a one-time, resumable,
  disk- and scan-aware re-derivation of stored entities/scores; Sentinel APPROVED under
  C-REDERIVE-1…6; merged at `9e6fb27` (harness 383 checks). Vera re-gated: sim gate PASS
  (23/23, 20 keys, p95 0.531 ms) and device resume gate PASS (14,979/14,979, 0 failed,
  20 keys, worst p95 3.887 ms). Sentinel amended the low-disk rule as C-REDERIVE-5a: the
  one-time pass pauses only below a 512 MB byte-level write-only floor, while the 2 GB
  PhotoKit/scan floor is unchanged. Implemented and merged at `c956242` (harness 387).
  Vera's post-change gates PASS: sim 23/23 (20 keys, p95 0.326 ms) and device
  14,979/14,979 (0 failed, 547,855 lines, 20 keys, `backupExcluded` true, p95 3.743 ms);
  the one-time pass completed on the real vault — done marker set, retry list empty,
  **0 NULL scores** (was 1,647), date-without-calendar-shape 7.26% (was 87.43%), no
  time-of-day rows. Residuals measured then: phone 4.39% of assets vs 0.65% reference
  (6.8×; NSDataDetector emits 7–9-digit candidates the reference never generates) and
  date recall 11.40% vs 16.31%. Mid-pass kill/resume is NOT INSPECTABLE (pass finished
  inside the gate window; no vault mutation to recreate it).
- Entity candidate-generation v3 (2026-12-13): Echo's label-free probe (`885c7f5`)
  proved the residual root cause is candidate *generation*, not validators. Iris's
  `8f12be8` + wording/test fixup `09f5b6c` merged at `68bbc7c`: phones come from the
  reference shape, dates from the reference month/numeric regexes, each gated by the
  unchanged validators; detector kept for links only; re-derivation re-armed under
  `entities_rescored_v3`/cursor/retry with v2 keys untouched. Echo APPROVED, Sentinel
  CONFIRMED; harness 649/649. Vera's own device window PASS: sim 23/23 (20 keys, p95
  0.330 ms) and device 14,979/14,979 (0 failed, 547,855 lines, 20 keys, `backupExcluded`
  true, p95 3.825 ms); v3 marker set, retry `{}`, v2 keys byte-unchanged; NULL scores 0;
  date 2,441 assets (ref 2,443), phone 56 (ref 97 — under, a recall gap not an overage,
  optional Echo follow-up), date-without-calendar 0.0%, time/clock/relative rows 0,
  `verdict_agreement` 0.9992, `mean_abs_delta` 0.000931. Kill/resume NOT INSPECTABLE; no
  resume claim. Month-name dates are day-range validated (`Apr 31`/`Feb 30` pass);
  numeric dates are calendar-validated.
- Phase 3 X1 export (2026-12-13): multi-card export merged at `0427afc` (`0856506` +
  condition-closing `d58a051`; Sentinel APPROVED with 447/447 and a teeth check). Cards
  screen in the Library toolbar, explicit selection capped at 50, deterministic
  content-free names `…-NN`, all-or-nothing protected temp set, one share sheet with N
  URLs, N=1 routes to the X0 sheet. Vera's sim gate PASS: 23/23, 0 failed, 939 lines,
  23 hits, 20 keys, `backupExcluded` true, p95 0.194 ms; five synthetic previews; temp
  dir clean before dismissal and after relaunch. X1-4 is PARTIAL (file cleanup
  runtime-tested, UI failure half code-inspected); X1-5 real N>1 share/cancel and
  airplane-mode identity are NOT INSPECTABLE (no tap automation); VoiceOver/Dynamic
  Type remain human tasks.
- Phase 3 workstream B (semantic search) is scoped in `docs/specs/phase3.md` and gated by
  Sentinel's C-SEM-6…10 (`reports/governance/phase3-scope-review-2026-12-13.md`): no
  implementation until the OS model's offline behavior is proven with a static and
  runtime network check; a NOT INSPECTABLE trace means no ship. Echo's proof
  (`benchmarks/semantic/OFFLINE-PROOF-2026-12-13.md`, merged `022d01b`) is **NOT
  INSPECTABLE / NO-GO on iOS**: `NLEmbedding.sentenceEmbedding` has no assets in the
  iOS 18.6 or iOS 27.2 simulators (absent, so nothing to trace there); a clean
  zero-socket trace with a working positive control exists only on macOS (en 512, zh-Hans
  640, ja absent). The model is an OS-delivered MobileAsset (`sentence.dat`), so "ships
  with iOS, no download" holds only after the OS installed the asset. Measured storage
  also breaks §4.3's one-row-per-asset assumption (Float16 512-dim = 20.50 MB, over the
  20 MB ceiling; chunked 15.63/19.47 MB passes and needs a spec amendment), and the
  synthetic paraphrase set hit 11/20 at top-10 against the 12/20 threshold. Semantic
  search is parked unshipped; no production code, index, or toggle exists. Sentinel's
  ruling (2026-12-13): NOT INSPECTABLE accepted; an OS-delivered MobileAsset is conditional
  availability, not a fresh-device guarantee, so B requires a model present on a fresh,
  never-networked supported device with a clean iOS load trace; no device probe is
  authorized and ja-JP stays unsupported; filter R1–R7 signed off (including R4) as a
  semantic-only precision filter with §4.1 amended and its chrome false-drops in the
  self-test; §4.3 must move to chunk-256 fixed stride with the 20 MB budget defined as a
  pilot total (one language index at a time) before any implementation. B stays parked
  with no device mutation. Sentinel's tracked closure addendum
  (`reports/governance/csem6-ruling-2026-12-13.md`, merged `17d28b5`) records the filter
  and storage conditions closed: self-test 9/9 with the R2 chrome false-drops pinned, and
  §4 amended to the measured chunked layout and pilot-total budget. Human usefulness
  labels and VoiceOver remain human tasks; thresholds stay frozen until then.
- Phase 4 scoping (2026-12-13): Nova's `docs/specs/phase4.md` draft merged at `a386148`
  — reviewed deletion of originals, **spec only**; no deletion code, `performChanges`,
  schema, permission, or tab change exists. Hard rules restated: nothing is ever deleted
  automatically; text review is mandatory per item (amended 2026-12-14: text is still shown
  per item, but the per-item acknowledgement was removed); one PhotoKit delete request for the
  explicitly confirmed selection; originals land in Recently Deleted and the app offers no
  purge; cards survive; evidence is aggregate-only; no new permission, entitlement,
  background mode, or network. Atlas rulings (DEV_PLAN): Cleanup entry in the Review
  footer (no fifth tab), 50-cap, Keep wins over card linkage, no in-app undo, no
  per-asset deletion log, row removal including FTS, per-asset delete out of scope.
  Sentinel's scope review (`reports/governance/phase4-scope-review-2026-12-13.md`,
  merged `f844cce`) is **APPROVED WITH CONDITIONS**: canonical C-DEL-1…7 (confirmed
  selection, text review, aggregate-only evidence, Recently Deleted only, no new
  permission/network, protected interrupted-batch marker with scoped reconciliation, row
  removal not tombstones); `.limited` Photos access is blocked and retention copy never
  names a day count. The conditions are folded into the spec (`190c0d4`). Implementation
  is in progress; integration needs Sentinel's code-scope review, and any device deletion
  run needs explicit user approval on a synthetic library.
- Phase 4 implementation (2026-12-13/14): Iris's Cleanup flow on `agent/iris`
  (`cf26749` + footer copy `8f64ac3`) is the app's only `performChanges` site
  (`deleteAssets`, `nil` fetch options, `.authorized` only), with a marker written before
  PhotoKit, presence-before/after classification, row removal only on absence evidence,
  and marker-scoped launch reconciliation. Sentinel's code-scope review
  (`reports/governance/phase4-code-scope-review-2026-12-13.md`, merged `a1fb7fd`) is
  **APPROVED WITH CONDITIONS** C4-1…C4-8; Iris closed them at `71bb35f` (harness
  869/869). Sentinel's re-review
  (`reports/governance/phase4-code-scope-rereview-2026-12-14.md`, merged `3b1720a`)
  closed C4-1…C4-8 but opened **C4-9** (a damaged card must decode fail-closed, never
  abort the whole C0 read) and **C4-10** (orchestrator actor isolation; row removal must
  run off the main actor — the strict-concurrency build flags `AppModel.swift:803`).
  Merge stays blocked until C4-9/C4-10 close and Sentinel re-reviews. Nova's C4-5 ruling
  (§8 ruling 14, `89e6ca5`, merged `74505b8`) fixes the footer and index-failure copy to
  the exact approved Recently Deleted sentence and keeps `unverified` as status copy.
  Iris closed C4-9/C4-10 at `6ecdaff` (tolerant per-card decode so one damaged card can
  never fail the C0 read or justify deletion; `@MainActor` orchestrator with async,
  detached row removal; harness 895/895). Sentinel's closure review
  (`reports/governance/phase4-c4-9-c4-10-closure-2026-12-14.md`, `cd2103e`) is
  **APPROVED** — no new conditions — and Phase 4 merged at `1c90ee3`. Vera owns the
  pre-device C0 latency gate on a synthetic 14,979-row vault (ratified p95 ≤ 500 ms,
  p50 ≤ 250 ms; realistic profile gates, dense is diagnostic; harness at
  `benchmarks/cleanup_latency/`) plus the D1–D8 runtime evidence. No PhotoKit deletion
  has been run; any device deletion still needs explicit user approval on a synthetic
  library.
- Phase 4 R1 (2026-12-14): product-owner feedback re-scoped C0 — Cleanup must behave like
  Photos' delete (any text-reviewable screenshot selectable, not only Not-useful/card
  assets) and needs Select All plus a Keep/back-out path. Nova's amendment `b1b5cc1`
  (Photos-like grid, filters/badges, bounded Select All, Keep rail) is **APPROVED WITH
  CONDITIONS** by Sentinel (`reports/governance/phase4-r1-scope-review-2026-12-14.md`,
  `18c8af7`): A-1…A-5 approved under R1-1…R1-9. Candidate = indexed with non-whitespace
  OCR or a non-empty card via the C4-9 tolerant path; zero-content is unselectable,
  counted, and filter-reachable, never silently hidden; Keep is explicit-tap-only and
  never bulk-selected (strict exclusion is the fallback); Select All is in-memory only
  (0 PhotoKit/vault/marker), exact-count, ≤50, no silent growth. Canonical C-DEL-1 must
  be replaced with Sentinel's §7 paragraph (Nova, pre-code) and D9–D13 are the amended
  evidence set. 50-cap unchanged (Atlas ruling 16); "restore" means Keep/back-out before
  the single confirm — no in-app restore, Recently Deleted only.
- Phase 4 R1 integrated (2026-12-14): Iris's grid merged `0d98c13` from wave HEAD
  `717c6a8`; Sentinel's single wave review
  (`reports/governance/phase4-r1-wave-review-2026-12-14.md`) is **APPROVED**, closing
  R1-1…R1-9 for the statically/harness-verifiable parts with four observations
  (O-1…O-4), none blocking. O-1 (Select All filled only the loaded page) is fixed at
  `2ddd547` — a bounded, generation-guarded walk to the 50-cap in shipped keyset order,
  with the cap notice only when the cap actually blocked the fill. The R1 benchmark
  `db5504c` measures the real first-page pair (`cleanupCounts` + `cleanupPage`). Vera's
  gate at `6045d3b` is **PASS WITH GAPS**: harness 1040/1040 (+31 O-1 checks), sim 23/23,
  939 lines, exactly 20 gate keys, `backupExcluded` true, worst p95 0.631 ms, C0 realistic
  p50 44.9 / p95 46.7 ms (bar 250/500), seven synthetic preview screens. Gaps =
  NOT INSPECTABLE: every tap path, real PhotoKit deletion and Recently Deleted,
  VoiceOver, Dynamic Type, `.limited` as a real permission state, device C0/frame
  pacing. Device deletion on a synthetic library remains the only device evidence left
  and still needs explicit user approval; no deletion has been run.
- Phase 4 R2 integrated (2026-12-14): product-owner ask — tags on top as groups, per-chip
  multi-select/Select All, Cleanup as a selection action instead of a footer entry.
  Nova folded the rulings into the binding spec (§3.3/§3.4/§3.7, §9). Iris's paged
  chip-grid Review surface merged `8866bbc` (harness 1203/0, sim 23/23): chips
  All · Unreviewed · Keep · Needs a look · Not useful with exact counts summing to All,
  default Unreviewed, zero-content behind its own not-a-chip entry, 200-tile keyset
  paging, toolbar tag menu, 3-slot select bar (Keep · Select All · **Review N…**), browse
  tap seeds T1 with that one item; footer Cleanup entry removed. Echo re-pointed the
  gated C0 benchmark to the real R2 first-page pair and Select-All walk at `aea2085`
  (merged `d7a923e`; 13/13 oracle, teeth checks). Vera's full C0 gate at `d7a923e` is
  **PASS** (own first paint p50/p95/p99 48.78/56.60/62.90 ms and Select-All walk 73.92/80.84/87.25 ms; bars
  250/500). O-1 (tile VoiceOver strings not yet §3.7 wording) fixed at `5881426`
  (merged `9e6c582`); Vera's delta gate there is **PASS** (harness 1227/0, sim 23/23,
  939 lines, 23 hits, exactly 20 gate keys, `backupExcluded` true, p95 0.223 ms).
  Dispositions: O-2 (unreachable `.inCard` filter row, harness-asserted) documented
  residual; O-3 (non-newest sort Select All fills the rendered/loaded tiles under keyset
  paging) accepted as the rendered-scope reading of §3.3; O-4 (overlay labels
  "Screenshot"/"Checked"/"Not checked", §3.7 silent) non-blocking, Nova to confirm.
  NOT INSPECTABLE: every tap path, real PhotoKit deletion and Recently Deleted,
  VoiceOver, Dynamic Type, `.limited` as a real state, device C0/frame pacing. The R2
  device build is installed; the six-fixture tap pass remains with the product owner.
- Phase 4 R2.1 (2026-12-14): product-owner ruling amends C-DEL-2 — the per-item
  **I reviewed this** acknowledgement is removed. T1 still opens with each selected
  screenshot's date/tag, recognized text, saved cards, and **Keep in Photos**, and
  **Delete N screenshots…** is enabled on entry for a non-empty, reviewable batch (1–50).
  The single confirm alert, iOS system dialog, pre-confirm re-verification (C4-1/C4-2),
  Recently Deleted-only, 50-cap, `.limited` blocking, marker rules, the one
  `performChanges` site, schema, permissions, and the 20 gate keys are unchanged. Nova's
  spec amendment `4945653` retired `cleanup.review.ack` and updated §3.4/§3.7/§4/§6/§7/§9
  plus D2/D11/D15/D16; Iris `ab85946` removed the toggle and the acknowledgement plumbing
  (harness 1227 → 1220, −11 ack checks, +4 `CleanupBatch.isReviewable` gate checks).
  Merged at `0c047fb` (code) and `855c044` (spec + docs). Atlas on merged main: harness
  1220/0, typecheck 0 errors (iPhoneOS 27.2 SDK), sim 23/23, 939 lines, 23 hits, 20 keys,
  `backupExcluded` true. Vera's independent gate at `855c044` is **PASS**: harness 1220/0,
  typecheck 0 errors, sim gate PASS with fresh `gate.json` (worst p95 0.617 ms), four
  fresh synthetic T1 screens (no toggle, Delete enabled on entry, 1- and 2-item), one
  `performChanges` site, cap 50, `.limited` blocked at four layers; C0 is a declared delta
  (no query/SQL/schema change). NOT INSPECTABLE: every tap path, the SwiftUI alert
  handoff, the PhotoKit system dialog, real deletion and Recently Deleted, VoiceOver
  speech/focus, Dynamic Type, `.limited` as a real state, device pacing. The amended
  C-DEL-1 clause is carried in Sentinel's final sign-off scope. Device pass: the product
  owner ran the six-fixture tap pass on the installed build and **reported it PASS on
  2026-12-14** — human evidence, NOT INSPECTABLE by bots; no per-asset log or counts were
  recorded (aggregate-only rule). Phase 4 device-side deletion evidence is closed on that
  owner report; VoiceOver speech/focus, Dynamic Type, and real N>1 share/cancel remain
  open human checks.
- Phase 5 kickoff (2026-12-14): product-owner choice — Phase 5 **minimal editor**
  (crop / annotate / redact) is the next phase; Phase 6 release hardening stays unscoped
  (signing expires 2026-12-18). Spec first: Nova drafts `docs/specs/phase5.md`; no editor
  code until the spec is approved. Any image/thumbnail storage or PhotoKit mutation needs
  an explicit privacy review before code; share sheet stays the only egress.
- UX wave + combined content export (2026-12-15, uncommitted working tree on `main`):
  product-owner ask after comparing real photo/OCR apps — simplify the 4-tab shell and add
  the remembered "export screenshot contents to a file before deleting originals" flow.
  Accepted plan: **three tabs — Library (0) · Review (1) · Cards (2)**; Search is the
  system search bar inside Library (separate Search tab retired); Scan is a sheet opened
  from the Library status pill (`library.scanStatus`), Review's empty-state **Open Scan**,
  or Search's **View scan** (own `NavigationStack`, `scan.done`); Cards is its own tab.
  `AppModel.autoScanIfNeeded()` starts one scan per launch when Photos access is already
  granted (never prompts for `.notDetermined`; skipped for `-gate`, `-no-auto-scan`,
  preview args, low disk, already scanning). Review select bar is **Keep · Export N… ·
  Review N…** (`ReviewSelectionBar`); Select All/Deselect All live in the Review toolbar
  (`cleanup.toolbar.selectAll`); Cleanup's own bar is unchanged. New combined export:
  `ContentExport` / `ContentExportFile` / `ContentExportSheet` build **one** Markdown file
  `screenshot-vault-contents-YYYY-MM-DD.md` from 1–50 selected screenshots' OCR text and
  saved cards (X0 escaping/field allowlist, no asset ID/filename/score/decision),
  protected + backup-excluded in `tmp/ContentExport/`, written only on **Share…** through
  the system share sheet, swept on dismissal and at launch. Detail toolbar gains
  **Export text** (`detail.exportText`) and **Save as card** (`detail.captureButton`);
  C0-empty body now reads "Index your screenshots in the Library first. Nothing is deleted
  automatically." Docs updated: `docs/specs/content-export.md` (new), amendments to
  `phase3.md`, `phase4.md`, `search-ux.md`, `capture-filter.md` (recorded by Atlas while
  Nova is dormant — Nova copy review pending final sign-off), `DEV_PLAN.md`, `PLAN.md`,
  `REQUIREMENTS.md` (F5.5, F9.1–F9.5), `NFR.md`, `TECH_DESIGN.md`, `TEST_PLAN.md`,
  `WORKLOG.md`. Evidence on the working tree: harness **1251/1251** (0 failed);
  `swiftc -typecheck` against iPhoneOS 27.2 SDK **0 errors**; simulator gate **PASS** —
  23/23 indexed, 0 failed, 939 OCR lines, `duolingo` 23 hits, exactly 20 aggregate keys,
  `backupExcluded: true`, worst p95 1.124 ms (`streak`; `duolingo` p95 0.425 ms); fresh
  `app-screenshot.png` visually verified (Library search field `duolingo`, "23 screenshots",
  result rows, 3-tab bar Library · Review · Cards). Device check on the unlocked physical
  iPhone (2026-12-15, new build installed, `-gate` resume run with `RESET_INDEX=0` so the
  real index was not reset): **PASS** — 14,979/14,979 indexed, 0 failed, 0 pending,
  548,026 lines, `duolingo` 50 hits, exactly 20 aggregate keys, `backupExcluded: true`,
  worst p95 14.595 ms (gate 30 ms), `freeDiskGB` 1. No deletion was run; tap paths,
  auto-scan-on-launch, share handoff, VoiceOver, and Dynamic Type remain human checks.
  No new permission, entitlement,
  background mode, network API, schema/index, or gate key; one `performChanges` site;
  C-DEL-1…7 untouched; Sentinel remains dormant until final sign-off; nothing committed.
  NOT INSPECTABLE by bots: every tap path (status pill, Scan sheet Done, toolbar Select
  All, Export N…, Export text, Share…), real share handoff / Files round-trip /
  airplane-mode identity, auto-scan on a real `.authorized`/`.limited` launch, VoiceOver
  speech/focus, Dynamic Type at runtime, `.limited` as a real state, real PhotoKit deletion
  and Recently Deleted. XCUITest was rewritten for the pill → Scan sheet flow but still
  cannot run on this host.
- Use case 01 search rebuild (2026-12-15, uncommitted working tree on `main`):
  product-owner wireframe rebuild of search results as a 2-column card grid with
  `SearchCopy.header` "N results for “query”", **Select** mode (`Cancel` · `Select all` /
  `Clear all`), multi-select via tap or horizontal drag across cards (tile-frame sampling,
  add/remove mode from the start tile, Kept skipped, 50-cap enforced) and a bottom bar
  **N selected of M · Manual check › · Export content · Delete**. **Manual check** detail
  pages Prev/Next through the result list with status pills, meta strip, Recognized text
  and **Flag | Confirm** (existing `ReviewDecision` `.review`/`.keep`). Export opens the
  combined Markdown `ContentExportSheet`; Delete seeds the existing T1 flow
  (`CleanupView(seededIDs:)` → **Review N before deleting** → confirm → iOS dialog →
  Recently Deleted; no in-app undo). Selection is in-memory only; placeholder chips and
  filenames/sizes omitted; wireframe PDF/PNG/ZIP and direct delete/undo intentionally not
  implemented (guardrail adaptations). Evidence on the working tree: harness **1308/1308**
  (+57), `swiftc -typecheck` against iPhoneSimulator27.2 SDK **0 errors**, simulator gate
  **PASS** — 23/23 indexed, 0 failed, 939 OCR lines, `duolingo` 23 hits, exactly 20 gate
  keys, `backupExcluded: true`, worst p95 0.592 ms; synthetic preview screens verified for
  browse, select (4), single select (1), manual check, export sheet, delete review sheet.
  No new permission/entitlement/background mode/network API/schema/index/gate key; one
  `performChanges` site; C-DEL-1…7 untouched; Sentinel dormant; Nova copy review pending
  final sign-off. NOT INSPECTABLE by bots: every tap path, drag-to-select gestures, share
  handoff, real PhotoKit deletion and Recently Deleted, VoiceOver, Dynamic Type,
  `.limited` as a real state. See `docs/specs/search-ux.md` §16.
- Use case 01 full rebuild follow-up (2026-12-15, uncommitted working tree on `main`):
  3-column thumbnail grid with sort/filter chips (Screenshots active, Newest/Oldest menu,
  source-app Filters menu), long-press to enter select mode, select top bar
  Cancel · "Select"/"N selected" · Select all/Clear all, Manual check larger preview with
  "Mark as checked", **Export content** options half-sheet (What to export: Text & cards
  selected, Images/Both disabled "Not in this build"; Format: Markdown selected,
  PDF/ZIP disabled; Where it goes: system share sheet; primary **Export N items**).
  Delete still seeds the T1 text-review flow (no in-app undo; Recently Deleted only).
  Image/PDF/ZIP export is not implemented pending a privacy review. Evidence: harness
  **1322/1322** (+14), typecheck iPhoneSimulator27.2 SDK **0 errors**, simulator gate
  **PASS** (23/23, 0 failed, 939 OCR lines, 23 hits, 20 keys, `backupExcluded` true, worst
  p95 13.916 ms under the 30 ms gate); previews re-verified (browse, select, single,
  manual, export half-sheet, delete review). No new permission/entitlement/background
  mode/network API/schema/index/gate key; one `performChanges` site; C-DEL-1…7 untouched;
  Sentinel dormant; Nova copy review pending final sign-off. NOT INSPECTABLE by bots:
  taps, long-press, drag-select, sort/filter menus, share handoff, real PhotoKit deletion
  and Recently Deleted, VoiceOver, Dynamic Type, `.limited` as a real state. See
  `docs/specs/search-ux.md` §17.

- Single Library shell (2026-12-15, uncommitted working tree on `main`): product-owner
  ruling removed the 3-tab separation (no Review tab, no Cards tab, no tab bar at all);
  `RootView` now presents `LibraryView` directly. Search results, chips, 3-column grid,
  select mode, Manual check, Export content half-sheet, T1 delete flow, and the Scan
  sheet are unchanged; Review/Cards views remain in the project but are off the shell.
  Evidence: harness 1322/1322, typecheck 0 errors (iPhoneSimulator27.2 SDK), sim gate
  PASS (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true),
  `app-screenshot.png` verified with no tab bar. No new permission/entitlement/
  background mode/network API/schema/index/gate key; one `performChanges` site;
  C-DEL-1…7 untouched; nothing committed.

## Team roster

| Call sign | Role | Owns (write access) | Never touches |
|---|---|---|---|
| **Atlas** | Coordinator / tech lead (main session or Team leader) | `AGENTS.md`, `DEV_PLAN.md`, `docs/team/**`, integration decisions | Nothing is exclusive; final say on merges |
| **Iris** | iOS engineer | `ios/**` | `phase0/**` harness logic, product guardrails |
| **Echo** | OCR & retrieval engineer | `phase0/**`, `benchmarks/**` | `ios/**` UI, deletion UX |
| **Nova** | Product / UX designer | `docs/specs/**`, Canvas artifacts, `design/**` | production Swift/Python code |
| **Vera** | QA & privacy verifier | `tests/**`, `reports/**`, review notes | production code except test scaffolding |
| **Sentinel** | Data-governance regulator (separate model, local execution) | `reports/governance/**`, audit notes | production code unless correcting a scoped permission defect |

Only one bot writes to a path at a time. Readers and reviewers may run in parallel with a
writer as long as they do not edit the same files.

## Collaboration loop

1. **Brief.** Atlas writes a task brief: goal, scope, owned paths, acceptance criteria,
   evidence required, and dependencies.
2. **Build.** One writer executes. It reports back in the handoff format below.
3. **Review.** Echo reviews retrieval/schema changes; Vera reviews correctness, privacy,
   and test evidence; Nova reviews user-facing flows and copy. Sentinel reviews governance at
   wave boundaries, not on every commit (see **Governance review cadence**). Reviewers do not
   silently rewrite the writer's work.
4. **Integrate.** Atlas accepts only with evidence. Failed gates return to the writer with
   the exact failing command and output.
5. **Record.** Decisions that outlive the task go into `DEV_PLAN.md`, an engine memo, or a
   spec. Chat history is not a durable record.

Parallelism rule: the repository now has a local-only git history (no remote). Writers use
one branch and worktree each: `agent/iris`, `agent/echo`, `agent/nova`, `agent/vera`,
`agent/sentinel` under `.worktrees/`. Atlas integrates on `main` one branch at a time after
review. Never run two writers over the same path. The mechanical procedure, shared-hardware
rules, and merge commands are in `docs/team/PARALLEL.md`.

### Handoff format

```
Task:
Status: done | blocked | needs-review
Changed: <paths>
Evidence: <commands + results, screenshots, report links>
Risks / open questions:
Next owner:
```

### Governance review cadence (2026-12-14; amended 2026-12-14)

**Product-owner update:** Sentinel is **dormant until final product sign-off**. There are no
Sentinel reviews for interim waves or commits. The final sign-off review covers the
accumulated product diff (all waves since the last sign-off) and is the only Sentinel gate.

Dormancy does not relax anything else. PII rules, destructive-action guards, evidence
honesty, and the hard constraints below bind every commit. Atlas enforces them mechanically
on every merge: `swiftc -typecheck` (report the host SDK actually used), the data-layer
harness, a simulator gate per changed HEAD or a declared delta, aggregate-only evidence, and
the deletion rules (C-DEL-1…7, one `performChanges` site, Recently Deleted only). Anything
that would weaken a guardrail is still a stop-and-ask, not a judgement call.

The former wave-boundary triggers are superseded by this dormancy until final sign-off:

- a new phase or feature scope is opened (spec before code);
- a wave is integrated to `main` (the review covers the wave HEAD, not each intermediate
  commit);
- any change touches permissions, entitlements, background modes, network APIs, PhotoKit
  mutation, schema/indexes, gate keys or evidence format, destructive-action semantics, or
  the governance rules themselves.

**Not required at any point:** bug fixes and copy inside an already reviewed scope (Nova
still owns user-facing copy), tests, behaviour-preserving refactors, documentation,
performance tuning that does not change semantics, or intermediate commits inside a wave.

### Activation: dormant until triggered (2026-12-14)

The roster is not always-on. Atlas and Iris are the standing loop; everyone else is summoned
only when their trigger fires and goes dormant again once it is answered.

| Role | Summon when | Dormant otherwise |
|---|---|---|
| Nova | any new or changed user-facing screen, flow, or copy; spec/UX questions | yes |
| Echo | OCR, FTS/search, schema/index, entities, usefulness, or benchmark changes | yes |
| Vera | every wave gate and any evidence/privacy verification | between waves |
| Sentinel | final product sign-off only (dormant otherwise, per product-owner direction) | yes |

A routine bug fix, copy edit, test, refactor, or doc change does not summon Nova, Echo, or
Sentinel unless it falls under a trigger in the tables above. Vera verifies the wave's
evidence, not every intermediate commit. Summoning a dormant role outside its trigger needs
the reason stated in the brief. Do not schedule "just in case" reviews or designs.

## Quality gates

- **iOS:** `swiftc -typecheck` against the iOS SDK on every change; `xcodebuild` and a
  simulator run once the runtime is installed. Every changed screen needs a simulator
  screenshot.
- **Retrieval:** `.venv/bin/python -m pytest phase0/tests -q` plus the Phase 0 gate must
  stay PASS. Any schema/search change needs before/after recall and latency numbers.
- **Performance:** at 1,000 assets, p95 search latency under 30 ms; ingest reports
  failures instead of skipping silently.
- **Privacy:** on-device by default, no analytics, no image copies, no uploads, no
  automatic deletion. Source-app guesses show confidence and remain correctable. Chat and
  tool output are server-bound, so treat them as an external transfer: report aggregate
  counts only, never filenames, OCR text, or device identifiers.
- **Deletion:** T1 always shows each selected screenshot's text and saved cards per item;
  a per-item acknowledgement is not required (product-owner ruling 2026-12-14, amending
  C-DEL-2). Every batch is still confirmed in iOS and lands in Recently Deleted. No bot may
  weaken this.

## Phase 1 backlog

| # | Task | Owner | Evidence |
|---|---|---|---|
| 1 | Finish iOS runtime install; verify `xcodebuild` + simulator boot | Atlas / Vera | build log, `simctl list` |
| 2 | Build and run the app; fix compile/runtime issues | Iris | simulator screenshots |
| 3 | PhotoKit smoke: index real screenshots, verify progress/failure/retry | Iris | screen recording or screenshots |
| 4 | Benchmark 1,000-asset search latency and Duolingo retrieval on-device | Echo / Vera | report with p50/p95 |
| 5 | Polish search/library UX; prove the Duolingo case visually | Nova / Iris | annotated screenshots |
| 6 | Phase 1 exit review | Vera | signed checklist |

Phase 2 (capture/filter) starts only after Phase 1 exit criteria are met: 1,000
screenshots indexed, on-device Duolingo query passes, search under 30 ms, and failures are
visible and retryable.

## Hard constraints

- Keep the production target native iOS + local storage. Python remains a lab/fallback.
- Never claim a gate passed without a report or command output from the current code.
- Never fabricate simulator or device evidence. If the runtime is missing, say so.
- Do not commit or push on the user's behalf without explicit approval.
- Ask before any destructive operation, signing change, or shared-state mutation.

## Data governance (2026-12-12)

Policy: **no PII leaves this machine; mask it before any transfer to a model or server.**

- Treat every chat message, tool output, log, and report as server-bound. Screenshots,
  OCR text, filenames, Apple ID, email, phone, addresses, device names/UDIDs/serials,
  local identifiers, tokens, and keys are PII. Never print or paste them; use stable
  placeholders or aggregate counts. Keep any mapping local and git-ignored.
- Process sensitive data with local scripts that emit only counts, booleans, patterns, or
  repo-relative paths. Do not open images, the Photos database, or the vault SQLite
  database in model context.
- Gate evidence contains counts, latency, and pass/fail only. `gate.json` must not include
  filenames. The vault DB is queried from a temp copy and deleted; it is never retained in
  `reports/`. Curated, aggregate-only files are the only tracked exceptions to the
  generated-evidence ignore rule: hand-written governance audits under
  `reports/governance/` and `reports/phase0/ENGINE_DECISION.md`.
- Least privilege: Photos needs `.readWrite` because PhotoKit has no read-only access
  level, but the app calls no `performChanges` and declares no add-usage string. PhotoKit
  iCloud fetch is enabled only to load offloaded originals for OCR. Any new permission,
  entitlement, background mode, network API, or third-party SDK requires Sentinel review
  and a documented justification; the production app stays on-device.
- Phase 2 entity values (links, emails, phones, dates, amounts) and source-app guesses are
  PII: they never enter gate evidence, logs, crash reports, screenshots, or tracked
  reports. The user-initiated single-card share sheet is the only egress for them
  (Sentinel C-ENTITY-1, C-EXPORT-5); "no uploads" means no transfer the user did not
  explicitly start.
- Sentinel audits privacy, permissions, and code scope before integration and may block a
  change. Vera confirms evidence is aggregate-only. No agent may weaken these rules.
