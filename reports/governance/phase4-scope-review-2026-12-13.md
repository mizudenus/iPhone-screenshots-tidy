# Phase 4 scope review — reviewed deletion

**Date:** 2026-12-13  
**Owner:** Sentinel · Data Governance Officer  
**Spec:** `docs/specs/phase4.md` at main `2746339` (draft `5397c4b`)  
**Verdict:** **APPROVED WITH CONDITIONS** (scope only)  
**Scope:** reviewed deletion design. No production code, deletion code, `performChanges`, schema, permission, entitlement, tab, or gate-key change exists or is approved by this review. Nothing may be implemented until Atlas go-ahead and a separate code-scope review.

## Canonical C-DEL conditions

C-DEL-1…5 replace the title-only placeholders. C-DEL-6/7 are added for the interruption and row-semantics questions; the spec permits C-DEL-6 onward.

### C-DEL-1 — Confirmed selection only

Deletion is user-initiated and batch-confirmed only. Eligible assets are only:

- **(A)** indexed `discard` assets with at least one OCR line or a non-empty saved card; or
- **(B)** indexed assets with a non-empty saved card and decision null/discard. A card-linked asset without a score is held until scoring; the §3.2 table must be amended to match this ruling.

Keep/Review, empty-card, no-text/no-card, unscored-only, and no-content assets are excluded; Keep wins over card linkage. Cap 50 at selection and execution; no Select All, no hidden per-day limit, and no per-asset delete from Library, Search, or detail. One destructive batch at a time; C0 is not dismissible while a batch exists; no automatic, scheduled, background, timer, launch, scan, capture, or score-driven deletion. One explicit destructive confirmation; exactly one `PHPhotoLibrary.performChanges` with `deleteAssets` per confirmed batch. A user-initiated Try Again for stayed items is a new confirmed batch; it is never automatic.

### C-DEL-2 — Text review before delete

Text review is mandatory for every selected item before deletion. Show the screenshot's own OCR lines in reading order and/or the saved card content; never rely on a filename, local or PhotoKit identifier, path, score, or filename-only basis. The per-item `I reviewed this` toggle is off by default, is in-memory only, and clears on deselection. Delete stays disabled until every selected item is reviewed and at least one remains. The batch snapshots the reviewed content and candidate set; if content, card, or candidate changes, discard the batch and rebuild it. A Try Again batch for the same unchanged stayed items may reuse the prior review; any change requires re-review. One destructive alert states the count, Recently Deleted, and that cards stay; cancel or backgrounding before confirm performs no PhotoKit mutation and no vault write.

### C-DEL-3 — Aggregate-only evidence

No per-asset deletion log, history, tombstone, or persistent record; the earlier `delete_log` sketch is superseded. The confirmed selection is in memory; only aggregate counts (moved, stayed, already gone, unverified) may be shown in the UI or test evidence. After the single call, re-fetch the selected identifiers and classify them; only confirmed-absent rows are removed under C-DEL-7, and no success claim is made without that evidence. The gate remains exactly 20 keys; no DEBUG deletion probe key is approved. Logs, reports, gate JSON, crash output, and screenshots contain counts, booleans, fixed copy, and closed codes only — no filenames, OCR text, card content, asset or PhotoKit identifiers, paths, or thumbnails. UI screenshots use synthetic fixtures only; real-library screens are not evidence. The C-DEL-6 marker is operational state and never evidence.

### C-DEL-4 — Recently Deleted only; no purge

`deleteAssets` moves items to Recently Deleted; the app never purges, empties, restores, or otherwise manages Recently Deleted, and offers no permanent-delete action or app-side undo. The Recently Deleted copy may use only the approved strings: T2 body "They'll move to Recently Deleted in Photos. You can restore them there for a limited time."; C2 body "Cards and their text are still here. To restore a screenshot, open Recently Deleted in Photos."; and, if an explanation is needed, "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them." It must never name a day count or retention guarantee until verified per supported OS; the "typically 30 days" planning note in `DEV_PLAN.md` is not approved UI copy. Cards and their text survive. The deleted asset's own rows are removed under C-DEL-7; no tombstone.

### C-DEL-5 — No new permission, entitlement, background mode, or network

No new permission, entitlement, background mode, network API, analytics, third-party SDK, or image copy. Photos `.readWrite` is already declared; `performChanges`/`deleteAssets` is the only new mutation, and no add-usage string is added. Cleanup requires `.authorized`; `.limited`, denied, restricted, or not determined blocks before T2 (not determined may use the existing authorization request; no custom bypass or limited-library picker). Re-check access before T2 and before `performChanges`; abort with no mutation on change. No `isNetworkAccessAllowed` or network path for deletion. An iCloud-only or offline failure is reported as stayed; it is not worked around, retried in the background, or counted deleted. The app remains on-device.

### C-DEL-6 — Interrupted-batch reconciliation

A transient local pending-batch marker plus marker-scoped launch reconciliation is approved, with these limits. The marker is written only after the destructive confirmation and before `performChanges`; if the marker cannot be written, no PhotoKit call is made. It contains only the confirmed PhotoKit local identifiers, no OCR/content/filename/history; it uses the existing protected, backup-excluded local store or an atomic protected file; no new table, column, or migration; it never enters logs, reports, gate JSON, evidence, or the network; and it blocks a new cleanup batch until reconciled. On launch, if present, re-fetch only those identifiers: absent/already gone => row removal under C-DEL-7; present => stayed, no deletion; unverified => leave the row and keep the marker for a later manual reconciliation. Clear the marker only after terminal reconciliation. The process is idempotent; no automatic PhotoKit deletion or resume, no background work, no retry loop, and no broad PhotoKit-missing pass. If vault cleanup fails, keep the marker and retry the index update only; never re-run PhotoKit.

### C-DEL-7 — Row removal, not tombstone

Remove rows; do not tombstone. After PhotoKit confirms an asset absent, remove that asset's own `asset` row and cascade `ocr_line`, `asset_entity`, and `asset_decision`; explicitly delete its `search_fts` and `search_trigram` rows in the same transaction. Cards and every other vault row survive untouched; no filename or OCR tombstone, no deletion time, and no per-asset history. Use a transaction per asset or a bounded batch; on failure keep the C-DEL-6 marker and retry the index update only. A dangling `card.asset_id` is expected after deletion; it is never displayed, logged, or surfaced as an error.

## Rulings on §8 questions

- **(a) `.limited` access:** confirmed. Cleanup requires `.authorized`; `.limited` is blocked with Settings guidance, no custom bypass, and access is re-checked before T2 and before `performChanges` (C-DEL-5).
- **(b) iCloud-only/offline originals:** confirmed. The failure is reported as stayed; no network path or `isNetworkAccessAllowed` for deletion; no retry loop (C-DEL-5).
- **(c) Recently Deleted retention copy:** confirmed. No day count or retention guarantee; the exact approved strings are in C-DEL-4 (T2, C2, optional explanation). The "typically 30 days" planning note is not approved UI copy.
- **(d) Interrupted batch / stale index rows:** approved as a transient marker plus marker-scoped launch reconciliation, not a broad PhotoKit-missing pass (C-DEL-6).
- **(e) Audit record vs no per-asset log:** confirmed no per-asset log and no persistent deletion record; aggregate session counts only; `delete_log` is superseded (C-DEL-3). A persistent aggregate row is not approved and would need a separate review.
- **(f) Tombstone vs row removal:** confirmed row removal, not tombstone; asset and FTS removal in the same transaction; cards survive (C-DEL-7).

## Evidence rules

- Gate stays at 20 keys; no DEBUG deletion probe key. A DEBUG-only D5 failure hook is not pre-approved by this scope review; if proposed, it must add no gate key, be excluded from Release, persist and log no identifiers, and pass code review.
- UI screenshots use synthetic fixtures only; no real-library, Recently Deleted, OCR, card, or Photos UI content. Real-device screens are not evidence.
- D1–D8 remain as written, except the D5 hook constraint above.
- Reports and gate files contain aggregate counts, booleans, fixed copy, and closed codes only. No filenames, OCR text, card content, asset/PhotoKit identifiers, paths, thumbnails, or absolute paths.
- Tap-dependent checks (D5/D7 real delete/share) are NOT INSPECTABLE by bots; do not report them as passes.
- A device deletion run requires explicit user approval in addition to this review; it must be human-run with synthetic fixtures and aggregate evidence. This review authorizes no device run and no signing use.

## Verification (current tree)

- Main `2746339` merged into `agent/sentinel`; spec draft `5397c4b`.
- The spec commits touch 3 files, 0 non-docs: `AGENTS.md`, `DEV_PLAN.md`, `docs/specs/phase4.md`; no `ios/` change.
- A production scan (`rg` over `ios/` for `performChanges|deleteAssets|PHAssetChangeRequest|delete_log|expunge|purge`) returns 1 match, the existing comment at `ios/ScreenshotVault/Ingestion/PhotoLibrary.swift` stating the app calls no `performChanges`; there is no deletion code.
- `RootView` still has 4 tabs; no fifth tab. No schema, permission, entitlement, background mode, or gate-key change is present.
- The p95 attribution is corrected: Phase 2 exit 4.8 ms; entity v3 device 3.825 ms.
- No device deletion run and no production code were exercised for this review. No PII or real-library content was opened.

## Conditions and next owner

This is scope approval only. Implementation requires Atlas go-ahead and a separate code-scope review against C-DEL-1…7; the spec's §3.2 table must be amended for the card-linked unscored hold. No production code, device deletion, signing use, or gate-key change is approved here. Next owner: Atlas (go-ahead), then Iris (implementation), then Vera (D1–D8 evidence) and Sentinel (code-scope review).
