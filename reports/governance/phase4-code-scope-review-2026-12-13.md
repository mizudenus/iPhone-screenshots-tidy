# Phase 4 code-scope review — reviewed deletion implementation

**Date:** 2026-12-13  
**Owner:** Sentinel · Data Governance Officer  
**Commit under review:** `cf2674983bcb2b358017fe446821d8bec8eeb2de` (`agent/iris`)  
**Parent / main:** `f844cce` / `d52800c`; spec folded at `190c0d4`  
**Canonical conditions:** C-DEL-1…7 in `reports/governance/phase4-scope-review-2026-12-13.md`  
**Verdict:** **APPROVED WITH CONDITIONS** — code scope only. Do not merge `cf26749` to `main`, run a device deletion, use signing, or add a gate key until the conditions below are closed and re-reviewed. No production code was changed by Sentinel.

## Scope and static evidence

- 11 files, +3051/−4, all `ios/**` plus the Xcode project manifest; no `Info.plist`, entitlement, background mode, schema migration, or gate-key change.
- `git merge-tree --write-tree main cf26749` is clean (tree `40c4015d4f630476c4f905687d68a74fdc8e1c91`).
- `performChanges` has exactly one call site, `ios/ScreenshotVault/Ingestion/CleanupPhotoLibrary.swift:55`; `PHAssetChangeRequest.deleteAssets` is the only change request; no expunge, purge, restore, or `delete_log` in production code.
- No `URLSession`, socket, WebSocket, or new network option on the deletion path. The adapter uses `nil` fetch options. The existing `isNetworkAccessAllowed` sites are the pre-existing OCR/thumbnail fetches; cleanup thumbnails reuse that on-demand helper (observation, not a C-DEL-5 violation).
- Photos access remains the existing `.readWrite`; no add-usage string, permission, entitlement, or background mode is added. Four tabs; Cleanup is a Review-footer push, not a fifth tab.
- The marker is identifiers-only JSON, atomic, protected, backup-excluded, and adds no table or column; it is written before the only `performChanges`, and launch reconciliation is marker-scoped.
- Row removal is one transaction per asset; `search_fts` and `search_trigram` rows are deleted with the `asset` row; cascade applies; cards are untouched; there is no tombstone or per-asset history.
- I did not rerun `swiftc`, `xcodebuild`, or the harness. Iris reports typecheck 0, harness 787/787, and Debug/Release BUILD SUCCEEDED; those claims are **NOT INSPECTABLE** by me in this review. No PhotoKit deletion and no real-library content were opened. Tap-, device-, VoiceOver-, Dynamic Type-, Recently Deleted placement, and iCloud-only behavior are **NOT INSPECTABLE** here.

## Required conditions (close before merge)

### C4-1 (C-DEL-2) — Verify the reviewed snapshot again before the mutation

`ios/ScreenshotVault/App/AppModel.swift:739-741` says the batch is re-checked before T2 and before `performChanges`, but `verifyCleanupBatch` is called only from `CleanupView.requestConfirm` before T2 (`ios/ScreenshotVault/Features/CleanupView.swift:791`). Between the destructive alert and `runCleanupDeletion` (`AppModel.swift:766`), OCR lines, a saved card, or the candidate set can change; `runCleanupDeletion` then deletes without another content check.

Required: pass the `CleanupBatch` (not only the identifiers) into `runCleanupDeletion`, re-run `verifyCleanupBatch` after the access check and before the marker write and `performChanges`, and return a fixed no-mutation result if it fails. Add a test that changes OCR or card content between T2 and execution and asserts no PhotoKit call and no row removal.

### C4-2 (C-DEL-2) — Invalidate acknowledgements when the snapshot changes

`CleanupView.openReview` sets `batch = prepared` and then `reviewed = reviewed.intersection(Set(prepared.identifiers))` (`CleanupView.swift:762-764`); `load()` also retains acknowledgements by selection (`CleanupView.swift:919`). If a selected item's OCR/card changed, or `prepareCleanupBatch` failed and the list reloaded, an "I reviewed this" acknowledgement can survive for content the user did not review. The T2 verify is a safety net, but the UI can show a stale review as complete.

Required: retain acknowledgements only for items identical to the prior batch (the `retryStayed` comparison is the model), or clear all acknowledgements when the prepared batch differs; clear the batch and acknowledgements on the `prepareCleanupBatch` nil path. Add a harness-testable helper and test for changed-content acknowledgement invalidation.

### C4-3 (C-DEL-6) — A failed marker clear must not report the marker gone

`CleanupMarkerFile.clear()` uses `try?` (`ios/ScreenshotVault/Data/Cleanup.swift:397-399`), and `clearCleanupMarker` unconditionally sets `cleanupMarkerPending = false` (`AppModel.swift:928-931`). If the file delete fails, the file remains while the in-memory flag says it is gone; the UI can start a new batch over an uncleared marker.

Required: after the clear attempt, set `cleanupMarkerPending = cleanupMarkerFile.exists` (an already-absent file is success); if the file remains, keep the batch blocked and show fixed aggregate copy. Add a harness test for a failed clear (non-writable path or directory) asserting the file still exists and the pending decision stays true.

### C4-4 (C-DEL-6/7) — Never clear the marker when rows were not removed

`reconcileCleanupMarkerIfNeeded` does `if !plan.absent.isEmpty, let database { ... }` and then clears when `plan.isTerminal` (`AppModel.swift:897-904`). If `database == nil` and there are absent identifiers, it skips row removal and still clears the marker; the stale asset/FTS rows survive and a later scan can re-add or duplicate the asset.

Required: when `plan.absent` is non-empty, return without clearing unless `database` exists and `removeDeletedAssets` reports complete. Add a pure decision helper and test for the nil-database case; an app-level integration test is NOT INSPECTABLE on this host.

### C4-5 (C-DEL-4) — Use only the approved Recently Deleted copy

Three strings are not the exact approved set from the scope review:

- `CleanupCopy.footer` (`Cleanup.swift:442-443`) paraphrases the approved optional explanation.
- `CleanupCopy.indexUpdateFailedBody` (`Cleanup.swift:521-522`) uses only half of the approved optional explanation.
- `CleanupCopy.unverified` (`Cleanup.swift:517-518`) is new Recently Deleted wording. It names no day count, but it is not one of the approved strings.

The approved optional explanation is: `Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them.`

Required: replace the footer and index-failure body with the exact approved sentences, and either map `unverified` to approved wording or obtain a Nova/Atlas spec amendment approving the status string. Add exact assertions for the footer and result strings; the current harness checks forbidden words only (`ios/Harness/main.swift:2830-2848`), so it cannot catch a paraphrase.

### C4-6 (C-DEL-1/4) — SQL candidate card-content predicate must match `Cleanup.cardHasContent`

`cleanupCandidates` counts a card when `trim(c.body) <> '' OR c.fields_json <> '{}'` (`ios/ScreenshotVault/Data/VaultDatabase.swift:1162-1163,1172-1174,1180-1182`). `Cleanup.cardHasContent` requires body text or a non-empty field value (`Cleanup.swift:25-32`). A legacy or damaged card whose fields object has an empty value is counted by SQL but filtered by Swift; if it is the only content, C0 lists a candidate that T1 cannot review, and if OCR lines exist, `candidate.cardCount` and `item.cards.count` never match, so `verifyCleanupBatch` always fails.

The three named decision/score parity rules hold. This is the residual parity gap. Required: make the SQL predicate match the Swift rule (for example `json_valid` plus a `json_each` non-empty value test, or an equivalent post-filter) and add a fixture for an empty-valued field object.

### C4-7 (C-DEL-1/3) — Do not trap on duplicate candidate IDs

`Dictionary(uniqueKeysWithValues:)` is used in `prepareCleanupBatch` (`AppModel.swift:721`) and `verifyCleanupBatch` (`AppModel.swift:745`). The current query is unique because `asset.id` and `asset_decision.asset_id` are primary keys (`VaultDatabase.swift:1546-1547,1586-1587`), so no current path produces a duplicate; but a trap or crash in the deletion path is not an acceptable failure mode if the query or join changes.

Required: use non-trapping uniquing (first-wins) or explicitly reject duplicates with a fixed result; add a duplicate-ID test.

### C4-8 (C-DEL-3) — Pin the requestFailed + absence behavior

`requestFailed` (the `performChanges` threw) and a successful after-fetch that reports an identifier absent classify it `.unverified`, and `removableIdentifiers` still removes its rows because `presentAfter != nil` (`Cleanup.swift:198-233`; `AppModel.swift:814-847`). This is acceptable: `.unverified` means "no success claim", not "keep the row"; row removal is based on the successful absence evidence, not on the request outcome.

Required: add a harness test for (i) `requestFailed` + absent => removable, and (ii) `presentAfter == nil` => only `alreadyGone` is removable. Document the distinction so a future reviewer does not "fix" it in the wrong direction. No production change is required for this behavior.

## Answers to the four questions

**(a) requestFailed + absent rows.** Acceptable as implemented, with the C4-8 test/comment. A successful after-fetch is PhotoKit's absence evidence under C-DEL-7; the `.unverified` bucket is a claim bucket, not a row-retention bucket. If the after-fetch fails, only `alreadyGone` rows are removed. The result copy also avoids claiming success when the request failed.

**(b) clearCleanupMarker flag vs file.** This is a condition gap, not a wedge that only next launch fixes. The next launch re-derives pending from `cleanupMarkerFile.exists` and reconciles idempotently, so the stale in-memory false does not persist; but within the current session the app can start a new batch while the old file remains. Fix per C4-3; block until the file is actually gone.

**(c) Dictionary(uniqueKeysWithValues:).** Acceptable to trust the current primary keys for uniqueness; not acceptable to ship a trapping initializer on the deletion path. No current data path produces duplicates. Harden per C4-7.

**(d) Eligibility parity.** The three named rules hold: null decision plus card requires a score; discard is score-exempt; no-text/no-card is excluded; Keep and Review are excluded. The residual gap is the card-content predicate for malformed or legacy empty-valued fields (C4-6), not the decision/score rules.

## Observations (not conditions)

- Cleanup thumbnails reuse the existing on-demand PhotoKit thumbnail helper, which sets `isNetworkAccessAllowed = true` (`ios/ScreenshotVault/Ingestion/PhotoLibrary.swift:276`); the spec permits the existing on-demand fetch and the deletion calls use `nil` options. No new network path; no action required.
- The existing `NSPhotoLibraryUsageDescription` says the app reads and indexes screenshots and uploads nothing; with reviewed deletion shipping, it no longer describes the full use. This is a transparency follow-up for Nova/Atlas, not a C-DEL-5 permission change.
- If the marker is unreadable, the interrupted state's Try Again cannot reconcile and there is no Open Settings action when Photos access is denied (`CleanupView.swift:424-439`); it is fail-closed but can look wedged. Consider fixed guidance; no data risk.
- If an asset vanishes between the pre-delete presence fetch and the adapter's fetch, `deleteConfirmedAssets` throws `assetMissing` and aborts the whole batch (`CleanupPhotoLibrary.swift:51-54`); the vanished identifier is `.unverified`, not `.alreadyGone`. Safe, and no deletion of nil; a test would pin it.
- The mixed moved + stayed + already-gone result title omits the already-gone count (`Cleanup.swift:598-604`); counts are in memory and no claim is false. Consider a counts line for completeness; not required.

## Required fixes and next owner

Required before merge: **C4-1 through C4-7**, plus the C4-8 test/comment. Recommended hardening: a model-level `guard !cleanupMarkerFile.exists` at the start of `runCleanupDeletion` (the UI already blocks via `cleanupMarkerPending`), and access/Settings guidance in the interrupted state.

Next owner: Iris for the code and test fixes; Nova/Atlas if the copy needs a spec amendment; then Sentinel re-review, then Vera D1–D8 evidence. A device deletion run still requires explicit user approval on a synthetic library and is not authorized by this review.

## Scope-delta addendum — 8f64ac3

**Commit under review:** `cf2674983bcb2b358017fe446821d8bec8eeb2de` + `8f64ac3c5a436660f4b9bc41d3c01cbfbc63be1c`  
**Delta:** one file, one line, `ios/ScreenshotVault/Data/Review.swift` (`ReviewCopy.footerLine`); parent `cf26749`; no other commit or path changed. `git merge-tree --write-tree main 8f64ac3` is clean.

**Old:** `Nothing here deletes a screenshot. Cleanup comes later, with your review.`  
**New:** `Nothing here deletes a screenshot by itself. Cleanup lets you choose, with review first.`

**Ruling:** no new condition. The line is Review-footer copy, not one of the C-DEL-4 Recently Deleted strings; it names no day count, restore guarantee, identifier, or interpolated content, and it correctly says deletion is user-chosen with review first. It removes a now-stale statement that Cleanup "comes later." `headerLine`, `footerPrivacy`, and every `CleanupCopy` string are untouched. No deletion path, permission, entitlement, background mode, network API, schema, gate key, or tab changed. C4-1 through C4-7 and the C4-8 test/comment remain open; this delta closes none and weakens none.

**Verdict for the combined target:** **APPROVED WITH CONDITIONS** for `cf26749 + 8f64ac3`. The addendum's harness 787/787 and swiftc exit 0 are Iris-reported and were not independently rerun here; no PhotoKit deletion or device run was performed.
