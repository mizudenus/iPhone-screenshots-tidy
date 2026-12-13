# Phase 4 scoping — reviewed deletion of screenshot originals

Owner: Nova · Status: shipped Phase 4 flow (C-DEL-1…7 at `f844cce`, merged `1c90ee3`);
revision R1 proposed 2026-12-14 — **C-DEL-1 amendment request pending Sentinel** · Date:
2026-12-13, revised 2026-12-14
Scope: cleanup of screenshot originals only. This is a **spec**. The canonical C-DEL-1…7
text is recorded verbatim in §6 and stays in force until Sentinel rules on the change
requested in §6.8. Sentinel's scope review is APPROVED WITH CONDITIONS (scope only):
`reports/governance/phase4-scope-review-2026-12-13.md`.

Revision R1 (2026-12-14, product-owner feedback on the shipped flow): C0 stops being a
two-section list of pre-labeled candidates and becomes a Photos-style grid where **any**
indexed screenshot with reviewable content can be selected, with **Select All** and a clear
two-way choice between **Review N…** and **Keep**. Text review per item (C-DEL-2), the single
destructive alert (C-DEL-4), Recently Deleted only, the 50-cap, the marker, and the
aggregate-only evidence rule are unchanged. Sections marked **[R1]** are the proposal;
everything else describes the approved behavior.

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

R1 source inspection at `bbd727e` (main, 2026-12-14; aggregate facts only, not a runtime
claim):

- The shipped C0 read (`VaultDatabase.cleanupCandidates(limit:)`) selects indexed assets
  where `decision IS NULL` or `discard`, and only when an OCR line or a card exists; the SQL
  `ORDER BY a.created_at DESC, a.id` is already newest-first with a stable tie-break.
- Eligibility is computed by `CleanupEligibility.reasons(_:)`; the in-memory candidate limit
  is 500 (`Cleanup.candidateLimit`). Selection is capped at 50 (`Cleanup.maxSelectionCount`).
- The shipped copy lives in `CleanupCopy` (`ios/ScreenshotVault/Data/Cleanup.swift`), the
  screen in `CleanupView.swift`. The shipped C0 is a two-section list; no grid, no **Select**,
  no **Select All**, and no **Keep** button exist in the shipped screen.
- The shipped empty state still reads **Nothing to clean up.** with the two-class body, which
  R1 makes false; §3.3 replaces it.

## 2. Non-goals

- **No automatic deletion.** No deletion on scan, index, capture, card save, decision change,
  app launch, a timer, a schedule, a background task, or a "delete after capture" setting.
  The app never deletes because a score or a heuristic says so.
- **No scheduled or timed cleanup**, no "clean up now" reminder that deletes anything, and no
  notification-triggered deletion.
- **No purge and no permanent delete.** The app never empties Recently Deleted, never calls an
  expunge/permanent-delete API, and offers no "delete forever" control. Recently Deleted is the
  only safety net.
- **No "delete everything" and no uncapped bulk cleanup.** **[R1]** A **Select All** exists, but
  it fills the same 50-item cap as manual selection, never selects a screenshot marked
  **Keep**, and never starts deletion: it only checks tiles. There is no control that deletes
  without the per-item text review of §3.4. No batch limit beyond the cap stated in §3.2.
  (Superseded wording: "No select-all"; see §6.8.)
- **No cloud, sync, accounts, analytics, telemetry, crash reporting, or third-party SDK.** No
  network API is added; deletion evidence is local and aggregate-only.
- **No image copies.** The app does not copy, cache, or export the original to justify deletion.
- **No duplicate detection, similarity grouping, or automatic "junk" classification** as a
  deletion candidate. **[R1]** Eligibility is reviewable content, not a heuristic score
  (§3.2); decision labels and usefulness bands are filters and badges only and never add or
  remove a candidate.
- **No other PhotoKit changes.** No album add/remove, favorite change, metadata edit, creation
  request, resource edit, or library-wide change. The only mutation is `deleteAssets` for the
  confirmed selection.
- **No deletion from Search or from card screens.** Search stays read-only; deleting a card
  never touches a screenshot.
- **No per-asset delete outside Cleanup.** **[R1]** Library, Search, and detail screens stay
  read-only; the Photos-like freedom lives inside Cleanup, where text review is enforced.
- **No reuse of filenames as deletion context.** A cleanup tile never shows a filename, local
  identifier, or path, and no confirmation can rest on a filename alone.
- **No app-side undo stack, and no in-app "restore".** The app cannot restore; recovery belongs
  to Recently Deleted in Photos. Atlas ruled no in-app undo (§8). **[R1]** The word *restore*
  appears only inside the approved Recently Deleted sentence; the pre-confirm back-out action
  is **Keep**, never "Restore".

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
| C0 | Cleanup | Pushed screen from Review | **[R1]** Photos-style grid of screenshots, filter chips, Select mode, Select All, bottom action bar |
| T1 | Review before deleting | Sheet or pushed detail | Per-item OCR text and saved card, review acknowledgement |
| T2 | Confirmation | iOS alert | Count, Recently Deleted, cards stay, destructive confirm |
| C1 | Progress | In-place state on C0 | Count only; controls disabled |
| C2 | Result | In-place state on C0 | Deleted / stayed / already gone counts, restore explanation |

One destructive action at a time. While a batch is in progress, C0 is not dismissible into a
second cleanup flow and no other PhotoKit mutation can start from the app.

**[R1] Two-way choice.** From select mode the user always has exactly two exits: **Review N…**
(forward, into T1, then T2, then deletion) or **Keep** (back out, clear the selection, nothing
deleted, no alert, no vault write). "Restore" is not an in-app action before confirmation;
before confirmation it means Keep, deselect, or leaving the screen. After confirmation the only
recovery is Photos → Recently Deleted (§3.6).

### 3.2 Candidate classes and exclusions — [R1] reviewed, pending Sentinel

**R1 rule (proposed; the shipped rule and the canonical C-DEL-1 text remain authoritative
until Sentinel rules — see §6.8).** A screenshot is a **candidate** when it is indexed **and
has reviewable content**, meaning at least one OCR line **or** a non-empty saved card. Its
user decision (`keep`, `review`, `discard`, or none) and its usefulness score are **not**
eligibility gates; they are badges and filters inside C0.

| Class | Eligibility [R1] | How it reads in C0 |
|---|---|---|
| **Any reviewable screenshot** | Indexed and (OCR lines ≥ 1 or a non-empty saved card exists) | Selectable tile; filter chips and badges show the decision and card state |
| **No text to review** | Indexed and 0 OCR lines and no non-empty saved card | **Excluded from selection.** Visible only under the **No text to review** filter, as an unselectable tile |

Rules:

- **Text review is the gate, not the label.** C-DEL-2 is unchanged: nothing is deleted until
  the user has read that item's own text and saved card and switched **I reviewed this**.
  Broadening eligibility does not relax it; it only stops the label from hiding a screenshot
  the user can already see in Photos.
- **Keep-marked screenshots are selectable individually but never in bulk.** Tapping a
  **Kept** tile by hand can select it. **Select All** and any future bulk fill skip it. This is
  how Atlas's "Keep wins" ruling survives as a bulk-action rail (§8 ruling 4, §6.8 A-3).
- **No-content screenshots cannot be selected or deleted.** A filename-only or
  thumbnail-only basis is still prohibited (C-DEL-1, C-DEL-2). They are never a candidate,
  not even by Select All, and T1 still blocks a legacy row that reaches it (§3.4).
- **Unscored assets are ordinary candidates.** Scoring is a retrieval ranking aid, not a
  deletion gate; a card-linked asset no longer waits for a score because its card supplies the
  review content (§6.8 A-2).
- **Deduplication:** one tile per screenshot, whatever combination of OCR text, card, and
  decision it has. Badges, not sections, carry the reason.
- **Assets that vanish after the grid loads** are not silently dropped; they are classified at
  execution time (§4).
- **Cap: 50, unchanged** (Atlas ruling, §8 ruling 2). It is enforced at selection and again
  before execution, is visible in the bar, and is never a hidden limit. If the grid holds more
  than 50 selectable screenshots, **Select All** fills the cap and says so (§3.3). A different
  cap is not adopted here; §8 ruling 16 records the proposal and leaves the decision with
  Atlas.
- **Ordering: newest first**, by screenshot creation date descending, tie-broken by the stable
  local identifier. This is the shipped query order (`created_at DESC, id`) and matches Photos.
  Usefulness, decision, and card state never reorder the grid; they only filter it.

### 3.3 C0 — Cleanup grid (Photos-like) — [R1]

C0 opens on a **grid**, not a sectioned list. Copy and controls are exact; Iris applies them
in code and adds the identifiers in §3.7.

Chrome, browse mode:

- Navigation title: **Cleanup**.
- Header: **Reviewed deletion only. Nothing is removed automatically.** (unchanged).
- Count caption: **N ready to review · M saved cards** (counts only, updated live).
- Filter row, horizontally scrolling chips, single-select, default **All**: **All** ·
  **Not useful** · **In a card** · **No text to review**. A chip filters a view; it never
  changes eligibility and never deletes.
- Grid: square tiles, 3 columns, newest first, lazy thumbnail fetch from PhotoKit, 8 pt
  spacing, rounded corners. A tile shows the thumbnail only, plus a small **Card** badge when
  a non-empty saved card exists and a small **Kept** badge when the decision is `keep`.
  No OCR text, date, filename, score, or identifier on the tile.
- Toolbar trailing: **Select**.
- In browse mode, tapping a tile enters select mode, checks that tile, and opens T1 for it, so
  the first tap always lands on the text the user must read before deleting (§3.4).
- Footer: **Nothing is deleted until you confirm.** then, in its own line, the approved
  sentence **Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos
  to restore them.** (C-DEL-4, unchanged; no day count).
- A caption appears under the count when the library contains no-content screenshots:
  **N have no text to review.** (count only). It is informational; the **No text to review**
  chip is the way to see them.

Select mode (entered by **Select** or by tapping a tile):

- Navigation title becomes **N Selected** (Photos convention).
- Every reviewable tile shows a 44 pt checkmark overlay, unselected by default; a
  no-content tile never shows one. Tapping a tile toggles it. Tapping a checkmark toggles it.
- Bottom action bar (safe-area, Photos-like, three slots):
  - leading **Keep** — clears the selection, leaves select mode, performs 0 PhotoKit calls
    and 0 vault writes. No alert is shown, because nothing was deleted. Already-recorded
    **I reviewed this** toggles clear with the selection (C-DEL-2).
  - middle **Select All** / **Deselect All** — semantics below.
  - trailing **Review N…** — enabled only when N ≥ 1; opens T1 for the selection (§3.4).
- Toolbar trailing **Done** — the same back-out as **Keep** (leave select mode, clear the
  selection, nothing deleted). Two affordances, one guarantee; both are allowed, and the spec
  requires both to be free of PhotoKit and vault side effects.
- The 51st checkmark is refused and the shipped notice **You can review up to 50 screenshots
  at a time.** is shown once per attempt.

**Select All semantics (exact):**

1. Select All fills the selection with reviewable, **non-Kept** tiles in current display order
   (newest first, filtered view applied) until the total reaches **50**.
2. If the filtered view has **more than 50** reviewable non-Kept tiles, the first 50 newest are
   selected, the rest stay unselected, and the notice **You can review up to 50 screenshots at
   a time.** is shown once. The button stays **Select All**.
3. If the filtered view has **50 or fewer** reviewable non-Kept tiles, all of them are selected
   and the button becomes **Deselect All**, which clears the whole selection.
4. If Kept tiles were skipped, the notice **Kept screenshots aren't selected in bulk. Tap one
   to review it.** is shown once, in addition to the cap notice when both apply.
5. Select All is **disabled** under the **No text to review** filter and when the filtered view
   holds no reviewable non-Kept tile.
6. Select All checks tiles only. It never opens T1, never opens T2, never calls PhotoKit, and
   never writes the marker.

**Filters** (view only; the count caption and Select All follow the active filter):

| Chip | Shows | Selection |
|---|---|---|
| **All** (default) | Every reviewable screenshot, plus Kept ones | All selectable |
| **Not useful** | Reviewable screenshots whose decision is `discard` | Selectable |
| **In a card** | Reviewable screenshots with at least one non-empty saved card | Selectable |
| **No text to review** | Indexed screenshots with no OCR line and no non-empty card | **Never selectable** |

Under **No text to review**, the grid replaces the normal tile overlay with the badge **No
text to review** and the caption **These have no text, so they can't be deleted here.** No
checkmark renders, Select All is disabled, and **Review N…** stays at 0.

**States** (the header stays visible in every in-screen state; the filter row stays visible and
enabled for the empty and filtered-empty states, is disabled while loading or scanning, and is
hidden with the grid for the access and interrupted blocks; each row below states its own
chrome):

| State | When | Content |
|---|---|---|
| C0-empty | No indexed screenshots at all | **No screenshots yet.** Body: **Index your screenshots on the Scan tab. Nothing is deleted automatically.** Filters and Select hidden; no action deletes anything |
| C0-empty-filter | The active filter matches nothing | **No screenshots here.** Body: **Nothing matches this filter. Nothing was deleted.** **All** chip remains reachable |
| C0-empty-nocontent | Indexed screenshots exist but none is reviewable | **Nothing to review.** Body: **Your screenshots have no text to review, so none can be deleted here.** **No text to review** chip stays enabled |
| C0-loading | First page or count in progress | `ProgressView` + **Checking what's ready…**; no skeleton; Select and Select All disabled |
| C0-failed | Vault read error, including a failed next page | **Cleanup is unavailable.** Body: **The on-device vault couldn't be read. Nothing was deleted.** **Try Again**. A failed next page keeps the loaded tiles and shows the same failure line under the grid with **Try Again**; it never renders as an empty grid |
| C0-blocked-scan | Scan or index running | **Finish scanning first.** Body: **Cleanup needs an up-to-date index. Nothing was deleted.** Grid, filters, Select, and Select All disabled |
| C0-blocked-access | Photos access is off, limited, denied, or not determined | **Photos access is off or limited.** Body: **Cleanup needs full access to compare the library. Nothing was deleted.** Action opens Settings guidance; no custom bypass and no limited-library picker (C-DEL-5). Grid and toolbar hidden |
| C0-blocked-interrupted | A C-DEL-6 marker is present and unreconciled | **Finish the interrupted cleanup first.** Body: **An earlier cleanup was interrupted. Nothing was deleted automatically.** **Try Again** runs marker-scoped reconciliation only. Grid, filters, Select, and Select All hidden; no new batch can start |

Empty, filter-empty, no-content, and failed are four different messages. A failed read never
renders as an empty grid, and a filtered-out grid never reads as "nothing to clean up".

**Paging.** The grid loads a first page of at most 200 tiles plus two counts (reviewable and
saved-card), then pages on scroll with keyset pagination on `(created_at, id)`; the total is
computed by SQL, not by loading every row. T1 review works only on selected tiles, all of which
are already loaded. The ratified C0 budget still applies to the **first page plus counts** on
the synthetic 14,979-row vault: p95 ≤ 500 ms, p50 ≤ 250 ms (Vera's gate, §9). If that fails,
reduce the page size, not the budget.

**No filters beyond the four.** No sort control, no search field inside Cleanup, no date
picker, no album scope, no smart grouping. Search stays read-only (C-DEL-1).

### 3.4 T1 — Text review before deleting

Text review is mandatory for **every** selected item. [R1] Eligibility no longer depends on how
the screenshot was labeled, so the review is what makes an arbitrary screenshot safe to delete:
it is the only place the user sees that item's own content. The per-item rules below are
unchanged from the approved text; only item 1 gains the decision badge.

T1 contents, per item:

1. Date and band/decision label. **[R1]** The label is a badge: **Not useful**, **Kept**, or
   **Not labeled**; a **Card** badge when a non-empty saved card exists. When the badge is
   **Kept**, one extra status line appears: **You marked this Keep. Deleting it removes it
   anyway.** It is informative only; the **I reviewed this** toggle is still required.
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
**Cancel** action leaves everything untouched and returns to the C0 grid with the selection and
any **I reviewed this** toggles still in place for this session (they are in-memory only).

[R1] **Keep/back-out inside T1.** **Keep in Photos** removes that item from the batch and
returns to the grid with the tile unchecked. **Cancel** closes T1 without deleting and keeps
the other selections. Neither action calls PhotoKit or writes the vault, and neither is a
"restore".

The user cannot reach T2 from an item whose review contains neither OCR text nor a saved card;
such an asset is excluded in §3.2, and any legacy row that reaches T1 shows the block copy
**This screenshot has no text and no saved card, so there is nothing to review. It can't be
deleted here.**

### 3.5 T2 — Confirmation

[R1] **Unchanged.** The grid and Select All change what can be selected, never how the batch is
confirmed: still exactly one alert, the same count, the same two bodies, the same destructive
and cancel actions, and the same approved Recently Deleted copy.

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
reports what the app can actually verify. [R1] **Unchanged**, including the copy table, the
claim tiers, and the rule that recovery after confirmation happens only in Photos → Recently
Deleted. The grid returns with the deleted tiles removed only after the index update evidence
of §4; **Keep** and **Cancel** before confirmation are the only in-app back-out that exists, and
they never delete.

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

[R1] grid rules replace the old row/VoiceOver wording; T1/T2 rules are unchanged.

- VoiceOver C0 tile, browse mode: "{date}. {Not labeled | Not useful | Kept}. {Saved card.}
  Double-tap to review." Never a filename, identifier, score, or snippet.
- VoiceOver C0 tile, select mode: "{date}. {Not labeled | Not useful | Kept}. {Saved card.}.
  {Checked | Not checked}. Double-tap to toggle." A no-content tile announces
  "No text to review. Not available."
- VoiceOver bottom bar: **Keep** announces "Keep, button. Clears the selection. Nothing is
  deleted." **Select All** announces the cap result after the action ("50 selected. You can
  review up to 50 screenshots at a time."), and **Review N…** announces its disabled state and
  repeats the count.
- T1 acknowledges state: "I reviewed this, button, not selected/selected." The delete button
  announces its disabled state and repeats the count. A **Kept** item announces its status line.
- T2 focus: the destructive confirm repeats the count; the cancel action remains available.
  VoiceOver must announce **Recently Deleted** in the body.
- Dynamic Type: grid stays 3 columns to AX2 and drops to 2 columns at AX3 and above; the bottom
  bar stacks full-width so **Keep**, **Select All**, and **Review N…** never truncate; chips
  scroll; T1 text scrolls; the confirmation body never truncates the count or the Recently
  Deleted sentence.
- Color is never the only signal for selection, filter state, review state, or destructive role.
- The thumbnail is skipped by VoiceOver; the text in T1 is the review content.

Identifiers for QA (existing ones are kept; [R1] adds the grid set):

| Identifier | Element |
|---|---|
| `cleanup.screen` | C0 container |
| `cleanup.list` | grid container (reused) |
| `cleanup.grid.tile` | [R1] each screenshot tile |
| `cleanup.grid.tile.select` | [R1] 44 pt checkmark overlay |
| `cleanup.grid.tile.nocontent` | [R1] unselectable no-content tile |
| `cleanup.filter.all` / `.notuseful` / `.incard` / `.nocontent` | [R1] filter chips |
| `cleanup.toolbar.select` / `cleanup.toolbar.done` | [R1] **Select** / **Done** |
| `cleanup.bottombar` | [R1] bottom action bar |
| `cleanup.bottombar.keep` | [R1] **Keep** |
| `cleanup.bottombar.selectAll` | [R1] **Select All** / **Deselect All** |
| `cleanup.bottombar.review` | **Review N…** (renamed from `cleanup.footer.review`) |
| `cleanup.selectionCount` | live **N selected** (kept) |
| `cleanup.counts` | count caption (kept) |
| `cleanup.notice` | [R1] transient notice (cap / skipped-Kept); reused, not new |
| `cleanup.state.empty` / `cleanup.state.emptyFilter` / `cleanup.state.emptyNoContent` | states |
| `cleanup.state.error` / `cleanup.state.blocked` | states (kept) |
| `cleanup.retry` | **Try Again** (kept) |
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

`cleanup.section.discard` and `cleanup.section.cards` are retired with the two-section list;
`cleanup.row` / `cleanup.row.select` are replaced by the `cleanup.grid.tile*` family. Iris keeps
the old identifiers only if a shipped harness still asserts them, and notes the retirement in
the harness changelog.

### 3.8 Wireframes — MODEL, not shipped

These are layout models, not screenshots, and describe no verified behavior. [R1] replaces the
list model with a grid model; the T1/T2 models below are unchanged.

```
Cleanup                                   [ Select ]
Reviewed deletion only. Nothing is removed automatically.
124 ready to review · 37 saved cards
[ All ]  Not useful   In a card   No text to review
9 have no text to review.

┌────┐ ┌────┐ ┌────┐
│    │ │Card│ │    │
└────┘ └────┘ └────┘
┌────┐ ┌────┐ ┌────┐
│Keep│ │    │ │Card│
└────┘ └────┘ └────┘
…
Nothing is deleted until you confirm.
Photos keeps deleted items in Recently Deleted.
Open Recently Deleted in Photos to restore them.
```

```
3 Selected                                [ Done ]
┌────┐ ┌────┐ ┌────┐
│  ✓ │ │    │ │  ✓ │
└────┘ └────┘ └────┘
┌────┐ ┌────┐ ┌────┐
│  ✓ │ │    │ │    │
└────┘ └────┘ └────┘
[ Keep ]        [ Select All ]        [ Review 3… ]
```

```
Review 3 before deleting                    [Cancel]
┌──────┐  3 Dec 2026 · Not labeled
│thumb │  Recognized text
└──────┘  "…full OCR lines, scrollable…"
          Saved card: Receipt or order
          "…card body and fields…"
          What stays: Saved cards: 1. Their text stays.
          [ Keep in Photos ]        [ I reviewed this ]
                                   [ Delete 3 screenshots… ]
```

```
Delete 3 screenshots?
They'll move to Recently Deleted in Photos.
You can restore them there for a limited time.
Cards and their text stay in this app. Thumbnails may disappear.
                 [ Cancel ]   [ Delete 3 Screenshots ]
```

## 4. Safety and failure behavior

| Condition | Behavior | Copy constraint |
|---|---|---|
| No selection | **Review N…** disabled in the bottom bar; no T2, no `performChanges` | Count 0 never opens a confirm |
| [R1] **Keep**, **Done**, or leaving select mode | Clears the selection, performs 0 PhotoKit calls and 0 vault writes, shows no alert | Back-out is silent because nothing happened; no "restore" label |
| [R1] Select All fill limited by the cap | Selects the newest 50 selectable, non-Kept tiles only; shows the cap notice once; never enters T1/T2 | Never deletes; never exceeds 50 |
| [R1] Kept screenshot | Selectable by an explicit tile tap only; never selected by Select All; T1 shows the **Kept** status line and still requires the ack | Bulk actions never sweep a Kept item (Keep wins, §6.8 A-3) |
| [R1] No-content screenshot | Never selectable; shown unselectable only under the **No text to review** filter; excluded from Select All; T1 blocks if a legacy row reaches it | **These have no text, so they can't be deleted here.** |
| Empty card or no reviewable content | Excluded from selection in C0; blocked in T1 if reached | No filename-only path |
| Photos access denied, restricted, limited, or not determined | Block before T2; cleanup requires `.authorized`. `.limited` is blocked with Settings guidance and no custom limited-library picker. Not determined may use the existing authorization request, never a custom prompt | **Photos access is off or limited. Nothing was deleted.** No bypass (C-DEL-5) |
| Access revoked between T1 and confirm | Re-check before T2 and again before `performChanges`; abort with no mutation | **Photos access changed. Nothing was deleted.** |
| Access revoked during `performChanges` | Treat as an error; re-fetch; report counts or the unverified-request copy | Never claim success |
| Scan or index running | C0 blocked; if a scan starts while C0 is open, disable delete and explain | **Finish scanning first.** |
| Batch already running | Re-entry disabled; one `performChanges` at a time | No queue, no background |
| Asset vanished before execution | Fetch identifiers immediately before the change; missing ones are counted **already gone**, not deleted | Do not call delete on nil |
| [R1] Grid page read fails | Keep the loaded tiles; show the failure line and **Try Again** under the grid; never render an empty grid or reset the selection silently | Same failure body as C0-failed |
| [R1] Grid changes while selected | Tiles whose content or eligibility changed are unchecked and their ack cleared; the batch is rebuilt before T2; the shipped notice **This list changed. Review the screenshots again.** is shown | No stale selection, no stale count |
| [R1] Interrupted marker present | C0 renders the blocked-interrupted state instead of the grid; only marker-scoped reconciliation may run; no new batch, no Select All | Unchanged C-DEL-6 behavior |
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
- **[R1] The broadened candidate read needs no schema change.** Eligibility is still computed
  from `asset.state = 'indexed'`, the existence of `ocr_line` rows, and the decoded content of
  `card` rows; decision and score become filters and badges, not `WHERE` gates. The read must be
  paged (first page ≤ 200 tiles) with keyset pagination on `(created_at, id)` plus two SQL
  counts, because the eligible set is now the whole indexed library rather than a small class.
  No new table, column, index-only migration, or gate key is approved by this revision; if Iris
  proposes an index to hold the ratified first-page budget, it is a schema change and needs
  Sentinel review before merge.

Needs Iris confirmation (implementation detail, not open policy):

1. The FTS delete helper and the per-asset transaction boundary: `asset` plus its cascaded
   `ocr_line`, `asset_entity`, and `asset_decision`, plus `search_fts` and `search_trigram`, in
   one transaction per asset.
2. How `updateCardSourceApp` presents a missing asset without surfacing the identifier
   (C-CARD-3).
3. The marker's concrete location in the existing protected, backup-excluded store, its
   write-failure path (no PhotoKit call when the write fails), and the launch reconciliation
   scope (only the marker's identifiers; idempotent; no broad PhotoKit-missing pass).
4. **[R1]** The paging shape: page size, keyset cursor, the two count queries, and the
   filter predicates for **All**, **Not useful**, **In a card**, and **No text to review**,
   with the measured first-page latency reported against the ratified budget (§3.3).
5. **[R1]** How a content change while selected is detected cheaply (the shipped
   `listChangedNotice` path already exists) without re-reading the whole library.

## 6. Privacy and governance

New code surface, not a new permission: the app already declares Photos `.readWrite`; Phase 4
adds `PHPhotoLibrary.performChanges` with `PHAssetChangeRequest.deleteAssets` for the confirmed
selection only. It introduces **no add-usage string, no new entitlement, no background mode, no
network API, no analytics, and no third-party SDK**. No image bytes are copied, cached, or
exported; the review thumbnail is the existing on-demand PhotoKit fetch, not a stored copy. The
only new PhotoKit mutation is the confirmed delete.

**Canonical text — Sentinel, `reports/governance/phase4-scope-review-2026-12-13.md`.** These
seven conditions replace the earlier title-only placeholders and may not be weakened by
implementation. The §3.2/§3.3 [R1] revision is a **request to amend C-DEL-1's candidate
classes and its "no Select All" clause**; it is recorded in §6.8 and is **not in force**.
Until Sentinel rules, the canonical text below is authoritative and the shipped two-class
flow is the only approved behavior.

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

### 6.8 Amendment request — C-DEL-1 candidate classes and Select All (PENDING Sentinel)

Status: **requested 2026-12-14, not ruled.** The canonical C-DEL-1 text above is unedited and
remains the binding rule. This section states exactly what R1 asks to change, why, and what it
does not touch, so Sentinel can rule on a closed list.

Why: product-owner feedback on the shipped flow says Cleanup should behave like Photos' delete —
any screenshot can be chosen — not only screenshots the user already labeled or captured. The
safety property was never the label; it is the mandatory per-item text review (C-DEL-2) plus the
single destructive confirm (C-DEL-4). The label gate hid screenshots the user can already see and
delete in Photos, which made Cleanup feel narrower than the OS and left no way to remove an
ordinary screenshot through this app.

Requested changes, all inside C-DEL-1:

- **A-1 (candidate classes).** Replace classes (A) and (B) with one rule: **indexed and
  reviewable** (≥ 1 OCR line or a non-empty saved card). Decision label and score are not
  gates. Zero-content screenshots stay excluded and unselectable; they are surfaced with a
  count and a **No text to review** filter so they are never silently missing.
- **A-2 (unscored and card-linked-unscored).** The unscored-only exclusion and the
  "held until scoring" hold are retired: scoring is a retrieval ranking aid, and a saved card
  already supplies the review content. No scored asset gains eligibility it lacked; unscored
  assets stop being artificially ineligible.
- **A-3 (Keep).** Keep-marked screenshots become individually selectable but are **never**
  selected by Select All or any bulk fill, and T1 shows the **Kept** status line. This keeps
  Atlas's "Keep wins over card linkage" ruling as a bulk-action rail rather than a label gate.
  If Sentinel prefers, the stricter alternative — Kept stays entirely excluded — is a one-line
  change and does not affect any other clause; Nova's recommendation is A-3 as written,
  because the user's ask is Photos parity and the per-item review is unchanged.
- **A-4 (Select All).** Replace "no Select All" with the bounded **Select All** of §3.3: it
  checks at most 50 tiles, fills in display order, skips Kept tiles, is disabled under the
  no-content filter, shows the existing cap notice, and never opens T1, T2, PhotoKit, or the
  marker. The 50-cap itself is unchanged (Atlas ruling) and still enforced at selection and
  before execution.
- **A-5 (ordering).** No canonical clause changes; newest-first with a stable tie-break is the
  shipped order and stays.

Explicitly unchanged by this request: text review per item (C-DEL-2), the one alert and its
exact copy (C-DEL-4), Recently Deleted only with no purge/undo/restore (C-DEL-4), the marker and
reconciliation (C-DEL-6), row removal (C-DEL-7), aggregate-only evidence and the 20-key gate
(C-DEL-3), `.authorized`-only access and no new permission/entitlement/background/network
(C-DEL-5), one `performChanges` per batch, and no automatic/scheduled deletion.

If Sentinel rejects any item, R1 degrades by that item alone: A-4 off restores manual-only
selection; A-3 off restores the Kept exclusion; A-1 off restores the two-class gate. No other
section depends on the outcome.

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
| **D1** | Candidate gating and cap | Indexed synthetic assets across keep/review/discard/undecided, with and without cards; one empty card; one no-text/no-card asset; one card-linked but unscored asset; one unscored OCR-only asset | **[R1]** C0 shows a newest-first grid; every indexed asset with OCR text or a non-empty card is selectable regardless of decision or score; the no-content asset has no checkmark and appears only under **No text to review**; the empty-card asset is selectable only via its OCR text; the 51st selection is refused with the cap notice; the count is live | Simulator |
| **D2** | Mandatory text review | Select 2 candidates, one card-linked, one OCR-only | Delete is disabled until both **I reviewed this** toggles are on; T1 shows full OCR and/or card content; no filename or identifier appears; deselecting clears the ack; a no-content legacy item is blocked | Simulator |
| **D3** | Confirmation and cancel | Select N, review all, tap delete, then Cancel | Exactly one alert with the count, Recently Deleted, and cards-stay copy; cancel performs 0 `performChanges`, 0 vault writes, and leaves the grid, counts, and Photos unchanged | Simulator (cancel half is tap-dependent → NOT INSPECTABLE by bot) |
| **D4** | Deletion lands in Recently Deleted | N synthetic assets in the simulator Photos library (or device if the runtime has no Recently Deleted) | After confirm, the N are gone from the Photos library, present in Recently Deleted, gone from Library/Search/Review counts, and their cards still open and export; counts match | Simulator or device; human tap; NOT INSPECTABLE by bot |
| **D5** | Failed-asset reporting | Revoke Photos access before confirm; one iCloud-only asset offline; one asset deleted elsewhere first; a DEBUG failure injection only if separately approved (NOT pre-approved by the scope review; it must add no gate key, stay out of Release, and log no identifiers) | Each condition yields a fixed message and exact counts; no silent skip; nothing is counted deleted without PhotoKit evidence; no filename or raw error string | Device-only for real conditions; simulator with an approved DEBUG injection |
| **D6** | Zero selection / empty card cannot delete | 0 selected; empty-card asset; DEBUG invocation with 0 | Delete is disabled; no alert opens; no `performChanges`; empty card is excluded and cannot be forced | Simulator |
| **D7** | Airplane-mode identity and no network | Device in airplane mode; local synthetic assets; one iCloud-only asset | No network API is called; local-asset deletion produces the same copy and result as online; an iCloud-only failure is reported and stays in Photos; no network error string or retry loop | Device-only; NOT INSPECTABLE by bot |
| **D8** | Evidence hygiene and static audit | Gate JSON, logs, report, screenshots; repository scan | No filename, OCR text, card content, asset/PhotoKit identifier, path, or exported thumbnail file in evidence; UI screenshots use synthetic fixtures; exactly one `performChanges` call site, `deleteAssets` only; no expunge/purge, no other PhotoKit mutation, no `URLSession`/socket/analytics | Simulator + static scan |
| **D9** | Select All and cap semantics | Synthetic vault with more than 50 selectable screenshots plus Kept and no-content tiles; repeat with 7 selectable | With more than 50 available, Select All checks exactly the 50 newest selectable non-Kept tiles, shows the cap notice once, and stops; with 7 it checks all 7 and the button becomes **Deselect All**; Kept tiles are never bulk-checked and the skipped-Kept notice appears once; Select All is disabled under **No text to review**; Select All performs 0 PhotoKit calls and 0 vault writes; the 51st manual check is refused | Simulator (checkmark and notice assertions are tap-dependent → NOT INSPECTABLE by bot unless the state is readable from the accessibility tree) |
| **D10** | Grid paging, ordering, and first-page budget | Synthetic 14,979-row vault; scroll the grid; compare order against creation dates; measure the first page plus counts | Tiles are newest first with a stable tie-break under **All** and each filter; the first page renders at most 200 tiles; counts are correct; scrolling pages without duplicating or skipping a tile; the first page plus counts meets p95 ≤ 500 ms and p50 ≤ 250 ms on the realistic profile; a forced page-read failure shows the failure line with the loaded tiles intact and never an empty grid | Simulator benchmark + static review |
| **D11** | Keep/back-out leaves no trace | Select 3, ack 2, tap **Keep**; repeat with **Done** and with T1 **Cancel** | Selection and acks clear (T1 **Cancel** keeps them for the session) exactly as specified; 0 `performChanges`, 0 vault writes, 0 marker writes, no alert, no Photos change; no control is labeled "Restore" | Simulator (tap-dependent → NOT INSPECTABLE by bot) |
| **D12** | Zero-content disclosure and states | Vault with no-content screenshots; empty vault; a filter with no matches; `.limited` access; an unreconciled marker | The no-content caption shows the correct count; the no-content filter renders unselectable tiles with the badge and caption; empty, filter-empty, no-content-only, failed, blocked-scan, blocked-access, and blocked-interrupted render their distinct copy with the grid or toolbar hidden as specified; no state ever reads as "nothing to clean up" for a failed read | Simulator + static review |

If a host cannot perform a tap-dependent check, record **NOT INSPECTABLE** with the reason; do
not substitute a code inspection for a runtime pass.

## 8. Rulings — resolved and [R1] proposed

The draft's open questions are resolved below. Each answer is a ruling, not a proposal, except
where marked **[R1] proposed**: those need Sentinel (governance) or Atlas (cap) and are
**not in force** yet. R1 proposes them so the implementation brief has a closed list.

1. **Entry placement (Atlas).** Resolved: **Cleanup** action in the Review footer; no fifth tab,
   and the DEBUG `-initial-tab` contract is untouched.
2. **Batch cap (Atlas).** Resolved: **50**, matching export, enforced at selection and again
   before execution; the cap is visible and never a hidden limit.
3. **"Not useful" with no text and no card; card-linked unscored (Atlas, C-DEL-1).** Resolved:
   excluded, because there is nothing to review; a card-linked asset **without a score is held
   until scoring**, and class B in §3.2 now requires a score. **[R1] supersedes the scoring
   half**: the unscored hold is retired by §6.8 A-2 (ruling 15), pending Sentinel. The
   no-content exclusion stands.
4. **Card-linked asset that also has a Keep decision (Atlas).** Resolved: **Keep wins**;
   excluded until the user changes the label. **[R1] keeps the ruling as a bulk rail, not a
   label gate**: a Kept screenshot is individually selectable and is never bulk-selected
   (§6.8 A-3, ruling 19), pending Sentinel.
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

15. **[R1] proposed (Sentinel, C-DEL-1 A-1).** C0 is a Photos-style grid of **all indexed,
    reviewable** screenshots, not a two-section list of pre-labeled candidates. Any screenshot
    whose own text or saved card can be read is selectable; the decision label and the score
    are filters and badges only. Zero-content screenshots stay unselectable and are surfaced
    with a count and a **No text to review** filter. Rationale: the product owner asked for
    Photos parity, and the safety property is the mandatory per-item review (C-DEL-2), not the
    label. The two-section chrome is retired.

16. **[R1] proposed (Atlas).** The cap stays **50** and **Select All** fills it rather than
    replacing it: Select All checks the newest 50 selectable non-Kept tiles in the active
    filter, shows the shipped cap notice once, and changes nothing else. Atlas's alternatives,
    both rejected by Nova for this release: keep 50 but hide Select All (the owner explicitly
    asked for it), or raise the cap to 200 (weakens the blast radius for no measured benefit;
    export's 50 stays the house number). If Atlas raises the cap, only the number and the
    notice change; the fill order, the Kept skip, and the refusal of the next check stay.

17. **[R1] proposed (Sentinel, C-DEL-1 A-4).** **Select All** checks tiles only. It never opens
    T1, never opens T2, never calls PhotoKit, and never writes the marker. It is disabled under
    the **No text to review** filter and whenever the filter holds no selectable non-Kept tile.
    It flips to **Deselect All** only when every selectable non-Kept tile in the filter is
    already checked.

18. **[R1] (Nova, UX; no governance clause).** The pre-confirm back-out is **Keep** (plus
    **Done** and the tile checkmark), and it always performs 0 PhotoKit calls and 0 vault
    writes with no alert. The word *restore* never labels an in-app action before confirmation
    and appears only inside the approved Recently Deleted sentence. After confirmation there is
    no in-app recovery: the only path is Photos → Recently Deleted (ruling 5, C-DEL-4). A
    no-content or filtered-out screenshot is never deletable "anyway".

19. **[R1] proposed (Atlas + Sentinel, C-DEL-1 A-3).** A screenshot marked **Keep** is
    selectable by an explicit tile tap and shows the **Kept** line in T1, but is **never**
    selected by Select All or any bulk fill. Atlas's "Keep wins over card linkage" ruling is
    preserved as a bulk-action rail instead of a label gate. Stricter fallback, if Sentinel
    prefers: Kept stays entirely excluded; nothing else in R1 changes.

20. **[R1] (Nova, UX).** Order is newest first by creation date with a stable local-identifier
    tie-break, under every filter. No sort control, no search field, no date picker, no album
    scope, and no smart grouping inside C0. Filters are exactly **All**, **Not useful**, **In a
    card**, **No text to review**; they change the view and the Select All result, never
    eligibility.

21. **[R1] (Nova, UX).** C0 pages: a first page of at most 200 tiles plus two counts, then
    keyset pages on scroll. A failed page keeps the loaded tiles and shows the failure line; it
    never renders an empty grid or drops the selection silently. Vera's ratified first-page
    budget (§9) is not loosened for the larger eligible set; the page size absorbs the cost.

## 9. Approval status, evidence, and model disclosure

**Approval status**

| Item | State | Authority |
|---|---|---|
| Phase 4 scope, C-DEL-1…7 | **APPROVED WITH CONDITIONS** at `f844cce`; recorded verbatim in §6 | Sentinel |
| Phase 4 code, C4-1…C4-10 | **APPROVED**, merged `1c90ee3`; harness 895/895 at `6ecdaff` | Sentinel |
| Shipped C0 (two-class list) | Implemented and gated; **this revision changes its model** | Iris / Vera |
| R1 §3.2 candidate rule (C-DEL-1 A-1/A-2) | **PENDING Sentinel** — §6.8 | Sentinel |
| R1 Keep rail (A-3), Select All (A-4) | **PENDING Sentinel + Atlas** — rulings 16, 19 | Sentinel / Atlas |
| R1 grid chrome, copy, states, identifiers | Nova ruling, not a governance change; copy is authoritative for Iris once A-1/A-4 are ruled | Nova |
| Cap value (50) | Unchanged Atlas ruling; the fill semantics are pending ruling 16 | Atlas |

**Evidence**

- No R1 UI exists. Nothing in this revision is shipped, visually verified, or measured: no
  grid, **Select** mode, **Select All**, **Keep** bar, filter chip, no-content filter, or paged
  read exists in the code at `bbd727e`. Every layout in §3.8 is a model.
- The shipped two-class Cleanup flow and its gate evidence (aggregate only) remain the truth
  for the current build; this revision does not re-open that evidence.
- R1 has no latency evidence. The eligible set grows from a small class to the whole indexed
  library, so the first page plus counts must be measured against Vera's ratified budget —
  p95 ≤ 500 ms, p50 ≤ 250 ms on the synthetic 14,979-row vault (realistic profile; dense is
  diagnostic). Treat the existing number as **not transferable** to R1 until re-measured.
- Tap-dependent checks (D4, D7, D9, D11, and every checkmark/notice assertion) are **NOT
  INSPECTABLE** by bots on this host; they need a human-run simulator or device pass. Do not
  report them as passes.
- No PhotoKit deletion has been run. Any device deletion still needs explicit user approval on a
  synthetic library (C-DEL-5/C-DEL-6 evidence rules), independent of this revision.

**Model disclosure.** Deletion is the most destructive feature in the product. The original
spec took the most conservative reading everywhere; R1 keeps every one of those rails that
still protects a screenshot — per-item text review, one alert, Recently Deleted only, no purge,
no in-app undo, no background or automatic action, aggregate-only evidence, one
`performChanges` per batch — and moves the gate from "the user already labeled it" to "the user
has read its text". The 50-cap, the Kept bulk skip, and the mandatory ack are what keep a
Photos-like grid from becoming a mass-delete surface.

**Next owner:** Sentinel for the §6.8 ruling (A-1/A-2/A-3/A-4) and Atlas for ruling 16 (cap
value); then Iris for the grid under the ruled clauses; then Vera for D1–D12 with synthetic
fixtures and aggregate-only evidence. No production code, schema change, or new gate key may
land from this revision before those two rulings.
