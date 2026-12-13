# Phase 4 scoping — reviewed deletion of screenshot originals

Owner: Nova · Status: scope approved with conditions (Sentinel C-DEL-1…7 at `f844cce`);
implementation not started · Date: 2026-12-13
Scope: cleanup of screenshot originals only. This is a **spec**. No implementation, schema
migration, production code, or UI exists, and none may start until an Atlas go-ahead and a
separate code-scope review. Sentinel's review is APPROVED WITH CONDITIONS (scope only):
`reports/governance/phase4-scope-review-2026-12-13.md`. The canonical C-DEL-1…7 text is
recorded verbatim in §6.

## 1. Purpose and evidence base

Phase 4 completes the product north star's last step: after a screenshot has been found by its
text, captured into an editable card, and organized, offer **reviewed** deletion of the
original. Deletion is the most destructive action in the product, so this spec starts from the
most conservative reading of every guardrail.

Three claims this phase must make visibly true:

1. Nothing is deleted until the user has seen the screenshot's own content locally — its OCR
   text and/or its saved card — and has explicitly confirmed.
2. A confirmed batch is a PhotoKit delete request, not an app-side purge. The originals land in
   **Recently Deleted**, and the app offers no path to empty it.
3. Cards and their captured text survive the deletion of the screenshot and never depend on the
   asset row.

Evidence base (aggregate only):

- Phase 1 retrieval is signed off; Phase 2 capture/review/export is signed at `f710a6c`
  (14,979/14,979 indexed, 0 failed, 547,855 OCR lines, post-scan p95 4.8 ms at exit; the
  later entity-v3 window measured 3.825 ms on device).
- Phase 3 X1 multi-card export is merged at `0427afc`; entity candidate generation v3 is
  merged at `68bbc7c` (`09f5b6c` wording/test fixup). Usefulness v1 bands and the
  keep/review/discard labels are in force.
- Source inspection at `2818b4d` (main, 2026-12-13), not a runtime claim:
  - Tabs are Library, Search, Review, Scan (tags 0, 1, 3, 2). The Library toolbar carries
    **Cards** and **Scan**. Review has decisions, batch labels, and **Capture card**.
  - `ios/ScreenshotVault/Ingestion/PhotoLibrary.swift` requests `.readWrite` and states that
    the app never calls `performChanges` and declares no add-usage string.
  - `asset_decision` is a label with `ON DELETE CASCADE`; `card.asset_id` is a plain text
    reference with no foreign key, so a card already outlives its screenshot by design.
  - Thumbnails are fetched live from PhotoKit on demand; the vault stores no image or
    thumbnail. After a screenshot is deleted, its thumbnail will not load.
  - No deletion, cleanup, trash, `performChanges`, `deleteAssets`, or purge code exists.

No deletion behavior has been measured. This document does not claim that any simulator or
device run exists, that iOS presents a system confirmation, or that Recently Deleted keeps
items for a fixed number of days.

## 2. Non-goals

- **No automatic deletion.** No deletion on scan, index, capture, card save, decision change,
  app launch, a timer, a schedule, a background task, or a "delete after capture" setting.
  The app never deletes because a score or a heuristic says so.
- **No scheduled or timed cleanup**, no "clean up now" reminder that deletes anything, and no
  notification-triggered deletion.
- **No purge and no permanent delete.** The app never empties Recently Deleted, never calls an
  expunge/permanent-delete API, and offers no "delete forever" control. Recently Deleted is the
  only safety net.
- **No select-all, "delete everything", or bulk cleanup of the whole library.** No batch limits
  beyond the single cap stated in §3.2.
- **No cloud, sync, accounts, analytics, telemetry, crash reporting, or third-party SDK.** No
  network API is added; deletion evidence is local and aggregate-only.
- **No image copies.** The app does not copy, cache, or export the original to justify deletion.
- **No duplicate detection, similarity grouping, or automatic "junk" classification** as a
  deletion candidate. The two candidate classes in §3.2 are the only source.
- **No other PhotoKit changes.** No album add/remove, favorite change, metadata edit, creation
  request, resource edit, or library-wide change. The only mutation is `deleteAssets` for the
  confirmed selection.
- **No deletion from Search or from card screens.** Search stays read-only; deleting a card
  never touches a screenshot.
- **No reuse of filenames as deletion context.** A cleanup row never shows a filename, local
  identifier, or path, and no confirmation can rest on a filename alone.
- **No app-side undo stack.** The app cannot restore; recovery belongs to Recently Deleted in
  Photos. Atlas ruled no in-app undo (§8).

## 3. User flow

### 3.1 Entry, screen map, and tab boundary

Phase 4 adds **no tab** and does not reorder or retag the existing four. The DEBUG
`-initial-tab` contract and the gate's Search tab selection stay unchanged.

Entry (Atlas decision): a **Cleanup** action in the Review tab's footer, directly below the
existing line **Nothing here deletes a screenshot. Cleanup comes later, with your review.** It
pushes a Cleanup screen. Rationale: the user arrives from the place where Keep / Review / Not
useful were decided, the existing copy already points there, and the Library toolbar stays
uncrowded. A Library toolbar overflow item next to **Cards** was the alternative; a fifth tab is
not used.

Surfaces:

| # | Surface | Presentation | Primary content |
|---|---|---|---|
| C0 | Cleanup | Pushed screen from Review | Candidate sections, selection, review entry |
| T1 | Review before deleting | Sheet or pushed detail | Per-item OCR text and saved card, review acknowledgement |
| T2 | Confirmation | iOS alert | Count, Recently Deleted, cards stay, destructive confirm |
| C1 | Progress | In-place state on C0 | Count only; controls disabled |
| C2 | Result | In-place state on C0 | Deleted / stayed / already gone counts, restore explanation |

One destructive action at a time. While a batch is in progress, C0 is not dismissible into a
second cleanup flow and no other PhotoKit mutation can start from the app.

### 3.2 Candidate classes and exclusions

Only two classes are eligible. The app never offers an arbitrary screenshot from the Library or
Search for deletion in Phase 4.

| Class | Eligibility | Why it is offered |
|---|---|---|
| **A. Marked not useful** | `asset_decision.decision = discard`, asset is indexed, and it has at least one OCR line or a non-empty saved card | The user already labeled it; its own text is available to review |
| **B. Content saved in a card** | At least one non-empty saved card exists, the asset is indexed, the asset has a usefulness score, and the decision is `null` or `discard` | The content the user cares about is already captured in the vault |

Rules and exclusions:

- **Keep and Review decisions are never candidates.** A `keep` asset stays in Photos even if a
  card exists; a `review` asset must finish triage first. The user can change the label and
  return.
- **An empty card is not content.** A card with no body and no non-empty field cannot satisfy
  class B. Card validation normally prevents an empty save, but Phase 4 guards legacy or damaged
  rows. An asset with an empty card can still qualify under class A through its OCR text.
- **No reviewable content means no candidate.** An asset with zero OCR lines and no non-empty
  card is excluded: there is nothing for the user to see, and filename-only deletion is
  prohibited.
- **Unscored assets are not offered.** An asset with no usefulness score, no user decision, and
  no card never appears. A card-linked asset without a score is **held until scoring** (C-DEL-1);
  only a scored asset can qualify under class B, where the saved card supplies the review content
  and the score marks the asset as eligible to leave.
- **Assets that vanish after the list loads** are not silently dropped; they are classified at
  execution time (§4).
- **Deduplication:** an asset that is both marked not useful and card-linked appears once, with
  both reasons shown.
- **Cap:** a selection is capped at **50** (Atlas decision, matching export). The cap is enforced
  at selection and again before execution. There is no Select All, no "select these N for me",
  and no hidden per-day limit.
- The list itself may contain more than 50 candidates; the user selects up to 50 at a time.

### 3.3 C0 — Cleanup list

- Navigation title: **Cleanup**.
- Header: **Reviewed deletion only. Nothing is removed automatically.**
- Count caption: **N ready to review · M saved cards** (counts only).
- Two sections, always in this order:
  - **Marked not useful** — caption **You labeled these Not useful. Check the text before
    deleting.**
  - **Saved in cards** — caption **The content is saved in a card. The screenshot can go.**
- Row anatomy: thumbnail, date, band/decision label, a two-line OCR snippet (the screenshot's
  own text), and a **Saved card** badge when one exists. Never a filename, local identifier, or
  path.
- Selection: 44 pt checkmarks, footer **Review N…** disabled at zero, and a live **N selected**
  count. There is no Select All.
- Tapping a row (not the checkmark) opens T1 for that item; the row can also be selected without
  opening T1, but T1 review is mandatory before deletion (§3.4).
- The screen footer repeats **Nothing is deleted until you confirm.** Where a Recently Deleted
  explanation is shown, it uses only the approved sentence **Photos keeps deleted items in
  Recently Deleted. Open Recently Deleted in Photos to restore them.** (C-DEL-4). No day count.
- States:

| State | When | Content |
|---|---|---|
| C0-empty | No eligible candidates | **Nothing to clean up.** Body: **Screenshots you mark Not useful, or whose content you save in a card, will appear here for review.** No action deletes anything |
| C0-loading | Candidate read in progress | `ProgressView` + **Checking what's ready…**; no skeleton |
| C0-failed | Vault read error | **Cleanup is unavailable.** Body: **The on-device vault couldn't be read. Nothing was deleted.** **Try Again** |
| C0-blocked-scan | Scan or index running | **Finish scanning first.** Body: **Cleanup needs an up-to-date index. Nothing was deleted.** Actions disabled |
| C0-blocked-access | Photos access is not full | **Photos access is off or limited.** Body: **Cleanup needs full access to compare the library. Nothing was deleted.** Action opens Settings guidance; no custom bypass and no limited-library picker (C-DEL-5) |

Empty and failed are different messages. A failed read never renders as "nothing to clean up".

### 3.4 T1 — Text review before deleting

Text review is mandatory for **every** selected item. The guardrail requires it before deleting
a screenshot the app marked useful; applying it to every candidate is stricter, simpler to
verify, and cannot be weakened by a future scoring change.

T1 contents, per item:

1. Date and band/decision label.
2. Thumbnail when PhotoKit can supply it; otherwise a neutral placeholder with **Preview
   unavailable** — the text review still proceeds. The thumbnail is never the only evidence.
3. **Recognized text** — the full OCR lines in reading order, scrollable. No confidence
   percentage, no score, no filename, no identifier. If there are no lines: **No text was read
   from this screenshot.**
4. **Saved card** when present — kind, title, body, and non-empty fields, so the user sees what
   remains. An **Open card** link may open the card screen, but leaving T1 does not clear an
   already-recorded review for that item. If the card's source-app snapshot is shown, it uses
   the existing label/band wording; cleanup adds no confidence number and no correction flow.
5. **What stays after deletion** — **Saved cards: K. Their text stays in this app. Thumbnails
   may disappear.**
6. An explicit **I reviewed this** toggle, off by default. Deselecting the item clears it. The
   acknowledgement is in-memory for this cleanup session and does not persist across relaunch.
7. A secondary **Keep in Photos** action that removes the item from the batch.

T1 footer: **Delete N screenshots…** (destructive), disabled until every selected item has
**I reviewed this** on and at least one item remains. The button label repeats the count. A
**Cancel** action leaves everything untouched.

The user cannot reach T2 from an item whose review contains neither OCR text nor a saved card;
such an asset is excluded in §3.2, and any legacy row that reaches T1 shows the block copy
**This screenshot has no text and no saved card, so there is nothing to review. It can't be
deleted here.**

### 3.5 T2 — Confirmation

Tapping **Delete N screenshots…** opens one alert. Exact copy requirements:

- Title: **Delete N screenshots?**
- Body (approved wording, C-DEL-4): **They'll move to Recently Deleted in Photos. You can
  restore them there for a limited time.**
- Body, cards line: **Cards and their text stay in this app. Thumbnails may disappear.**
- Confirm button: **Delete N Screenshots** (destructive role; count repeated).
- Cancel button: **Cancel** (default; no other destructive affordance).
- No "permanent", "forever", "30 days", "empty Recently Deleted", filename, OCR text, asset
  identifier, or count that disagrees with the snapshot.

Rules:

- The selection is snapshotted before T2. The batch also snapshots the reviewed OCR/card
  content it showed; if the underlying candidate set, OCR lines, or a reviewed card changes,
  the batch is discarded and rebuilt. The alert count is never stale.
- Only one alert and one `performChanges` call per batch.
- The app does not rely on an OS-provided confirmation prompt. If PhotoKit or the OS shows an
  additional prompt, that is outside this spec; the in-app confirmation is always required.
- Cancel, swipe-dismiss, or app backgrounding before the confirm tap performs no PhotoKit
  mutation and no vault write.

### 3.6 C2 — Completion, failures, and Recently Deleted

There is no app-side undo and no success toast that outruns PhotoKit. The completion state
reports what the app can actually verify.

Claim tiers:

1. `performChanges` throws: **Photos couldn't delete these screenshots.** No item is counted
   as deleted. If the error could have partially applied, say **Photos reported an error. Check
   Recently Deleted before retrying.** and re-fetch before showing counts.
2. `performChanges` returns and the per-identifier re-fetch shows the asset absent: count it as
   **moved to Recently Deleted**.
3. Re-fetch shows the asset still present: count it as **stayed in Photos**, never as deleted.
4. Re-fetch itself fails: **Photos reported the request completed. Check Recently Deleted in
   Photos to confirm.** Do not claim per-asset success.

Completion copy:

| Result | Copy |
|---|---|
| All succeeded | **N moved to Recently Deleted.** Body: **Cards and their text are still here. To restore a screenshot, open Recently Deleted in Photos.** |
| Partial | **N of M moved to Recently Deleted. K stayed in Photos.** Body repeats the restore sentence and offers **Try Again** for K |
| None succeeded | **Nothing was deleted.** Body: **Photos didn't complete the request. Your screenshots are still in Photos.** **Try Again** |
| Some already gone | **N moved to Recently Deleted. K were already gone from Photos.** Do not count the K as the app's success; if N is 0, say **None moved. K were already gone.** |
| Vault update failed after deletion | **The screenshots moved to Recently Deleted, but this app couldn't update its list.** Offer **Try Again** to retry the index update for the confirmed identifiers without re-running PhotoKit; no success claim for the index |

**Try Again** for stayed items is a new confirmed batch: it reuses the prior review only when the
stayed items and their content are unchanged, otherwise it requires re-review, and it always
re-runs T2 (C-DEL-1, C-DEL-2). It is never automatic. The Try Again on a vault-update failure
retries only the index update and re-runs no PhotoKit call.

Recently Deleted explanation (copy constraints, C-DEL-4):

- Approved strings only: T2 body **They'll move to Recently Deleted in Photos. You can restore
  them there for a limited time.**; C2 body **Cards and their text are still here. To restore a
  screenshot, open Recently Deleted in Photos.**; optional explanation **Photos keeps deleted
  items in Recently Deleted. Open Recently Deleted in Photos to restore them.**
- The app must not promise a number of days, a retention guarantee, or an "empty" date. The
  current OS retention is unverified here; `DEV_PLAN.md`'s "typically 30 days" is a planning
  note, not approved UI copy.
- The app must not offer to restore, empty, or manage Recently Deleted, and must not read
  trashed assets.
- After completion, and **after the index update succeeds**, the deleted screenshots leave the
  Library, Search, and Review lists/counts; cards remain visible and openable. An index-update
  failure is reported separately (§4) and is not hidden by a success message. A **View cards**
  action may open the Cards screen; it is optional.

### 3.7 Accessibility and stable identifiers

- VoiceOver C0 row: "{date}. {Marked not useful | Saved in a card}. {OCR snippet}. {Reviewed |
  Not reviewed}. Double-tap to review." Never a filename.
- T1 acknowledges state: "I reviewed this, button, not selected/selected." The delete button
  announces its disabled state and repeats the count.
- T2 focus: the destructive confirm repeats the count; the cancel action remains available.
  VoiceOver must announce **Recently Deleted** in the body.
- Dynamic Type: rows wrap; T1 text scrolls; footer buttons stack full-width at AX3 and above;
  the confirmation body never truncates the count or the Recently Deleted sentence.
- Color is never the only signal for selection, review state, or destructive role.
- The thumbnail is skipped by VoiceOver; the text is the review content.

Identifiers for QA:

| Identifier | Element |
|---|---|
| `cleanup.screen` | C0 container |
| `cleanup.list` | candidate list |
| `cleanup.section.discard` / `cleanup.section.cards` | sections |
| `cleanup.row` | each candidate row |
| `cleanup.row.select` | checkmark |
| `cleanup.row.reviewed` | reviewed badge |
| `cleanup.footer.review` | **Review N…** |
| `cleanup.state.empty` / `cleanup.state.error` / `cleanup.state.blocked` | states |
| `cleanup.review.sheet` | T1 container |
| `cleanup.review.item` | one item in T1 |
| `cleanup.review.text` | OCR text block |
| `cleanup.review.card` | saved-card block |
| `cleanup.review.ack` | **I reviewed this** toggle |
| `cleanup.review.delete` | **Delete N screenshots…** |
| `cleanup.confirm` | T2 alert |
| `cleanup.confirm.delete` / `cleanup.confirm.cancel` | alert actions |
| `cleanup.progress` | C1 |
| `cleanup.result` | C2 |

### 3.8 Wireframes — MODEL, not shipped

These are layout models, not screenshots, and describe no verified behavior.

```
Cleanup
Reviewed deletion only. Nothing is removed automatically.
7 ready to review · 3 saved cards

Marked not useful
You labeled these Not useful. Check the text before deleting.
┌──────┐  3 Dec 2026        Not useful            [ ] select
│thumb │  "…OCR snippet from the screenshot…"
└──────┘  Saved card
┌──────┐  1 Dec 2026        Not useful            [x] selected
│thumb │  "…OCR snippet…"
└──────┘

Saved in cards
The content is saved in a card. The screenshot can go.
┌──────┐  28 Nov 2026       Likely useful         [ ] select
│thumb │  "…OCR snippet…"        Saved card (2)
└──────┘
Nothing is deleted until you confirm.
Photos keeps deleted items in Recently Deleted.
Open Recently Deleted in Photos to restore them.
                                   [ Review 1… ]
```

```
Review 1 before deleting                         [Cancel]
┌──────┐  3 Dec 2026 · Marked not useful
│thumb │  Recognized text
└──────┘  "…full OCR lines, scrollable…"
          Saved card: Receipt or order
          "…card body and fields…"
          What stays: Saved cards: 1. Their text stays.
          [ Keep in Photos ]        [ I reviewed this ]
                                   [ Delete 1 screenshot… ]
```

```
Delete 1 screenshot?
They'll move to Recently Deleted in Photos.
You can restore them there for a limited time.
Cards and their text stay in this app. Thumbnails may disappear.
                 [ Cancel ]   [ Delete 1 Screenshot ]
```

## 4. Safety and failure behavior

| Condition | Behavior | Copy constraint |
|---|---|---|
| No selection | **Review N…** disabled; no T2, no `performChanges` | Count 0 never opens a confirm |
| Empty card or no reviewable content | Excluded in C0; blocked in T1 if reached | No filename-only path |
| Photos access denied, restricted, limited, or not determined | Block before T2; cleanup requires `.authorized`. `.limited` is blocked with Settings guidance and no custom limited-library picker. Not determined may use the existing authorization request, never a custom prompt | **Photos access is off or limited. Nothing was deleted.** No bypass (C-DEL-5) |
| Access revoked between T1 and confirm | Re-check before T2 and again before `performChanges`; abort with no mutation | **Photos access changed. Nothing was deleted.** |
| Access revoked during `performChanges` | Treat as an error; re-fetch; report counts or the unverified-request copy | Never claim success |
| Scan or index running | C0 blocked; if a scan starts while C0 is open, disable delete and explain | **Finish scanning first.** |
| Batch already running | Re-entry disabled; one `performChanges` at a time | No queue, no background |
| Asset vanished before execution | Fetch identifiers immediately before the change; missing ones are counted **already gone**, not deleted | Do not call delete on nil |
| Some assets fail | Per-asset re-fetch classifies deleted/present; partial copy names counts only | No silent skip |
| `performChanges` error | Do not count as success; re-fetch before any count | Fixed copy, no raw error string |
| Re-fetch unavailable | Report **request completed, confirm in Photos** | No per-asset claim |
| Vault cleanup write fails | Retry the index update for the confirmed identifiers without re-running PhotoKit; keep the C-DEL-6 marker until reconciliation; do not roll back a confirmed PhotoKit deletion | **Couldn't update this app's list. Try again.** |
| App killed mid-batch | A transient pending-batch marker is written after the destructive confirmation and before `performChanges`, holding only the confirmed PhotoKit identifiers; it is protected and backup-excluded and adds no table or column. Marker-scoped launch reconciliation re-fetches only those identifiers: absent => row removal, present => stayed, unverified => row and marker kept. No broad PhotoKit-missing pass, no automatic deletion or resume | No history, no false success (C-DEL-6) |
| iCloud-only original offline | `deleteAssets` may require network; the app adds no network path and does not set `isNetworkAccessAllowed` for deletion. The asset is counted **stayed in Photos**; no background retry loop | Failure is expected, not a pass (C-DEL-5) |
| DEBUG failure injection (D5) | Not pre-approved by the scope review. If Iris proposes one, it adds no gate key, stays out of Release, persists and logs no identifiers, and passes code review | No test-only deletion path ships |
| Card `asset_id` now missing | Card still opens and exports from its snapshot; hide/disable **Update source app**; thumbnail may be absent | No identifier or path in the error |
| Deleted asset restored in Photos later | A later scan re-adds and re-indexes it as a fresh asset; the per-app source rule still applies; a card may regain its thumbnail | No deletion history is claimed |

No silent skips: every selected identifier appears in exactly one result bucket — moved, stayed,
already gone, or unverified. Counts must sum to the confirmed selection count.

## 5. Data model impact

Phase 4 needs no new table, column, migration, or gate key. Approved shape — Sentinel C-DEL-3,
C-DEL-6, and C-DEL-7 (Iris owns the implementation details listed at the end of this section):

- **Remove only the deleted screenshot's own rows; no tombstone (C-DEL-7).** After each
  identifier is confirmed absent from PhotoKit, delete the `asset` row in one transaction per
  asset (or a bounded batch). The existing `ON DELETE CASCADE` removes `ocr_line`,
  `asset_entity`, and `asset_decision` for that asset.
- **Delete the FTS rows explicitly.** `search_fts` and `search_trigram` are virtual tables with
  no foreign key; their rows for the deleted asset must be removed in the same transaction
  (C-DEL-7). This removes a phantom result, not a change to tokenizer, ranking, or query
  semantics for live assets.
- **Cards are untouched.** `card.asset_id` has no foreign key (the C-CARD-1/3 design), so cards
  survive; their text, fields, source date, and source-app snapshot are unchanged. A dangling
  `asset_id` is expected and must never be displayed, logged, or used in an error string.
- **Other vault rows are untouched.** `source_app_rule`, other assets, other decisions, and all
  cards stay. No vault-wide reset, purge, or reindex is part of deletion.
- **No persistent deletion record (C-DEL-3).** The confirmed selection exists in memory only;
  Phase 4 stores no deletion history, destination, tombstone, or per-asset log. The DEV_PLAN
  `delete_log` sketch is superseded. Only aggregate session counts (moved, stayed, already gone,
  unverified) may be shown. A persistent aggregate row is not approved and would need a separate
  review.
- **Interrupted-batch reconciliation is approved as a transient marker (C-DEL-6).** The marker
  is written only after the destructive confirmation and before `performChanges`; if the marker
  cannot be written, no PhotoKit call is made. It holds only the confirmed PhotoKit local
  identifiers — no OCR text, card content, filename, or history — in the existing protected,
  backup-excluded local store or an atomic protected file. No new table, column, or migration.
  It never enters logs, reports, gate JSON, evidence, or the network, and it blocks a new
  cleanup batch until reconciled. On launch, reconciliation re-fetches only those identifiers:
  absent/already gone => row removal under C-DEL-7; present => stayed, no deletion; unverified
  => leave the row and keep the marker for a later manual reconciliation. The marker is cleared
  only after terminal reconciliation; the process is idempotent. No automatic PhotoKit deletion
  or resume, no background work, no retry loop, and no broad PhotoKit-missing pass. If vault
  cleanup fails, keep the marker and retry the index update only; never re-run PhotoKit.
- **Restore path:** a restored PhotoKit asset reappears in a later scan and is re-upserted under
  the same local identifier; no deletion marker blocks it.

Needs Iris confirmation (implementation detail, not open policy):

1. The FTS delete helper and the per-asset transaction boundary: `asset` plus its cascaded
   `ocr_line`, `asset_entity`, and `asset_decision`, plus `search_fts` and `search_trigram`, in
   one transaction per asset.
2. How `updateCardSourceApp` presents a missing asset without surfacing the identifier
   (C-CARD-3).
3. The marker's concrete location in the existing protected, backup-excluded store, its
   write-failure path (no PhotoKit call when the write fails), and the launch reconciliation
   scope (only the marker's identifiers; idempotent; no broad PhotoKit-missing pass).

## 6. Privacy and governance

New code surface, not a new permission: the app already declares Photos `.readWrite`; Phase 4
adds `PHPhotoLibrary.performChanges` with `PHAssetChangeRequest.deleteAssets` for the confirmed
selection only. It introduces **no add-usage string, no new entitlement, no background mode, no
network API, no analytics, and no third-party SDK**. No image bytes are copied, cached, or
exported; the review thumbnail is the existing on-demand PhotoKit fetch, not a stored copy. The
only new PhotoKit mutation is the confirmed delete.

**Canonical text — Sentinel, `reports/governance/phase4-scope-review-2026-12-13.md`.** These
seven conditions replace the earlier title-only placeholders and may not be weakened by
implementation. The §3.2 table in this spec is already amended to match the class B scoring
ruling in C-DEL-1.

### C-DEL-1 — Confirmed selection only

Deletion is user-initiated and batch-confirmed only. Eligible assets are only:

- **(A)** indexed `discard` assets with at least one OCR line or a non-empty saved card; or
- **(B)** indexed assets with a non-empty saved card and decision null/discard. A card-linked
  asset without a score is held until scoring; the §3.2 table must be amended to match this
  ruling.

Keep/Review, empty-card, no-text/no-card, unscored-only, and no-content assets are excluded;
Keep wins over card linkage. Cap 50 at selection and execution; no Select All, no hidden per-day
limit, and no per-asset delete from Library, Search, or detail. One destructive batch at a time;
C0 is not dismissible while a batch exists; no automatic, scheduled, background, timer, launch,
scan, capture, or score-driven deletion. One explicit destructive confirmation; exactly one
`PHPhotoLibrary.performChanges` with `deleteAssets` per confirmed batch. A user-initiated Try
Again for stayed items is a new confirmed batch; it is never automatic.

### C-DEL-2 — Text review before delete

Text review is mandatory for every selected item before deletion. Show the screenshot's own OCR
lines in reading order and/or the saved card content; never rely on a filename, local or PhotoKit
identifier, path, score, or filename-only basis. The per-item `I reviewed this` toggle is off by
default, is in-memory only, and clears on deselection. Delete stays disabled until every selected
item is reviewed and at least one remains. The batch snapshots the reviewed content and candidate
set; if content, card, or candidate changes, discard the batch and rebuild it. A Try Again batch
for the same unchanged stayed items may reuse the prior review; any change requires re-review.
One destructive alert states the count, Recently Deleted, and that cards stay; cancel or
backgrounding before confirm performs no PhotoKit mutation and no vault write.

### C-DEL-3 — Aggregate-only evidence

No per-asset deletion log, history, tombstone, or persistent record; the earlier `delete_log`
sketch is superseded. The confirmed selection is in memory; only aggregate counts (moved, stayed,
already gone, unverified) may be shown in the UI or test evidence. After the single call, re-fetch
the selected identifiers and classify them; only confirmed-absent rows are removed under C-DEL-7,
and no success claim is made without that evidence. The gate remains exactly 20 keys; no DEBUG
deletion probe key is approved. Logs, reports, gate JSON, crash output, and screenshots contain
counts, booleans, fixed copy, and closed codes only — no filenames, OCR text, card content, asset
or PhotoKit identifiers, paths, or thumbnails. UI screenshots use synthetic fixtures only;
real-library screens are not evidence. The C-DEL-6 marker is operational state and never
evidence.

### C-DEL-4 — Recently Deleted only; no purge

`deleteAssets` moves items to Recently Deleted; the app never purges, empties, restores, or
otherwise manages Recently Deleted, and offers no permanent-delete action or app-side undo. The
Recently Deleted copy may use only the approved strings: T2 body "They'll move to Recently
Deleted in Photos. You can restore them there for a limited time."; C2 body "Cards and their text
are still here. To restore a screenshot, open Recently Deleted in Photos."; and, if an explanation
is needed, "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to
restore them." It must never name a day count or retention guarantee until verified per supported
OS; the "typically 30 days" planning note in `DEV_PLAN.md` is not approved UI copy. Cards and
their text survive. The deleted asset's own rows are removed under C-DEL-7; no tombstone.

### C-DEL-5 — No new permission, entitlement, background mode, or network

No new permission, entitlement, background mode, network API, analytics, third-party SDK, or
image copy. Photos `.readWrite` is already declared; `performChanges`/`deleteAssets` is the only
new mutation, and no add-usage string is added. Cleanup requires `.authorized`; `.limited`,
denied, restricted, or not determined blocks before T2 (not determined may use the existing
authorization request; no custom bypass or limited-library picker). Re-check access before T2 and
before `performChanges`; abort with no mutation on change. No `isNetworkAccessAllowed` or network
path for deletion. An iCloud-only or offline failure is reported as stayed; it is not worked
around, retried in the background, or counted deleted. The app remains on-device.

### C-DEL-6 — Interrupted-batch reconciliation

A transient local pending-batch marker plus marker-scoped launch reconciliation is approved, with
these limits. The marker is written only after the destructive confirmation and before
`performChanges`; if the marker cannot be written, no PhotoKit call is made. It contains only the
confirmed PhotoKit local identifiers, no OCR/content/filename/history; it uses the existing
protected, backup-excluded local store or an atomic protected file; no new table, column, or
migration; it never enters logs, reports, gate JSON, evidence, or the network; and it blocks a new
cleanup batch until reconciled. On launch, if present, re-fetch only those identifiers:
absent/already gone => row removal under C-DEL-7; present => stayed, no deletion; unverified =>
leave the row and keep the marker for a later manual reconciliation. Clear the marker only after
terminal reconciliation. The process is idempotent; no automatic PhotoKit deletion or resume, no
background work, no retry loop, and no broad PhotoKit-missing pass. If vault cleanup fails, keep
the marker and retry the index update only; never re-run PhotoKit.

### C-DEL-7 — Row removal, not tombstone

Remove rows; do not tombstone. After PhotoKit confirms an asset absent, remove that asset's own
`asset` row and cascade `ocr_line`, `asset_entity`, and `asset_decision`; explicitly delete its
`search_fts` and `search_trigram` rows in the same transaction. Cards and every other vault row
survive untouched; no filename or OCR tombstone, no deletion time, and no per-asset history. Use a
transaction per asset or a bounded batch; on failure keep the C-DEL-6 marker and retry the index
update only. A dangling `card.asset_id` is expected after deletion; it is never displayed, logged,
or surfaced as an error.

Evidence rules (confirmed by Sentinel's review):

- Gate evidence, logs, reports, screenshots, and crash output contain counts, booleans, fixed
  copy, and closed error codes only — no filenames, OCR text, card content, asset identifiers,
  PhotoKit identifiers, paths, or exported thumbnail files. UI screenshots use synthetic
  fixtures only; real-library and Recently Deleted screens are not evidence.
- The gate stays at exactly 20 keys; no DEBUG deletion probe key is approved. A DEBUG-only D5
  failure hook is not pre-approved: if proposed, it adds no gate key, stays out of Release,
  persists and logs no identifiers, and passes code review.
- The app remains on-device. Deletion works without a network; an iCloud-only failure is
  reported, never worked around with network access, and no `isNetworkAccessAllowed` path is
  added for deletion.
- One destructive action at a time; no background, timed, or automatic deletion can be added
  later without a new scope review.
- Tap-dependent checks (D5/D7 real delete/share) are NOT INSPECTABLE by bots; do not report them
  as passes.
- A device deletion run requires explicit user approval in addition to this review; it is
  human-run with synthetic fixtures and aggregate evidence. This review authorizes no device run
  and no signing use.
- Any change to the permission, network, PhotoKit-mutation, or evidence surface voids this
  scope review and requires Sentinel to review the change before integration.

## 7. Acceptance criteria (QA-testable)

Run with synthetic fixtures; report aggregate counts only. This host has no tap automation, so
any check that needs a tap is **NOT INSPECTABLE** when a bot runs it and must be labeled so, not
reported as a pass. A human-run simulator or device check is required for those.

| # | Check | Setup | Expected | Host |
|---|---|---|---|---|
| **D1** | Candidate gating and cap | Indexed synthetic assets across keep/review/discard/undecided, with and without cards; one empty card; one no-text/no-card asset; one card-linked but unscored asset | C0 shows only class A/B; keep/review, empty-card, unscored-only, card-linked-unscored (held until scoring), and no-content assets are absent; no Select All; 51st selection is refused; count is live | Simulator |
| **D2** | Mandatory text review | Select 2 candidates, one card-linked, one OCR-only | Delete is disabled until both **I reviewed this** toggles are on; T1 shows full OCR and/or card content; no filename or identifier appears; deselecting clears the ack; a no-content legacy item is blocked | Simulator |
| **D3** | Confirmation and cancel | Select N, review all, tap delete, then Cancel | Exactly one alert with the count, Recently Deleted, and cards-stay copy; cancel performs 0 `performChanges`, 0 vault writes, and leaves the list, counts, and Photos unchanged | Simulator (cancel half is tap-dependent → NOT INSPECTABLE by bot) |
| **D4** | Deletion lands in Recently Deleted | N synthetic assets in the simulator Photos library (or device if the runtime has no Recently Deleted) | After confirm, the N are gone from the Photos library, present in Recently Deleted, gone from Library/Search/Review counts, and their cards still open and export; counts match | Simulator or device; human tap; NOT INSPECTABLE by bot |
| **D5** | Failed-asset reporting | Revoke Photos access before confirm; one iCloud-only asset offline; one asset deleted elsewhere first; a DEBUG failure injection only if separately approved (NOT pre-approved by the scope review; it must add no gate key, stay out of Release, and log no identifiers) | Each condition yields a fixed message and exact counts; no silent skip; nothing is counted deleted without PhotoKit evidence; no filename or raw error string | Device-only for real conditions; simulator with an approved DEBUG injection |
| **D6** | Zero selection / empty card cannot delete | 0 selected; empty-card asset; DEBUG invocation with 0 | Delete is disabled; no alert opens; no `performChanges`; empty card is excluded and cannot be forced | Simulator |
| **D7** | Airplane-mode identity and no network | Device in airplane mode; local synthetic assets; one iCloud-only asset | No network API is called; local-asset deletion produces the same copy and result as online; an iCloud-only failure is reported and stays in Photos; no network error string or retry loop | Device-only; NOT INSPECTABLE by bot |
| **D8** | Evidence hygiene and static audit | Gate JSON, logs, report, screenshots; repository scan | No filename, OCR text, card content, asset/PhotoKit identifier, path, or exported thumbnail file in evidence; UI screenshots use synthetic fixtures; exactly one `performChanges` call site, `deleteAssets` only; no expunge/purge, no other PhotoKit mutation, no `URLSession`/socket/analytics | Simulator + static scan |

If a host cannot perform a tap-dependent check, record **NOT INSPECTABLE** with the reason; do
not substitute a code inspection for a runtime pass.

## 8. Rulings — all questions resolved

The draft's open questions are resolved below. Each answer is a ruling, not a proposal.

1. **Entry placement (Atlas).** Resolved: **Cleanup** action in the Review footer; no fifth tab,
   and the DEBUG `-initial-tab` contract is untouched.
2. **Batch cap (Atlas).** Resolved: **50**, matching export, enforced at selection and again
   before execution; the cap is visible and never a hidden limit.
3. **"Not useful" with no text and no card; card-linked unscored (Atlas, C-DEL-1).** Resolved:
   excluded, because there is nothing to review; a card-linked asset **without a score is held
   until scoring**, and class B in §3.2 now requires a score.
4. **Card-linked asset that also has a Keep decision (Atlas).** Resolved: **Keep wins**;
   excluded until the user changes the label.
5. **Undo affordance (Atlas).** Resolved: **none in-app**; Recently Deleted is the explanation
   and the only recovery path. The app cannot restore a PhotoKit asset.
6. **Durable audit versus no record (Sentinel C-DEL-3).** Resolved: **no per-asset log, history,
   tombstone, or persistent record**; aggregate session counts only; `delete_log` is superseded.
   The gate stays at exactly 20 keys and no DEBUG deletion key is approved. A persistent
   aggregate row is not approved and needs a separate review.
7. **Tombstone versus row removal (Sentinel C-DEL-7).** Resolved: **row removal** — the asset row
   with cascade plus its FTS rows in the same transaction; cards survive; no tombstone.
8. **iCloud-only originals offline (Sentinel C-DEL-5).** Resolved: the failure is **stayed in
   Photos**; **no network path and no `isNetworkAccessAllowed`** for deletion; no retry loop.
9. **Limited Photos access (Sentinel C-DEL-5).** Resolved: cleanup requires **`.authorized`**;
   `.limited` is **blocked with Settings guidance**, no custom bypass, and access is re-checked
   before T2 and before `performChanges`.
10. **Recently Deleted retention copy (Sentinel C-DEL-4).** Resolved: **no day count or retention
    guarantee**; only the approved T2, C2, and explanation strings in §3.5, §3.6, and §6.
11. **Per-asset delete from detail or search (Atlas, out of scope).** Resolved: **out of scope**
    for Phase 4; cleanup is the only origin.
12. **Interrupted batch and stale index rows (Sentinel C-DEL-6).** Resolved: a **transient
    protected, backup-excluded marker (identifiers only; no new table or column) plus
    marker-scoped launch reconciliation**; **no broad PhotoKit-missing pass**, no automatic
    deletion or resume, and unverified rows stay.
13. **Review-tab footer copy once Cleanup is reachable (Nova).** Resolved: retire the old queue
    footer line ("Nothing here deletes a screenshot. Cleanup comes later, with your review.")
    because it becomes false the moment the Cleanup row is tappable. Authoritative replacement,
    88 characters:

    `Nothing here deletes a screenshot by itself. Cleanup lets you choose, with review first.`

    Approved alternate if the single line wraps badly at AX sizes (79 characters):
    `Cleanup is where you confirm, one screenshot at a time, after reading the text.`

    The pick keeps the no-automatic-deletion promise, names where deletion is actually
    confirmed, and promises nothing beyond C-DEL-2 (text review first). It carries no day
    count, no retention guarantee (C-DEL-4), no "permanent"/"forever" wording, and no in-app
    undo (ruling 5). The adjacent privacy line ("Usefulness is scored on this iPhone. Nothing
    is uploaded.") is unchanged. Sentinel's verbatim Recently Deleted copy in §3.5, §3.6, and
    §6 is untouched; this footer is a separate, shorter line and makes no retention claim.
    Copy is authoritative here; Iris applies it in code. No screenshot of the new string
    exists yet, so it must not be described as shipped.

14. **Cleanup copy against Sentinel C4-5 (C-DEL-4).** Resolved: two paraphrases are replaced
    verbatim with the approved sentence, and the status string is approved as-is.

    - `CleanupCopy.footer` becomes, exactly: **Photos keeps deleted items in Recently
      Deleted. Open Recently Deleted in Photos to restore them.**
    - `CleanupCopy.indexUpdateFailedBody` becomes, exactly, the same sentence: **Photos keeps
      deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them.**
      The failure is still named by `indexUpdateFailedTitle` and the action still sits on the
      **Try Again** button, so the body loses no state information and adds no day count.
    - `CleanupCopy.unverified` is **approved as a whole** as the C2 result title for the
      re-fetch-unavailable state: **Photos reported the request completed. Check Recently
      Deleted in Photos to confirm.** This wording is not new — §3.6 claim tier 4 already
      specifies it — and it is a status/uncertainty string, not a Recently Deleted retention
      claim, so C-DEL-4's approved-retention set does not govern it. In the result selection
      the `requestFailed` branch is evaluated first, so a thrown `performChanges` shows
      **Photos couldn't delete these screenshots.** and this title is never displayed for a
      failed request. It carries no day count, no "permanent"/"forever" wording, no purge or
      in-app undo promise, and no per-asset success claim; it states only what PhotoKit
      reported and sends the user to Recently Deleted to confirm.

    These three strings are authoritative copy; Iris applies them in code. Sentinel's harness
    should assert the two replacement strings exactly (equality, not only forbidden-word
    scans) so a paraphrase cannot reappear. No screenshot of the replacement copy exists yet,
    so none of it is described as visually verified.

## 9. Evidence status and model disclosure

- **Scope status:** approved with conditions by Sentinel at `f844cce`
  (`reports/governance/phase4-scope-review-2026-12-13.md`); canonical C-DEL-1…7 are recorded
  verbatim in §6. This is scope approval only.
- **Implementation not started at this commit.** No Cleanup screen, text-review sheet,
  confirmation, `performChanges` call, schema change, permission change, tab change, or deletion
  test exists. There is no simulator or device screenshot of this flow.
- The current-code facts in §1 come from source inspection at `2818b4d`; they are not a runtime
  claim. The Phase 1/2/3 gates cover search, capture, review, and export only; they validate no
  claim in this document.
- No deletion has been run. No number of deleted assets, failure rate, latency, or Recently
  Deleted retention is measured here. Every layout and copy string is a design model.
- Deletion is the most destructive feature in the product. Where this spec had a choice, it
  takes the most conservative reading: review every item, no Select All, no app undo, no purge,
  no background action, and no success claim beyond what PhotoKit returns.
- Nothing here may be cited as evidence that cleanup works until an Atlas go-ahead, a separate
  code-scope review against C-DEL-1…7, Iris's implementation, and Vera's simulator/device run
  exist. A device deletion run still requires explicit user approval. Tap-dependent checks are
  human tasks on this host.

**Next owner:** Atlas for the go-ahead and for scheduling the separate code-scope review. Then
Iris for implementation under C-DEL-1…7; then Vera for D1–D8 with synthetic fixtures and
aggregate-only evidence, and Sentinel for the code-scope review before integration.
