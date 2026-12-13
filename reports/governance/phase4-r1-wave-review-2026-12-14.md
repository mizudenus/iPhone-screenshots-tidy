# Phase 4 R1 wave review — reviewed deletion (grid, Select All, Keep)

| Field | Value |
|---|---|
| Date | 2026-12-14 |
| Owner | Sentinel · Data Governance Officer |
| Reviewed SHA | `717c6a8` (branch `agent/iris`, Iris `1f7b400` + docs-only `main` merged) |
| Diff base | `4d521e2` (integration `main`) |
| Diff surface | 6 files, +2474/−605: `ios/ScreenshotVault/Features/CleanupView.swift`, `ios/Harness/main.swift`, `ios/ScreenshotVault/Data/Cleanup.swift`, `ios/ScreenshotVault/Data/VaultDatabase.swift`, `ios/ScreenshotVault/App/AppModel.swift`, `ios/ScreenshotVault/App/RootView.swift` |
| Prior binding scope | `reports/governance/phase4-r1-scope-review-2026-12-14.md` (`18c8af7`, R1-1…R1-9); canonical C-DEL-1…7 (`f844cce`); C4-1…C4-10 closed (`cd2103e`) |
| Cadence | One wave-boundary review of the wave HEAD, per `AGENTS.md` "Governance review cadence (2026-12-14)" |

**Verdict: APPROVED.** R1-1…R1-9 are implemented as written for the parts that are statically and harness-verifiable. No deletion-safety regression, no PII leak, no new permission/entitlement/background mode/network API, no schema or gate-key change. Four non-blocking observations (O-1…O-4) are recorded for Vera/Iris; none affects a deletion guardrail. Merge to `main` is safe. A device deletion run is **not** authorized by this review and still needs explicit user approval on a synthetic library (R1-9), plus Vera's C0 latency gate.

## 1. Scope and evidence

- Reviewed exactly the wave HEAD `717c6a8` with `main` (`4d521e2`) merged into my worktree `agent/sentinel`; the review scope is `git diff 4d521e2...717c6a8 -- ios/`. No earlier commit was reviewed separately.
- The wave touches no `Info.plist`, entitlement, `project.yml`, `xcodeproj`, schema/migration, or gate-key file (`git diff --name-only` = the six `ios/` files above; grep for `CREATE INDEX|CREATE TABLE|ALTER TABLE|DROP TABLE|schemaVersion` in the added lines = none).
- **Independent harness rerun** in my worktree: `./ios/Harness/run.sh` → `Stage B1 + C1 + C2 + v2/v3 harness: 1009 checks passed, 0 failed` / `HARNESS PASS` (exit 0). This matches Atlas's 1009/0 at the same SHA.
- I did **not** rerun `swiftc -typecheck` or `xcodebuild`; those are Atlas's/Iris's evidence (0 typecheck errors against iPhoneOS 27.2; Debug+Release `BUILD SUCCEEDED` at `1f7b400`, docs-only since). I do not claim them as my own gate.
- I opened no screenshot, image, the Photos database, or the vault SQLite database. The harness uses synthetic fixture databases in a temp dir that it deletes. Evidence here is aggregate and repo-relative only; no filename, OCR text, card content, identifier, path, or device identifier is recorded. `gate.json` was not produced or collected by me.

## 2. R1-1…R1-9 — per-condition findings

### R1-1 — Candidate/content rule (PASS)
- One rule: `CleanupContent` (`Cleanup.swift:51`) — non-whitespace OCR line or a card whose title/body/field is non-whitespace (`CleanupContent.textHasContent` `:52`, `cardHasContent` `:60`, `hasReviewableContent` `:72`). Used by the batch (`CleanupBatchRules.hasReviewableContent` `:491`) and the page (`VaultDatabase.cleanupCandidate` `:1462`).
- SQL parity: one predicate, `cleanupTextHasContentSQL` (`VaultDatabase.swift:1209`), with a whitespace set that matches Swift `.whitespacesAndNewlines` (TAB, LF–CR, NEL U+0085, NBSP, OGHAM U+1680, U+2000–U+200A, U+2028/2029, U+202F, U+205F, U+3000). Harness pins the parity (`cleanup fixture writes an empty-valued field card`, whitespace-body fixtures, `cleanup candidate: whitespace-only rows are zero-content` at `main.swift:2754`).
- Tolerant path (C4-9): counts and pages decode cards through `readableCardsLocked` (`VaultDatabase.swift:1093`, per-row `try? captureCard`) and `contentCardAssetsLocked` (`:1500`, per-row `try?`); the strict `cards()` still throws and the harness asserts it (`main.swift:3061–3063`). Damaged card alone = zero content; OCR + damaged = eligible via OCR (`main.swift:2474`, `3013–3062`).
- Agreement: `counts.ready` equals the page's reviewable set (harness `cleanup page: exact ready count` `main.swift:2695`; `C4-9: candidate and snapshot agree`).

### R1-2 — Zero-content disclosure (PASS)
- Counted and disclosed: `noContent` count shown in the header whenever it is >0 on a non-`noContent` filter (`CleanupView.swift:262–267`) and inside the `No text to review` filter (`:249–253`); the chip is always present in `filterRow` (`:283`).
- Unselectable by every route: primary tile is `.disabled(isNoContent)` (`CleanupView.swift:331`); the select check button only renders `if selectMode && !isNoContent` (`:349`); `toggle` and `selectAll` both guard `candidate.hasContent` (`Cleanup.swift:346–349`, `:384`).
- Not silently hidden: zero-content rows still appear under the `No text to review` filter with the `noContentBadge` (`CleanupView.swift:377–378`), never with a checkmark.
- Failed read is never "zero content": counts `nil` ⇒ `countsFailed` and the failure line, and `updatePhase` maps an empty candidate set with `nil` counts to `.failed`, distinct from `.emptyNoContent` (`CleanupView.swift:1376–1397`, `205–207`). Empty / filter-empty / no-content-only / failed are four distinct phases (`:71–109`).
- T1 legacy block: `noReviewContent` copy is rendered in the non-reviewable branch (`CleanupView.swift:936`), and `allReviewed` requires `batch.isReviewable` (`:1025–1027`), so Delete stays disabled. The run gate independently refuses `!batch.isReviewable` (`Cleanup.swift:745`). In practice a zero-content item cannot be snapshotted (`loadCleanupCandidate` uses the `.all` content filter, `VaultDatabase.swift:1462`), so it is blocked at selection/prepare before T1; T1 block + run gate are defense-in-depth. Net: zero content never reaches T2 or a mutation.

### R1-3 — Kept rail (PASS, individually-selectable form as authorized)
- Explicit tap only: `toggle` admits a Kept candidate (`Cleanup.swift:346`); `selectAll` skips `candidate.isKept` (`:384`). Kept is never chosen when entering select mode, on filter apply, or from prior state (filter change clears, see R1-6). `tapTile` in browse mode selects only the one tile the user tapped (`CleanupView.swift:1032–1043`).
- Exact T1 line, verbatim and ack-independent: `CleanupCopy.keptStatusLine = "You marked this Keep. Deleting it removes it anyway."` (`Cleanup.swift:1084`), rendered for every `item.isKept` above the content/ack block (`CleanupView.swift:888–894`). Harness pins the exact string (`main.swift:4268–4272`).
- Ack off by default: acknowledgements live in `CleanupSelection.acknowledged`, emptied by `toggle`/`selectAll`/`clear`/`reconcile` (`Cleanup.swift:346–438`); `ackBinding` reads that set (`CleanupView.swift:993–1000`).
- Counts toward cap and T2: `items.count` includes Kept for the cap (`Cleanup.swift:355`), and the batch includes Kept items for the T2 count. Decision change unchecks: `selectionFingerprint` includes `decision` (`Cleanup.swift:125`), and `reconcile` removes + clears ack on any fingerprint change (`:433`). No `Restore` label; the Kept status line and `keptBadge` are text for VoiceOver (`CleanupView.swift:383–385`).

### R1-4 — Select All purity (PASS)
- All of Select All / Deselect All is `CleanupSelection` — a pure in-memory value type (`Cleanup.swift:300–445`). `middleAction` calls only `selection.deselectAll()`/`selection.selectAll(...)` and `showNotice` (`CleanupView.swift:534–552`). No `performChanges`, no vault write, no marker write, no T1/T2, no alert, no fetch trigger. By construction it cannot persist or log identifiers.

### R1-5 — Select All determinism (PASS; see O-1)
- ≤50 total: cap in `toggle` (`Cleanup.swift:355`) and `selectAll` (`:383`), driven by `maxSelectionCount = 50` (`:16`). Existing Kept selections consume cap room (`items.count`).
- Exact counts and completeness: notices and Deselect-All flip use `exactFilterCount`/`exactFilterKeptCount` from `CleanupGridCounts` (`Cleanup.swift:246`, `:370–415`). Harness D9 covers 0/1/49/50/51, mixed Kept, cap+Kept combined notices, existing-Kept cap room, all four filters, filter-change clearing, later-page no-growth, changed-tile uncheck (`main.swift:3882–4142`).
- Selection-only, disabled when the set is not trustworthy: `bottomBar` renders only in `.ready && selectMode` (`CleanupView.swift:136–140`); `canUseMiddleButton` requires counts present, `!countsFailed`, `!pageFailed`, and `filter != .noContent` (`:510–522`). Thus it is unavailable while loading/scanning/failed/blocked/interrupted (those phases do not render the bottom bar).
- 51st manual check refused with the cap notice (`Cleanup.swift:355–359`; harness `main.swift:3965–3970`). No silent growth on later pages: `loadNextPage` only appends unseen tiles and `reconcileSelection` never adds (`CleanupView.swift:1304–1341`; `Cleanup.swift:433`).
- Selected items loadable: `openReview` re-reads each item via `prepareCleanupBatch`; on any `nil` it clears the selection and shows the list-changed notice (`CleanupView.swift:1097–1105`).
- Pure, unit-testable fill function and accessible selected state: `CleanupSelection.selectAll` is pure; tiles expose `"Selected"/"Not selected"` and a per-filter selected trait (`CleanupView.swift:336–367`, `301`).

### R1-6 — Paging, ordering, filter changes (PASS)
- First page ≤200 (`pageSize = 200`, `Cleanup.swift:21`; clamp in `cleanupPage` `VaultDatabase.swift:1287`). Keyset on `(created_at DESC, id ASC)` with an explicit `IS NULL` branch so a NULL date sorts last and is never confused with a zero date (`:1362–1400`). Harness D10 proves equal-date ordering by local identifier, no overlap/skip across pages, and an empty filter page ≠ failure (`main.swift:4145–4209`).
- Failed page/count preserves loaded tiles and selection and disables Select All (`CleanupView.swift:1285–1291`, `1304–1331`, `510–522`); never renders an empty grid for a failed read.
- Filter change in select mode clears selection and acks and shows the list-changed notice (preferred option): `changeFilter` → `selection.clear()`, notice when `wasSelecting` (`CleanupView.swift:1414–1436`; harness `main.swift:4075–4084`). Off-filter items are therefore never carried into T2.
- No full-library load: pages are keyset-limited; only unloaded *selected* identifiers (≤50) are re-read on reload (`reconcileUnloadedSelection` `CleanupView.swift:1348`). Internal identifier is never displayed/logged/evidence (`CleanupCandidate.assetID` is the internal key only).

### R1-7 — Review and confirmation unchanged (PASS)
- Every selected item, Kept or newly eligible, needs its own content review and `I reviewed this` before Delete enables: `allReviewed` = `batch.isReviewable && all acknowledged` (`CleanupView.swift:1025–1027`, `1017`).
- One destructive alert with the approved copy; cancel present (`CleanupView.swift:824–843`). After confirm, `verifyCleanupBatch` re-checks live data and, on mismatch, discards the batch and shows the list-changed notice (`:1128–1154`); `runCleanupDeletion` re-verifies again before the marker/PhotoKit (`Cleanup.swift:762`). Recently Deleted only; the footer sentence is the approved one (`Cleanup.swift:1078`). No in-app restore control: `Keep in Photos` only deselects and returns to the grid (`CleanupView.swift:1117–1124`); `restore` wording is only the pre-existing Photos-Recently-Deleted result copy (`Cleanup.swift:1191`, unchanged from `4d521e2`). Keep/Done/back-out clear selection and acks with no PhotoKit/vault/marker call and no alert (`backOut` `CleanupView.swift:1059–1067`).

### R1-8 — Evidence (PASS as far as this host can verify)
- Harness is synthetic and aggregate-only; no filename/OCR/card content/identifier/path printed. `gate.json` is unchanged: `writeGateReport` sets 19 keys plus optional `backupExcluded` = 20 total (`RootView.swift:278–311`), and the wave's `RootView` diff only adds preview routes. No `-cleanup` gate key. Preview routes are `#if DEBUG` and use only synthetic fixtures (`CleanupView.swift:1661–1845`; `RootView.swift:64–213`). Tap-dependent checks are NOT INSPECTABLE (§7) and are not reported as passes.

### R1-9 — Canonical amendment and change control (PASS for code; Nova's amendment is on `main`)
- The canonical C-DEL-1 replacement from my §7 is present in `docs/specs/phase4.md` (committed `51d194b`, folded into `main`). The code implements the confirmed-selection + per-item text-review semantics (§3 below).
- I did not modify `ios/**`, `docs/specs/**`, `AGENTS.md`, or `DEV_PLAN.md`. No device deletion was run; a device deletion still needs explicit user approval on a synthetic library.

## 3. Canonical C-DEL-1 (`51d194b`) vs. code

- "Eligible assets are indexed screenshots with reviewable content … tolerant readable-card path": implemented by `CleanupContent` + `readableCardsLocked`/`contentCardAssetsLocked` (§2 R1-1).
- "Decision and usefulness score are never eligibility gates; filters/badges only": `cleanupBroadRowsLocked` filters only by content presence and, for the `Not useful`/`In a card` chips, by `decision`/card presence — never by score (`VaultDatabase.swift:1362–1372`). Score never orders: `ORDER BY a.created_at DESC, a.id` only.
- "Zero-content … aggregate count and No text to review filter … blocked in T1": implemented (§2 R1-2).
- "Kept selectable only by explicit tap; Select All and every bulk fill skip it; T1 shows the status line + per-item ack": implemented (§2 R1-3).
- "Cap 50 … Select All bounded … disabled under No text … never opens T1/T2, never calls PhotoKit, never writes the marker, never persists identifiers": implemented (§2 R1-4/R1-5).
- "One explicit destructive confirmation; exactly one `performChanges` with `deleteAssets` per confirmed batch": unchanged single call site `CleanupPhotoLibrary.swift:55–57`, `nil` fetch options, `.authorized` only (`:26`, `:48`).
- UI copy matches Nova: footer/index-failure Recently Deleted sentence is the approved one (`Cleanup.swift:1078`); `unverified` remains status copy only, not user-directed restore copy.

## 4. C-DEL-2…7 / C4-1…C4-10 invariants (intact)

- Exactly one `performChanges` site, `PHAssetChangeRequest.deleteAssets`, `nil` fetch options, `.authorized` only, `.limited` blocked: `CleanupPhotoLibrary.swift:39–58`; cleanup entry requires full access `AppModel.hasFullPhotoAccess` (`AppModel.swift:688–690`) and `deleteConfirmedAssets` re-checks `.authorized` (`CleanupPhotoLibrary.swift:48`). `.limited` cannot reach the flow (load() → `.blockedAccess`, `CleanupView.swift:1263–1265`).
- Marker before PhotoKit, cleared only on evidence: `CleanupDeletion.run` order is access → marker guard → fresh snapshot → marker write → presence → single delete → after-fetch → classify → row removal → clear only when after-fetch succeeded and removal completed (`Cleanup.swift:745–823`; harness `run:` family `main.swift:3384–3550`). Unchanged by this wave.
- Presence-before/after classification and row removal (asset + FTS, no tombstone) only on absence evidence: `classify`/`removableIdentifiers` (`Cleanup.swift:790–816`); this wave's only DB change is read-only cleanup queries (no new delete path).
- Cards survive; no purge/undo/restore path: no `performChanges` beyond delete, no `purge`/`expunge`/in-app `Restore` action. `completion` result copy keeps "cards and their text are still here" (pre-existing).
- C4-7 non-trapping uniquing: `CleanupBatchRules.byIdentifier` and duplicate-batch handling intact (`main.swift:3186–3200`, `3519–3526`).

## 5. Schema, permissions, network, gate keys, PII

- **No schema/index change**: read-only query additions only (`cleanupCounts`, `cleanupPage`, `cleanupCandidate`, `contentCardAssetsLocked`); grep for DDL in the diff = none.
- **No new permission/entitlement/background mode**: no `Info.plist`/entitlement/project change; cleanup reuses the existing PhotoKit `.readWrite` read path and the single `performChanges` site. No add-usage string added.
- **No network API**: no `URLSession`/`URLRequest`/socket/WebSocket/`NWConnection` added. The only `URLComponents` in the app is the pre-existing card-link parser (`Data/Card.swift:153`), not a transfer.
- **Gate keys unchanged**: 20 aggregate keys (`RootView.swift:278–311`); RootView diff is preview routes only.
- **PII**: new cleanup copy/queries carry no filename/identifier; the preview surfaces (`-cleanup-select|kept|nocontent|empty-filter|empty-nocontent|page-failure|blocked-interrupted-preview`) render synthetic fixtures only, with no PhotoKit read, no vault row, and no real OCR/card content (`CleanupView.swift:1460–1845`). Card decode reads card columns in-memory for counting only; nothing is logged (no `print`/`os_log` added).

## 6. New observations outside R1-1…R1-9 (non-blocking, no guardrail impact)

- **O-1 (Select All fill source).** `selectAll` iterates the loaded `candidates` page, not a re-paged exact set (`CleanupView.swift:543–548`). Because `pageSize` (200) ≥ cap (50), it cannot over-select and never selects Kept/no-content; but if a filter's newest 200 eligible tiles contain fewer than 50 non-Kept (e.g., a Kept-dense recent block), it can under-fill while showing the cap notice. Under-selection is the safe direction (fewer deletions), so this is not a guardrail defect. *Recommend:* Iris continue keyset paging until 50 non-Kept are selected or the filter is exhausted (or prove the first-page bound); Vera add a D9 case with a Kept-dense first page.
- **O-2 (counts cost).** `cleanupCounts` decodes every card row on each load/filter change/retry (`VaultDatabase.swift:1232`, `1500`). This is the realistic-latency risk against the ratified C0 budget (p95 ≤ 500 ms / p50 ≤ 250 ms). Not a governance blocker; Vera's C0 latency gate must pass before the device campaign.
- **O-3 (browse-mode Kept tap).** Tapping a Kept tile in browse mode enters select mode and selects that one tapped tile (`CleanupView.swift:1032–1039`). This is still an explicit single-tile tap (not a bulk/auto selection), so it is within A-3's intent; noted only so it is a conscious choice.
- **O-4 (prepare no longer gates `isReviewable`).** `prepareCleanupBatch` now returns a well-formed batch even if an item is zero-content, so T1 can show the block copy; safety holds via `allReviewed` + the run gate (`CleanupView.swift:1025`, `Cleanup.swift:745`). Defense-in-depth is intact; recorded so the looser snapshot gate is deliberate, not accidental.

## 7. NOT INSPECTABLE (no runtime pass claimed)

XCUITest cannot run on this host (macOS 27 + Xcode 16.4 testmanagerd). Therefore, and because no device deletion was performed, the following are **NOT INSPECTABLE** and are not claimed as passes: the real tap path; Select All checkmark/notice rendering on screen; filter-change clearing on screen; the Kept T1 line and ack toggle; Keep/Done/back-out; T1 Cancel retention; the T2 confirmation alert; any PhotoKit deletion; Recently Deleted placement; VoiceOver speech/focus; Dynamic Type; device latency and frame pacing; any real-library or real-vault content. The real `swiftc`/`xcodebuild` gates belong to Atlas/Iris and are not re-claimed here.

## 8. Verdict and closure

**APPROVED.** Reviewed `717c6a8` against base `4d521e2`.

R1-1 through R1-9 are **closed for the statically and harness-verifiable parts** (independent harness 1009/0, HARNESS PASS). O-1…O-4 are observations, not conditions; none can cause an unsafe deletion or a PII transfer. Merge to `main` is safe. This review does **not** authorize a device deletion run and does **not** substitute for Vera's C0 latency gate (O-2) or the explicit user approval R1-9 requires.

## 9. Handoff

- **Atlas:** wave may integrate `717c6a8` to `main`. No blocking conditions.
- **Vera:** run D9–D13 with aggregate-only evidence; add the O-1 Kept-dense first-page Select All case and gate O-2 first-page-plus-counts latency (p95 ≤ 500 ms / p50 ≤ 250 ms) on the synthetic 14,979-row vault. Label all tap-dependent checks NOT INSPECTABLE. No device deletion without explicit user approval on a synthetic library.
- **Iris:** optional follow-ups O-1 (paged Select All fill / exact cap-notice cause) and confirm O-3/O-4 are intended.
- **Nova:** copy is consistent with your rulings; no change requested.

Sentinel did not modify `ios/**`, `docs/specs/**`, `AGENTS.md`, or `DEV_PLAN.md`, did not run any deletion, and did not merge to `main` or push.
