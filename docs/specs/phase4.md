# Phase 4 scoping — reviewed deletion of screenshot originals

Owner: Nova · Status: shipped Phase 4 flow (C-DEL-1…7 at `f844cce`, merged `1c90ee3`);
revision R1 **ruled** 2026-12-14 — C-DEL-1 amended; A-1…A-5 approved subject to R1-1…R1-9;
revision R2 **spec only** 2026-12-14 — Review tag groups, cleanup as a selection action;
per-item acknowledgement **removed** by product-owner ruling 2026-12-14 (§3.4, C-DEL-2) ·
Date: 2026-12-13, revised 2026-12-14
Scope: cleanup of screenshot originals only. This is a **spec**. The canonical C-DEL-1…7
text is recorded in §6; C-DEL-1 is amended verbatim by Sentinel's R1 ruling at `18c8af7`, and
C-DEL-2's acknowledgement sentence is amended by the 2026-12-14 product-owner ruling; C-DEL-3…7
are unchanged. Sentinel's scope reviews: APPROVED WITH CONDITIONS
(`reports/governance/phase4-scope-review-2026-12-13.md` and
`reports/governance/phase4-r1-scope-review-2026-12-14.md`).

Revision R1 (2026-12-14, product-owner feedback on the shipped flow): C0 stops being a
two-section list of pre-labeled candidates and becomes a Photos-style grid where **any**
indexed screenshot with reviewable content can be selected, with **Select All** and a clear
two-way choice between **Review N…** and **Keep**. Text review per item (C-DEL-2), the single
destructive alert (C-DEL-4), Recently Deleted only, the 50-cap, the marker, and the
aggregate-only evidence rule are unchanged. Sections marked **[R1]** are ruled;
everything else describes the approved behavior.

Revision R2 (2026-12-14, product-owner feedback recorded as F6.12–F6.15 in
`docs/plan/REQUIREMENTS.md`): the Review tab is the cleanup surface. A screenshot's **tag** is
its review decision — **Keep**, **Needs a look**, **Not useful** — plus **Unreviewed**, and the
tags become grouping chips at the top of Review. Multi-select and **Select All** work inside
every chip. The footer/bottom **Cleanup** entry is gone: cleanup is now an **action on the
current selection** in the select-mode bar. C-DEL-1…7 are **unchanged**, the 50-cap is
unchanged, there is still no fifth tab, and the destructive path (T1 text review → one T2
alert → one `performChanges` → Recently Deleted) is untouched. R2 changes chrome, grouping,
and copy only. Sections marked **[R2]** are this revision; its exact strings are listed in
§8 ruling 23 and must be used verbatim.

Revision UX (2026-12-15, product-owner direction; Atlas amended the docs while Nova is
dormant — Nova copy review is pending final sign-off): the shell is **three tabs — Library
(0) · Review (1) · Cards (2)**; Search lives inside Library and Scan is a sheet opened from
the Library status pill. In Review select mode the bar is **Keep · Export N… · Review N…**
and Select All/Deselect All live in the Review toolbar. Cleanup's own action bar is
unchanged. The C0-empty body copy is updated to **Index your screenshots in the Library
first. Nothing is deleted automatically.** (row C0-empty below). No deletion behavior,
C-DEL-1…7, cap, marker, schema, permission, network, or gate key changes.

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

**[R2] Entry rule (supersedes the Review-footer entry).** There is **no Cleanup row, button,
or link in any footer, bottom area, or Library toolbar**, and no fifth tab. The **Review tab is
the cleanup surface**: it carries the tag chips (§3.3), the grouped screenshots, select mode,
and the bottom action bar. **Cleanup is an action on the current selection, not a
destination**: the bar's trailing **Review N…** is the only way into the text-review screen
(T1), and it is disabled at 0. Nothing about the destructive path changes — T1/T2 are reachable
only by selecting screenshots in the active chip and tapping that action. Rationale
(product-owner R2 feedback, F6.12–F6.15): the footer entry made Cleanup a second place with its
own filter model, so one screenshot was grouped one way in Review and another way in Cleanup;
R2 keeps one surface, one grouping vocabulary, and one way to delete.

Retired with the entry: the old queue footer line ("Nothing here deletes a screenshot. Cleanup
comes later, with your review.") **and** its §8 ruling 13 replacement ("Nothing here deletes a
screenshot by itself. Cleanup lets you choose, with review first."). Both name Cleanup as a
place to go, which R2 makes false. The Review surface instead carries the already-approved
browse footer pair from §3.3 (**Nothing is deleted until you confirm.** and the Recently
Deleted sentence). No new safety promise is invented.

Surfaces:

| # | Surface | Presentation | Primary content |
|---|---|---|---|
| C0 | **Review tab (cleanup surface)** | **[R2]** Existing Review tab; no push, no footer entry | Tag chips with exact counts, grouped screenshots, Select mode, bottom action bar |
| T1 | Review before deleting | Sheet or pushed detail | Per-item OCR text and saved card, **Keep in Photos**, **Delete N screenshots…** enabled on entry |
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

### 3.2 Candidate classes and exclusions — [R1] ruled

**R1 rule (ruled by Sentinel 2026-12-14, `reports/governance/phase4-r1-scope-review-2026-12-14.md`).** A screenshot is a **candidate** when it is indexed **and has reviewable content**: at least one OCR line containing non-whitespace text, or a saved card with a non-whitespace title/body or at least one non-empty field. Its user decision (`keep`, `review`, `discard`, or none) and its usefulness score are **not** eligibility gates; **[R2]** the decision is the screenshot's tag and appears as a grouping chip and a badge, and the score is a badge only. The canonical C-DEL-1 in §6 now carries this rule.

| Class | Eligibility [R1] | How it reads in C0 |
|---|---|---|
| **Any reviewable screenshot** | Indexed and (≥ 1 OCR line with non-whitespace text, or a card with non-whitespace title/body or a non-empty field) | Selectable tile; **[R2]** its tag chip is the group it appears under, and badges show the tag and card state |
| **No text to review** | Indexed and no non-whitespace OCR line and no non-empty saved card | **Excluded from selection.** Visible only under the **No text to review** filter, as an unselectable tile |

Rules:

- **Text review is the gate, not the label.** C-DEL-2 still requires that every item's own text
  and saved card be shown item by item before the batch is confirmed (its per-item
  acknowledgement is removed — amended 2026-12-14, §3.4/§6). Broadening eligibility does not
  relax it; it only stops the label from hiding a screenshot the user can already see in
  Photos.
- **One content rule, non-whitespace only.** The SQL candidate/content count and the Swift
  eligibility/content read express the same rule (C4-6). Use the C4-9 tolerant readable-card
  path: a damaged card never aborts the candidate read or its count, never by itself creates
  eligibility, and never hides OCR content. An OCR-plus-damaged-card asset stays eligible
  through its OCR; an asset whose only card is damaged is zero-content. The strict card screen
  may still surface damage.
- **Keep-marked screenshots are selectable individually but never in bulk.** A Kept tile is
  selectable **only** by an explicit tile tap: never preselected, never by Select All or any
  bulk fill, never by entering select mode or applying a filter, and never restored from prior
  state. It counts toward the 50 cap and toward the T2 count. T1 shows the exact line **You
  marked this Keep. Deleting it removes it anyway.** before and independent of the Delete
  action, and no acknowledgement control exists. If any Kept-rail condition cannot be
  implemented and proven, the fallback is strict exclusion — Kept stays entirely unselectable
  (§6.8 A-3, R1-3).
- **No-content screenshots cannot be selected or deleted.** They have no non-whitespace OCR
  line and no non-empty saved card, are unselectable in every state and by every route
  (including Select All), are surfaced with an aggregate count and the **No text to review**
  filter, and are blocked in T1 if a legacy row reaches it (§3.4). A filename-only or
  thumbnail-only basis is still prohibited (C-DEL-1, C-DEL-2).
- **Unscored assets are ordinary candidates.** Scoring is a retrieval ranking aid, not a
  deletion gate; a card-linked asset no longer waits for a score because its card supplies the
  review content (§6.8 A-2).
- **Deduplication:** one tile per screenshot, whatever combination of OCR text, card, and
  decision it has. Badges, not sections, carry the reason.
- **Assets that vanish after the grid loads** are not silently dropped; they are classified at
  execution time (§4).
- **Cap: 50, ruled and unchanged** (Atlas ruling 16). It is enforced at selection and again
  before execution, is visible in the bar, and is never a hidden limit. If the grid holds more
  than 50 selectable screenshots, **Select All** fills the cap and says so (§3.3). Existing
  Kept selections consume cap room; Select All fills only the remaining room.
- **Ordering: newest first**, by screenshot creation date descending, tie-broken by the stable
  local identifier. This is the shipped query order (`created_at DESC, id`) and matches Photos.
  Usefulness, decision, and card state never reorder the grid; they only filter it.

### 3.3 C0 — Review grid (Photos-like) — [R1], [R2]

C0 opens on a **grid**, not a sectioned list. Copy and controls are exact; Iris applies them
in code and adds the identifiers in §3.7.

Chrome, browse mode:

- Navigation title: **Review** ([R2]; was **Cleanup**). The tab title and the screen title are
  the same word; no second title is invented.
- Header: **Reviewed deletion only. Nothing is removed automatically.** (unchanged).
- Count caption: **N ready to review · M saved cards** (counts only, updated live). **[R2]** The
  "ready to review" number must equal the **All** chip count exactly; the "saved cards" number
  is the existing vault count and is not a chip.
- **[R2] Tag chip row** — the grouping control, described in full below.
- Grid: square tiles, 3 columns, newest first, lazy thumbnail fetch from PhotoKit, 8 pt
  spacing, rounded corners. A tile shows the thumbnail only, plus a small **Card** badge when
  a non-empty saved card exists and a small **Kept** badge when the decision is `keep`.
  No OCR text, date, filename, score, or identifier on the tile.
- Toolbar trailing: **Select**.
- In browse mode, tapping a tile enters select mode, checks that tile, and opens T1 for it, so
  the first tap always lands on the text the user must read before deleting (§3.4).
- Footer: **Nothing is deleted until you confirm.** then, in its own line, the approved
  sentence **Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos
  to restore them.** (C-DEL-4, unchanged; no day count). **[R2]** This pair is the surface's
  only footer; there is no Cleanup entry line (§3.1).
- A caption appears under the count when the library contains no-content screenshots:
  **N have no text to review.** (count only). It is informational *and*, from R2, the way into
  the no-content group; the tag chips are the way to see everything else.

**[R2] Tag chips (grouping).** A screenshot's **tag** is its review decision — **Keep**,
**Needs a look**, **Not useful** — plus **Unreviewed** when no decision has been recorded. The
chip row sits at the top of the surface, scrolls horizontally, is single-select, and is the
only grouping control:

| # | Chip label (exact) | Tag shown | Count |
|---|---|---|---|
| 1 | **All** | Every reviewable screenshot, whatever its tag (A-1 candidate rule) | Reviewable total; equals the count caption's "ready to review" number |
| 2 | **Unreviewed** (default) | Reviewable, no decision recorded | Reviewable with no decision |
| 3 | **Keep** | Reviewable, decision `keep` | Reviewable tagged Keep |
| 4 | **Needs a look** | Reviewable, decision `review` | Reviewable tagged Needs a look |
| 5 | **Not useful** | Reviewable, decision `discard` | Reviewable tagged Not useful |

Rules:

- **Order and labels are fixed** exactly as above. No sixth tag chip, no "In a card" chip, no
  icon-only chip, no reordering by count.
- **Exact counts, label then count.** Each chip renders its exact label followed by its exact
  count, joined by one space: **All 1204**, **Unreviewed 812**, **Keep 37**, **Needs a look
  402**, **Not useful 97**. Counts are plain decimal digits with no thousands separator,
  matching the count caption. They come from SQL, update live after every tag change, and a
  chip at 0 still renders its label and **0**.
- **The tag counts partition the library.** Every reviewable screenshot is in **All** and in
  exactly one of Unreviewed / Keep / Needs a look / Not useful, so those four counts sum to
  the All count. Zero-content screenshots are in no chip and are counted only by the
  **N have no text to review.** caption. A mismatch between that caption's All total and the
  **All** chip is a bug, not a rounding difference.
- **Newest-first grouping.** Inside every chip the rows are newest first by creation date with
  a stable local-identifier tie-break — the A-5 order — unless the user picks another sort in
  the retained sort menu below. A chip never reorders by score, label provenance, or card
  state.
- **Default chip is Unreviewed**, always, including when it is empty. The default never depends
  on counts, so the first screen is deterministic. An empty Unreviewed group shows the
  empty-group copy and **All** is one chip away.
- **Per-item and batch tag updates are retained** (F6.13). Tapping a chip changes the view,
  never a tag, and never deletes. Tag updates continue to work from the item screen, from the
  Review rows, and as a batch from select mode (the shipped tag menu in the toolbar, next to
  **Done**; the bottom bar's three slots do not change). Changing a tag updates every chip
  count, and a row that no longer matches the active chip leaves the group on refresh — it is
  never left as a stale row. If that row was selected, it is unchecked and the batch is
  rebuilt, and the shipped notice **This list changed. Review the screenshots again.** is shown.
- **No-content reachability.** **N have no text to review.** is now a button that opens the
  **No text to review** group: unselectable tiles with the existing badge and caption, Select
  All disabled, no tag chip highlighted. Zero-content screenshots stay excluded from selection
  and are never silently hidden (C-DEL-1); the caption keeps the identifier
  `cleanup.filter.nocontent`.
- **The "In a card" chip is retired.** Card state stays visible as the **Card** badge on the
  tile and in T1. Removing a view-only chip changes no eligibility, candidate, or C-DEL rule.
- **Choosing a chip shows only that group.** In browse mode it is instant. In select mode it
  clears the whole selection and shows the shipped list-changed notice (§3.3). Returning to the
  previous chip does not restore the selection.
- **The sort menu is retained** from the shipped Review surface. It reorders the rendered rows
  inside the active chip only: it never changes a chip's membership or count, never changes
  the newest-first keyset read order (A-5 unchanged), and never changes eligibility.
  **Select All follows the rendered order**, so a non-default sort changes which 50 are filled;
  the 50-cap and the "first 50 in display order" rule are unchanged.
- **The Keep chip is not the Keep button.** The chip shows the group of screenshots tagged
  Keep; the bottom bar's **Keep** and T1's **Keep in Photos** back out of a selection. They are
  never in the same row, the chip is a filter (never destructive), and VoiceOver distinguishes
  them ("Keep, filter, 37 screenshots" vs "Keep, button. Clears the selection. Nothing is
  deleted."). If usability testing shows the shared word causes a wrong tap, the chip renames to
  **Kept** on a later ruling — not silently in code.

Select mode (entered by **Select** or by tapping a tile):

- Navigation title becomes **N Selected** (Photos convention).
- **[R2]** The tag chip row stays visible and enabled. Changing a chip clears the selection
  (§3.3) and is not an exit from select mode.
- Every reviewable tile shows a 44 pt checkmark overlay, unselected by default; a
  no-content tile never shows one. Tapping a tile toggles it. Tapping a checkmark toggles it.
- Bottom action bar (safe-area, Photos-like, three slots):
  - leading **Keep** — clears the selection, leaves select mode, performs 0 PhotoKit calls
    and 0 vault writes. No alert is shown, because nothing was deleted. Nothing is recorded
    per item, so clearing the selection is the whole reset.
  - middle **Select All** / **Deselect All** — semantics below, unchanged by R2.
  - trailing **Review N…** — **[R2] this is the cleanup action.** Its label always carries the
    live selection count (`Review 0…`, `Review 1…`, `Review 3…`, …), it is **disabled at 0**,
    and when enabled it opens T1 for exactly the selected items (§3.4). It is the only entry
    into T1/T2 and it is never labeled "Delete".
- Toolbar trailing **Done** — the same back-out as **Keep** (leave select mode, clear the
  selection, nothing deleted). Two affordances, one guarantee; both are allowed, and the spec
  requires both to be free of PhotoKit and vault side effects.
- **[R2]** Toolbar tag menu — the shipped batch tag update, next to **Done**. It sets the tag
  for the current selection and updates the chip counts; a row that leaves the active chip is
  unchecked and the list-changed notice shown. It never deletes and never calls PhotoKit.
- The 51st checkmark is refused and the shipped notice **You can review up to 50 screenshots
  at a time.** is shown once per attempt.

**Select All semantics (exact):**

1. Select All fills the selection with eligible, **non-Kept** tiles in the active chip's
   rendered order (newest first under the default sort, stable local-identifier tie-break;
   the retained sort menu reorders the fill) until the total reaches **50**. Existing Kept
   selections count toward the 50; Select All fills only the remaining room and never exceeds
   50.
2. If the chip has **more than 50** eligible non-Kept tiles, the first 50 in rendered order are
   selected, the rest stay unselected, and the notice **You can review up to 50 screenshots at
   a time.** is shown once per attempt. The button stays **Select All**.
3. If every eligible non-Kept tile in the chip is checked and the selection is complete, the
   button becomes **Deselect All**, which clears the whole selection (including any Kept
   selection — it is non-destructive). Otherwise it stays **Select All**.
4. If Kept tiles were skipped, the notice **Kept screenshots aren't selected in bulk. Tap one
   to review it.** is shown once, in addition to the cap notice when both apply.
5. Select All is **disabled** in the no-content group, in an empty chip, when the active chip
   holds no eligible non-Kept tile, while loading/scanning, in the failed/blocked states, and
   while an interrupted marker is present. It is driven by an exact chip-specific eligible
   count and ordered set; if that count/order is stale, unavailable, or the page read failed,
   Select All is disabled and the failure state is shown — never a partial or guessed set
   called complete. A failed page or count read preserves the loaded tiles and the current
   selection.
6. Select All is **in-memory selection only**: it performs **0 PhotoKit calls, 0 vault writes,
   0 marker writes**, opens no T1/T2, shows no destructive alert, triggers no new PhotoKit
   request, permission prompt, or thumbnail export, and persists or logs no identifiers or
   content. Existing visible-tile thumbnail loading may continue.
7. **No silent growth.** Loading a later page after Select All does not add selections
   silently. If tiles become ineligible, disappear, or change content, uncheck them and show
   the shipped list-changed notice.
8. **Selected items must be reviewable.** Every selected item must load for T1 before
   **Review N…** is enabled. If one cannot load, remove it from the selection or fail visibly;
   never carry an unreadable item into T2.
9. The fill algorithm is a pure, unit-testable function over ordered tile descriptors (content,
   decision, display order). The accessibility tree should expose each tile's selected state
   and the selected count so D9's assertions are not purely visual (R1-4, R1-5).

**Chips and groups** (view only; the counts and Select All follow the active chip):

| Chip / entry | Shows | Selection |
|---|---|---|
| **All** | Every reviewable screenshot, whatever its tag | All selectable |
| **Unreviewed** (default) | Reviewable with no decision recorded | Selectable |
| **Keep** | Reviewable screenshots whose decision is `keep` | Selectable by explicit tap only; Select All skips them (A-3) |
| **Needs a look** | Reviewable screenshots whose decision is `review` | Selectable |
| **Not useful** | Reviewable screenshots whose decision is `discard` | Selectable |
| **No text to review** (caption entry, not a chip) | Indexed screenshots with no non-whitespace OCR line and no non-empty card | **Never selectable** |

**Chip change while in select mode.** Changing chips clears the whole selection and shows the
shipped list-changed notice. This is the ruled
preferred branch (R1-6): no off-chip selected item is carried into T1/T2 and none is hidden
from review. The same applies to opening or leaving the no-content group, and R2 does not
restore a selection when the user returns to the previous chip.

Under **No text to review** (opened from the caption), the grid replaces the normal tile
overlay with the badge **No text to review** and the caption **These have no text, so they
can't be deleted here.** No checkmark renders, Select All is disabled, and **Review N…** stays
at **Review 0…** and disabled.

**States** (the header stays visible in every in-screen state; the chip row stays visible and
enabled for the empty and empty-group states, is disabled while loading or scanning, and is
hidden with the grid for the access and interrupted blocks; each row below states its own
chrome):

| State | When | Content |
|---|---|---|
| C0-empty | No indexed screenshots at all | **No screenshots yet.** Body: **Index your screenshots in the Library first. Nothing is deleted automatically.** Chip row and Select hidden; no action deletes anything |
| C0-empty-filter | The active chip (or the no-content group) matches nothing | **No screenshots here.** Body: **Nothing matches this filter. Nothing was deleted.** Every chip and the caption remain reachable; the empty state never reads as an empty library |
| C0-empty-nocontent | Indexed screenshots exist but none is reviewable | **Nothing to review.** Body: **Your screenshots have no text to review, so none can be deleted here.** The **N have no text to review.** caption stays enabled |
| C0-loading | First page or chip counts in progress | `ProgressView` + **Checking what's ready…**; no skeleton; Select and Select All disabled |
| C0-failed | Vault read error, including a failed next page or a failed chip count | **Cleanup is unavailable.** Body: **The on-device vault couldn't be read. Nothing was deleted.** **Try Again**. A failed next page keeps the loaded tiles and shows the same failure line under the grid with **Try Again**; it never renders as an empty grid |
| C0-blocked-scan | Scan or index running | **Finish scanning first.** Body: **Cleanup needs an up-to-date index. Nothing was deleted.** Grid, chips, Select, and Select All disabled |
| C0-blocked-access | Photos access is off, limited, denied, or not determined | **Photos access is off or limited.** Body: **Cleanup needs full access to compare the library. Nothing was deleted.** Action opens Settings guidance; no custom bypass and no limited-library picker (C-DEL-5). Grid and toolbar hidden |
| C0-blocked-interrupted | A C-DEL-6 marker is present and unreconciled | **Finish the interrupted cleanup first.** Body: **An earlier cleanup was interrupted. Nothing was deleted automatically.** **Try Again** runs marker-scoped reconciliation only. Grid, chips, Select, and Select All hidden; no new batch can start |

Empty, empty-group, no-content, and failed are four different messages. A failed read never
renders as an empty grid, and a filtered-out group never reads as "nothing to clean up".

**[R2] State copy keeps the shipped strings.** The failure and block titles keep the product
name (**Cleanup is unavailable.**, **Cleanup needs an up-to-date index.**, **Cleanup needs full
access to compare the library.**). "Cleanup" there names the act, not a destination, so it stays
correct with the **Review** title and no approved string is churned for a rename. Renaming them
to **Review** is a separate copy decision, not part of R2.

**Paging.** The grid loads a first page of at most 200 tiles plus the counts (reviewable,
saved-card, and the four tag counts), then pages on scroll with keyset pagination on
`(created_at, id)`; the total is computed by SQL, not by loading every row. T1 review works only
on selected tiles, all of which are already loaded. The ratified C0 budget still applies to the
**first page plus counts** on the synthetic 14,979-row vault: p95 ≤ 500 ms, p50 ≤ 250 ms
(Vera's gate, §9). R2 adds one count per tag, so the budget is measured on the summed read and
reported in D14/D10, not inherited. If that fails, reduce the page size, not the budget.

**No chips beyond the five, and no new controls.** No search field inside Review, no date
picker, no album scope, no smart grouping, no icon-only chip. The retained sort menu is the only
ordering control and it is view-only (§3.3). Search stays read-only (C-DEL-1).

### 3.4 T1 — Text review before deleting

Text review is mandatory for **every** selected item. [R1] Eligibility no longer depends on how
the screenshot was labeled, so the review is what makes an arbitrary screenshot safe to delete:
it is the only place the user sees that item's own content. (Amended 2026-12-14 by
product-owner ruling: the per-item acknowledgement was removed; Delete is enabled when the
review screen opens.) The review is still presented item by item, and only item 1 gains the
decision badge.

T1 contents, per item:

1. Date and tag label. **[R1]** The label is a badge; **[R2]** the badge uses the same tag
   vocabulary as the chips: **Not useful**, **Kept**, **Needs a look**, or **Unreviewed** (a
   `review` decision now reads **Needs a look**, and an absent decision reads **Unreviewed**;
   the old single string **Not labeled** is retired), plus a **Card** badge when a non-empty
   saved card exists. When the badge is **Kept**, one extra status line appears for every Kept
   item in the batch, before and independent of the Delete action: **You marked this Keep.
   Deleting it removes it anyway.** It is informative only; it does not block deletion.
2. Thumbnail when PhotoKit can supply it; otherwise a neutral placeholder with **Preview
   unavailable** — the text review still proceeds. The thumbnail is never the only evidence.
3. **Recognized text** — the full OCR lines in reading order, scrollable. No confidence
   percentage, no score, no filename, no identifier. If there are no lines: **No text was read
   from this screenshot.**
4. **Saved card** when present — kind, title, body, and non-empty fields, so the user sees what
   remains. An **Open card** link may open the card screen; returning to T1 leaves the batch as
   it was. If the card's source-app snapshot is shown, it uses the existing label/band wording;
   cleanup adds no confidence number and no correction flow.
5. **What stays after deletion** — **Saved cards: K. Their text stays in this app. Thumbnails
   may disappear.**
6. A secondary **Keep in Photos** action that removes the item from the batch.

There is no acknowledgement control on T1 and no other per-item confirmation step.

T1 footer: **Delete N screenshots…** (destructive) is **enabled as soon as T1 opens** for a
non-empty, reviewable batch (1–50), and is disabled only when no item remains in the batch or an
item cannot be reviewed (§4). The button label repeats the count. A **Cancel** action leaves
everything untouched and returns to the C0 grid with the selection still in place for this
session (in-memory only).

[R1] **Keep/back-out inside T1.** **Keep in Photos** removes that item from the batch and
returns to the grid with the tile unchecked. **Cancel** closes T1 without deleting and keeps
the other selections. Neither action calls PhotoKit or writes the vault, and neither is a
"restore".

**[R2] Tag changes while a batch exists.** A tag can be changed from the item screen or as a
batch without leaving the selection flow, and it never deletes. If a tag change moves an item
out of the active chip, that item is unchecked, the batch is rebuilt (C-DEL-2 snapshot), and the
shipped list-changed notice is shown. T1 still shows exactly the selected items and nothing else.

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

[R1] grid rules replace the old row/VoiceOver wording; T1/T2 rules are unchanged. [R2] updates
the label vocabulary and adds the chips.

- VoiceOver C0 tile, browse mode: "{date}. {Unreviewed | Needs a look | Not useful | Kept}.
  {Saved card.} Double-tap to review." Never a filename, identifier, score, or snippet.
- VoiceOver C0 tile, select mode: "{date}. {Unreviewed | Needs a look | Not useful | Kept}.
  {Saved card.}. {Checked | Not checked}. Double-tap to toggle." A no-content tile announces
  "No text to review. Not available."
- **[R2] VoiceOver chip**: "{label}, filter, {N} screenshots" plus ", selected" for the active
  chip, e.g. "Unreviewed, filter, 812 screenshots, selected". The chip row is one adjustable or
  grouped control; each chip is a button. The no-content entry announces "{N} have no text to
  review, button".
- VoiceOver bottom bar: **Keep** announces "Keep, button. Clears the selection. Nothing is
  deleted." **Select All** announces the cap result after the action ("50 selected. You can
  review up to 50 screenshots at a time."), and **Review N…** announces its disabled state and
  repeats the count ("Review, dimmed. 0 selected." when empty).
- **[R2]** A chip change in select mode announces the list-changed notice once, after the new
  group renders. The tag menu announces the new tag for the selection and the updated count.
- T1 has no acknowledgement control: focus moves from the item's text and card to **Keep in
  Photos** and **Delete N screenshots…**. The delete button announces that it is enabled for the
  batch and repeats the count. A **Kept** item announces its status line.
- T2 focus: the destructive confirm repeats the count; the cancel action remains available.
  VoiceOver must announce **Recently Deleted** in the body.
- Dynamic Type: grid stays 3 columns to AX2 and drops to 2 columns at AX3 and above; the bottom
  bar stacks full-width so **Keep**, **Select All**, and **Review N…** never truncate; chips
  scroll at every size and never truncate a label or a count; T1 text scrolls; the confirmation
  body never truncates the count or the Recently Deleted sentence.
- Color is never the only signal for selection, chip state, the Kept status line, or destructive
  role.
  The active chip is marked by weight/border as well as fill.
- The thumbnail is skipped by VoiceOver; the text in T1 is the review content.

Identifiers for QA (existing ones are kept; [R1] adds the grid set, [R2] adds the tag set):

| Identifier | Element |
|---|---|
| `cleanup.screen` | C0 container (now the Review surface) |
| `cleanup.list` | grid container (reused) |
| `cleanup.grid.tile` | [R1] each screenshot tile |
| `cleanup.grid.tile.select` | [R1] 44 pt checkmark overlay |
| `cleanup.grid.tile.nocontent` | [R1] unselectable no-content tile |
| `cleanup.filter.all` / `.unreviewed` / `.keep` / `.needsalook` / `.notuseful` | **[R2] the five tag chips**, in that order |
| `cleanup.filter.nocontent` | **[R2]** the **N have no text to review.** entry (was the chip); opens the no-content group |
| `cleanup.toolbar.select` / `cleanup.toolbar.done` | [R1] **Select** / **Done** |
| `cleanup.toolbar.tag` | **[R2]** the batch tag menu next to **Done** |
| `cleanup.bottombar` | [R1] bottom action bar |
| `cleanup.bottombar.keep` | [R1] **Keep** |
| `cleanup.bottombar.selectAll` | [R1] **Select All** / **Deselect All** |
| `cleanup.bottombar.review` | **Review N…** (renamed from `cleanup.footer.review`); [R2] the cleanup action |
| `cleanup.selectionCount` | live **N selected** (kept) |
| `cleanup.counts` | count caption (kept); [R2] must agree with the **All** chip |
| `cleanup.notice` | [R1] transient notice (cap / skipped-Kept / list-changed); reused, not new |
| `cleanup.state.empty` / `cleanup.state.emptyFilter` / `cleanup.state.emptyNoContent` | states |
| `cleanup.state.error` / `cleanup.state.blocked` | states (kept) |
| `cleanup.retry` | **Try Again** (kept) |
| `cleanup.review.sheet` | T1 container |
| `cleanup.review.item` | one item in T1 |
| `cleanup.review.text` | OCR text block |
| `cleanup.review.card` | saved-card block |
| `cleanup.review.ack` (retired) | Was the per-item **I reviewed this** toggle; **removed 2026-12-14** — no element renders |
| `cleanup.review.delete` | **Delete N screenshots…** |
| `cleanup.confirm` | T2 alert |
| `cleanup.confirm.delete` / `cleanup.confirm.cancel` | alert actions |
| `cleanup.progress` | C1 |
| `cleanup.result` | C2 |

`cleanup.section.discard` and `cleanup.section.cards` are retired with the two-section list;
`cleanup.row` / `cleanup.row.select` are replaced by the `cleanup.grid.tile*` family.
**[R2]** `cleanup.filter.incard` is retired with the **In a card** chip; `cleanup.filter.notuseful`
is kept and joined by the other four. Iris keeps the old identifiers only if a shipped harness
still asserts them, and notes the retirement in the harness changelog.

### 3.8 Wireframes — MODEL, not shipped

These are layout models, not screenshots, and describe no verified behavior. [R1] replaces the
list model with a grid model; [R2] moves the surface into the Review tab and puts the tag chips
on top; the T1/T2 models below are unchanged except for the tag label wording.

```
Review                                    [ Select ]
Reviewed deletion only. Nothing is removed automatically.
124 ready to review · 37 saved cards
[ All 124 ] [ Unreviewed 21 ]  Keep 37   Needs a look 57   Not useful 9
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
[ All 124 ] [ Unreviewed 21 ]  Keep 37   Needs a look 57   Not useful 9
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
┌──────┐  3 Dec 2026 · Unreviewed
│thumb │  Recognized text
└──────┘  "…full OCR lines, scrollable…"
          Saved card: Receipt or order
          "…card body and fields…"
          What stays: Saved cards: 1. Their text stays.
          [ Keep in Photos ]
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
| No selection | **Review N…** disabled in the bottom bar and reads **Review 0…** ([R2]); no T2, no `performChanges` | Count 0 never opens a confirm; no "Delete" label |
| [R1] **Keep**, **Done**, or leaving select mode | Clears the selection, performs 0 PhotoKit calls and 0 vault writes, shows no alert | Back-out is silent because nothing happened; no "restore" label |
| [R2] **Tag change** (per item or batch) that moves a row out of the active chip | The row leaves the group on refresh; if selected it is unchecked, the batch rebuilt, the shipped list-changed notice shown | Tag changes never delete and never call PhotoKit |
| [R2] **Chip change** in select mode | Clears the selection; shows the shipped list-changed notice; stays in select mode | No off-chip item is carried into T1/T2 |
| [R1] Select All fill limited by the cap | Selects the newest 50 selectable, non-Kept tiles only; shows the cap notice once; never enters T1/T2 | Never deletes; never exceeds 50 |
| [R1] Kept screenshot | Selectable by an explicit tile tap only; never selected by Select All; T1 shows the **Kept** status line and no per-item confirmation is required | Bulk actions never sweep a Kept item (Keep wins, §6.8 A-3) |
| [R1] No-content screenshot | Never selectable; shown unselectable in the **[R2] No text to review** group, reached from the caption; excluded from Select All; T1 blocks if a legacy row reaches it | **These have no text, so they can't be deleted here.** |
| Empty card or no reviewable content | Excluded from selection in C0; blocked in T1 if reached | No filename-only path |
| Photos access denied, restricted, limited, or not determined | Block before T2; cleanup requires `.authorized`. `.limited` is blocked with Settings guidance and no custom limited-library picker. Not determined may use the existing authorization request, never a custom prompt | **Photos access is off or limited. Nothing was deleted.** No bypass (C-DEL-5) |
| Access revoked between T1 and confirm | Re-check before T2 and again before `performChanges`; abort with no mutation | **Photos access changed. Nothing was deleted.** |
| Access revoked during `performChanges` | Treat as an error; re-fetch; report counts or the unverified-request copy | Never claim success |
| Scan or index running | C0 blocked; if a scan starts while C0 is open, disable delete and explain | **Finish scanning first.** |
| Batch already running | Re-entry disabled; one `performChanges` at a time | No queue, no background |
| Asset vanished before execution | Fetch identifiers immediately before the change; missing ones are counted **already gone**, not deleted | Do not call delete on nil |
| [R1] Grid page read fails | Keep the loaded tiles; show the failure line and **Try Again** under the grid; never render an empty grid or reset the selection silently | Same failure body as C0-failed |
| [R1] Grid changes while selected | Tiles whose content or eligibility changed are unchecked and the batch is rebuilt before T2; the shipped notice **This list changed. Review the screenshots again.** is shown | No stale selection, no stale count |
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
- **[R2] Tag grouping needs no schema change.** A chip is a predicate on the existing
  `asset_decision` value (`keep`, `review`, `discard`, or no row = Unreviewed) joined to the
  same reviewable-content rule; each chip count is an indexed `COUNT` over that predicate. No
  tag column, no new decision value, no tag table, no grouping table, and no gate key are
  added. The sort menu reorders the rendered rows only and must not change the keyset read
  order or the counts.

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
   **[R2]** supersedes the chip list: the same paging shape with the four tag predicates
   (Unreviewed / Keep / Needs a look / Not useful) plus **All** and the no-content group, one
   `COUNT` per tag, and the summed first-page-plus-counts latency reported in D14/D10.
5. **[R1]** How a content change while selected is detected cheaply (the shipped
   `listChangedNotice` path already exists) without re-reading the whole library.

## 6. Privacy and governance

New code surface, not a new permission: the app already declares Photos `.readWrite`; Phase 4
adds `PHPhotoLibrary.performChanges` with `PHAssetChangeRequest.deleteAssets` for the confirmed
selection only. It introduces **no add-usage string, no new entitlement, no background mode, no
network API, no analytics, and no third-party SDK**. No image bytes are copied, cached, or
exported; the review thumbnail is the existing on-demand PhotoKit fetch, not a stored copy. The
only new PhotoKit mutation is the confirmed delete.

**[R2] No canonical sentence changes.** R2 moves the entry point (no footer entry; cleanup is an
action on the selection), groups the surface by tag, and adjusts copy in §3.1/§3.3/§3.4/§3.7.
None of C-DEL-1…7 is edited, relaxed, or renumbered: confirmed selection, per-item text
review, aggregate-only evidence, Recently Deleted only, `.authorized` only with no new
permission/network, the interrupted-batch marker, and row removal all read exactly as before.
The tag is a *label on a screenshot*, never a deletion gate and never a bulk-delete trigger; a
tag change never calls PhotoKit. Where C-DEL-1 says a zero-content asset is "surfaced with an
aggregate count and a **No text to review** filter", R2's caption-opened group **is** that
filter: the same set, the same count, the same unselectable tiles, the same T1 block — it is
entered from the **N have no text to review.** caption instead of a chip, because the chip row
is now the tag row. Nothing else in the clause changes.

**Canonical text — Sentinel, `reports/governance/phase4-scope-review-2026-12-13.md`, with C-DEL-1 amended by `reports/governance/phase4-r1-scope-review-2026-12-14.md`.** These seven conditions replace the earlier title-only placeholders and may not be weakened by implementation. The §3.2/§3.3 [R1] revision is **ruled** (2026-12-14): A-1…A-5 are approved subject to R1-1…R1-9, and A-3 is approved in the individually selectable with Kept bulk rail form. The amended C-DEL-1 below is the canonical paragraph; the ruling report is canonical for R1-1…R1-9.

### C-DEL-1 — Confirmed selection only

Deletion is user-initiated and batch-confirmed only. Eligible assets are indexed screenshots
with reviewable content: at least one OCR line containing non-whitespace text, or a saved card
with a non-whitespace title or body or at least one non-empty field, using the tolerant
readable-card path so a damaged card never aborts the candidate read and never by itself
creates eligibility. Decision (`keep`, `review`, `discard`, or none) and usefulness score are
never eligibility gates; they are filters and badges only. Zero-content assets — no OCR line
with non-whitespace text and no non-empty saved card — are never eligible or selectable, are
surfaced with an aggregate count and a **No text to review** filter, and are blocked in T1 if a
legacy row reaches it. A Kept asset is selectable only by an explicit tile tap; Select All and
every bulk fill skip it; T1 shows the Kept status line and no per-item acknowledgement is
required (C-DEL-2, amended 2026-12-14). Cap 50 at selection and execution. **Select All** is permitted
only as the bounded UI action in §3.3: it selects at most the 50 newest eligible non-Kept tiles
in the active filter's display order, shows the cap notice once, is disabled under the **No
text to review** filter and when no eligible non-Kept tile exists, never opens T1/T2, never
calls PhotoKit, never writes the marker, and never persists identifiers. The next manual check
past 50 is refused. No hidden per-day limit and no per-asset delete from Library, Search, or
detail. One destructive batch at a time; C0 is not dismissible while a batch exists; no
automatic, scheduled, background, timer, launch, scan, capture, or score-driven deletion. One
explicit destructive confirmation; exactly one `PHPhotoLibrary.performChanges` with
`deleteAssets` per confirmed batch. A user-initiated Try Again for stayed items is a new
confirmed batch; it is never automatic.

### C-DEL-2 — Text review before delete

Text review is mandatory for every selected item before deletion. Show the screenshot's own OCR
lines in reading order and/or the saved card content; never rely on a filename, local or PhotoKit
identifier, path, score, or filename-only basis. (Amended 2026-12-14 by product-owner ruling: the
per-item acknowledgement was removed; Delete is enabled when the review screen opens.) There is no
per-item acknowledgement control. Delete is enabled as soon as T1 opens for a non-empty, reviewable
batch (1–50), and is disabled only when no item remains or an item cannot be reviewed. The batch
snapshots the reviewed content and candidate set; if content, card, or candidate changes, discard
the batch and rebuild it. A Try Again batch for the same unchanged stayed items may reuse the prior
review; any change requires re-opening T1. One destructive alert states the count, Recently
Deleted, and that cards stay; cancel or backgrounding before confirm performs no PhotoKit mutation
and no vault write.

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

### 6.8 Amendment — C-DEL-1 candidate classes and Select All (RULED)

Status: **ruled by Sentinel 2026-12-14** (`reports/governance/phase4-r1-scope-review-2026-12-14.md`, `18c8af7`): A-1…A-5 are approved subject to R1-1…R1-9; A-3 is approved in the individually selectable with Kept bulk rail form, with strict exclusion as the fallback if any Kept-rail condition cannot be implemented and proven. C-DEL-1 above now carries the ruled paragraph. This section records the closed list and conditions; the ruling report is canonical for R1-1…R1-9.

Why: product-owner feedback on the shipped flow says Cleanup should behave like Photos' delete —
any screenshot can be chosen — not only screenshots the user already labeled or captured. The
safety property was never the label; it is the mandatory per-item text review (C-DEL-2) plus the
single destructive confirm (C-DEL-4). The label gate hid screenshots the user can already see and
delete in Photos, which made Cleanup feel narrower than the OS and left no way to remove an
ordinary screenshot through this app.

Ruled changes, all inside C-DEL-1:

- **A-1 (candidate classes).** Ruled: one rule — **indexed and reviewable** (at least one
  non-whitespace OCR line, or a saved card with a non-whitespace title/body or at least one
  non-empty field), using the C4-9 tolerant readable-card path. A damaged card never aborts the
  read or its count, never by itself creates eligibility, and an OCR-plus-damaged-card asset
  stays eligible through OCR; a damaged-card-only asset is zero-content. SQL and Swift apply the
  same rule. Decision label and score are not gates. Zero-content screenshots stay excluded and
  unselectable; they are surfaced with a count and a **No text to review** filter so they are
  never silently missing.
- **A-2 (unscored and card-linked-unscored).** Ruled: the unscored-only exclusion and the
  "held until scoring" hold are retired. Scoring is a retrieval ranking aid, and a saved card
  already supplies the review content. No score-based eligibility, auto-selection, bulk fill,
  ordering, or destructive action; a missing or stale score never blocks a reviewable
  screenshot and never enables a non-reviewable one.
- **A-3 (Keep).** Ruled in the individually selectable with Kept bulk rail form. A Kept tile is
  selectable only by an explicit tile tap; it is never preselected, bulk-selected, selected by
  entering select mode or applying a filter, or restored from prior state. It counts toward the
  50 cap and T2 count. T1 shows **You marked this Keep. Deleting it removes it anyway.** before
  and independent of the Delete action; no acknowledgement control exists (removed 2026-12-14,
  C-DEL-2). A decision change to or from `keep` unchecks the item, shows the list-changed
  notice, and rebuilds the batch. No bulk action sweeps a Kept item; **Deselect All** may clear
  one.
  T2 copy is unchanged: no special "permanent" variant, no extra destructive alert, no in-app
  undo. If any condition cannot be implemented and proven, Kept stays entirely excluded —
  strict exclusion is the approved fallback.
- **A-4 (Select All).** Ruled: the bounded **Select All** of §3.3 — in-memory only, 0 PhotoKit/
  vault/marker actions, no T1/T2/alert, no new fetch trigger, no identifier persistence or
  logging; exact filter-specific count and order; at most 50 total including existing Kept
  selections; newest-first fill; Kept skipped; disabled under the no-content filter, empty,
  loading, failed, blocked, and interrupted-marker states; the 51st manual check refused; no
  silent growth on later pages; every selected item loadable for T1; pure unit-testable fill;
  accessibility state exposed if possible. The 50-cap itself is unchanged (Atlas ruling 16) and
  still enforced at selection and before execution.
- **A-5 (ordering).** Ruled: newest-first by creation date descending with a stable local-
  identifier tie-break, under every filter; the key is internal and never displayed, logged,
  evidenced, or used as a filename. No canonical clause changes.

Explicitly unchanged by this amendment: text review per item (C-DEL-2), the one alert and its
exact copy (C-DEL-4), Recently Deleted only with no purge/undo/restore (C-DEL-4), the marker and
reconciliation (C-DEL-6), row removal (C-DEL-7), aggregate-only evidence and the 20-key gate
(C-DEL-3), `.authorized`-only access and no new permission/entitlement/background/network
(C-DEL-5), one `performChanges` per batch, and no automatic/scheduled deletion.

If any Kept-rail condition cannot be implemented and proven, A-3 falls back to strict
exclusion before ship; nothing else in R1 changes. The remaining rulings stand. Implementation
must satisfy R1-1…R1-9 in the ruling report; conditions live there, not in this summary.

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
| **D2** | Mandatory text review | Select 2 candidates, one card-linked, one OCR-only; open T1, then use **Keep in Photos** on one item | T1 opens showing each item's full OCR and/or card content with **no** acknowledgement control and **Delete 2 screenshots…** already enabled; no filename or identifier appears; **Keep in Photos** drops that item from the batch and the label count follows; a no-content legacy item is blocked | Simulator |
| **D3** | Confirmation and cancel | Select N, review all, tap delete, then Cancel | Exactly one alert with the count, Recently Deleted, and cards-stay copy; cancel performs 0 `performChanges`, 0 vault writes, and leaves the grid, counts, and Photos unchanged | Simulator (cancel half is tap-dependent → NOT INSPECTABLE by bot) |
| **D4** | Deletion lands in Recently Deleted | N synthetic assets in the simulator Photos library (or device if the runtime has no Recently Deleted) | After confirm, the N are gone from the Photos library, present in Recently Deleted, gone from Library/Search/Review counts, and their cards still open and export; counts match | Simulator or device; human tap; NOT INSPECTABLE by bot |
| **D5** | Failed-asset reporting | Revoke Photos access before confirm; one iCloud-only asset offline; one asset deleted elsewhere first; a DEBUG failure injection only if separately approved (NOT pre-approved by the scope review; it must add no gate key, stay out of Release, and log no identifiers) | Each condition yields a fixed message and exact counts; no silent skip; nothing is counted deleted without PhotoKit evidence; no filename or raw error string | Device-only for real conditions; simulator with an approved DEBUG injection |
| **D6** | Zero selection / empty card cannot delete | 0 selected; empty-card asset; DEBUG invocation with 0 | Delete is disabled; no alert opens; no `performChanges`; empty card is excluded and cannot be forced | Simulator |
| **D7** | Airplane-mode identity and no network | Device in airplane mode; local synthetic assets; one iCloud-only asset | No network API is called; local-asset deletion produces the same copy and result as online; an iCloud-only failure is reported and stays in Photos; no network error string or retry loop | Device-only; NOT INSPECTABLE by bot |
| **D8** | Evidence hygiene and static audit | Gate JSON, logs, report, screenshots; repository scan | No filename, OCR text, card content, asset/PhotoKit identifier, path, or exported thumbnail file in evidence; UI screenshots use synthetic fixtures; exactly one `performChanges` call site, `deleteAssets` only; no expunge/purge, no other PhotoKit mutation, no `URLSession`/socket/analytics | Simulator + static scan |
| **D9** | Select All and cap semantics | Pure selection-model fixtures for 0, 1, 49, 50, and 51 eligible items, Kept mixed in, no-content mixed in, a selection that already contains Kept items consuming cap room, each filter, a filter change while selected, and a later page load | At most 50 total; exact newest-first fill in the active filter's display order; no Kept bulk selection; no silent growth on a later page; exact notice counts; **Deselect All** only when complete; 51st manual refusal; 0 PhotoKit calls, 0 vault writes, 0 marker writes. The UI checkmark/notice half is tap-dependent → **NOT INSPECTABLE** by a bot unless the state is readable from the accessibility tree | Simulator (pure model tests) + human pass for the UI half |
| **D10** | Grid paging, ordering, and first-page budget | Synthetic 14,979-row vault; scroll the grid; compare order against creation dates; force a page-read and a count-read failure; measure the first page plus counts | Exact filter-specific counts are correct; the first page renders at most 200 tiles; stable total order with equal creation dates; no duplicate or skipped tile across pages; a failed page or failed count read preserves loaded tiles and selection and disables Select All rather than rendering an empty grid; the first page plus counts meets p95 ≤ 500 ms and p50 ≤ 250 ms on the realistic profile | Simulator benchmark + static review |
| **D11** | Keep/back-out leaves no trace | Select 3, open T1, tap **Keep in Photos**; repeat with **Keep**, **Done**, and T1 **Cancel**; select a Kept tile by explicit tap and open T1 | Selection clears (T1 **Cancel** keeps it for the session); 0 `performChanges`, 0 vault writes, 0 marker writes, no alert, no Photos change; no control is labeled "Restore". Kept path: explicit tap selects it; T1 shows the exact Kept line, no acknowledgement control, and Delete enabled on entry | Simulator (tap-dependent → **NOT INSPECTABLE** by bot) |
| **D12** | Zero-content disclosure and states | Vault with no-content screenshots; empty vault; a filter with no matches; a failed content read; `.limited` access; an unreconciled marker | The no-content caption shows the correct count; the no-content filter renders unselectable tiles with the badge and caption; empty, filter-empty, no-content-only, failed, blocked-scan, blocked-access, and blocked-interrupted render seven distinct states with the grid or toolbar hidden as specified; a failed read is never mislabeled as zero-content; no state reads as "nothing to clean up" for a failed read; a legacy zero-content row is blocked in T1 | Simulator + static review |
| **D13** | Damaged-card candidate parity | Synthetic fixtures with malformed `fields_json`, an unknown card kind, and an unreadable timestamp | A damaged card alone is zero-content and unselectable; OCR plus a damaged card is eligible through OCR; the candidate count and the Swift content rule agree; the candidate read does not abort; the strict card screen still throws; no damaged row is counted as content. Aggregate counts only | Simulator + static review |
| **D14** | [R2] Tag grouping, counts, default, ordering | Synthetic vault with known counts per decision (keep / review / discard / none), zero-content assets mixed in, a tag change while a chip is active, both sort orders, and an empty chip | The chip row is exactly **All · Unreviewed · Keep · Needs a look · Not useful**, in that order and wording; the default chip is **Unreviewed** even when its count is 0; each chip shows its exact label and count and only its own group; the four tag counts sum to the **All** count and the caption's "ready to review" number equals **All**; zero-content is in no chip and is counted only by the caption; a tag change updates every count and removes the row from a chip it no longer matches (no stale row); the sort menu reorders the view without changing membership, counts, or the keyset read order; an empty chip shows the empty-group copy and never reads as an empty library; no schema, gate key, or decision value is added. Chip count/tap rendering is tap-dependent → **NOT INSPECTABLE** by a bot; counts and predicates are asserted through the model/SQL layer and the accessibility tree where readable | Simulator (model + SQL assertions) + human pass for the visual half |
| **D15** | [R2] Per-chip selection, Select All purity, cap, and deselect | For each of the five chips and the no-content group: 0, 1, 49, 50, 51 eligible tiles, Kept mixed in, Kept selections already consuming cap room, a chip change while selected, and a later page load | Multi-select and **Select All** work in every tag chip, including **All**; the fill is exactly the active chip's eligible non-Kept tiles in rendered order, capped at 50 total; the 51st manual check is refused; **Deselect All** appears only when the selection is complete and also clears Kept selections; Select All is disabled in the no-content group, in an empty chip, and in the loading/failed/blocked/interrupted states; 0 PhotoKit calls, 0 vault writes, 0 marker writes, no T1/T2, no identifier persistence; a chip change in select mode clears the selection and shows the shipped list-changed notice; the tag menu updates counts and leaves no stale selection. Tap/checkmark half → **NOT INSPECTABLE** by a bot | Simulator (pure selection-model fixtures) + human pass for the UI half |
| **D16** | [R2] Cleanup action scope and unchanged destructive path | Static scan of the Review surface plus a selection of N = 0, 1, 3, and 50; then run the existing T1/T2 path | No footer or bottom **Cleanup** entry and no fifth tab exist anywhere (static scan); the bar's trailing action reads **Review N…** with the live count, reads **Review 0…** and is disabled at 0, and is never labeled "Delete"; tapping it opens T1 with **exactly** the selected items and nothing off-chip; the review set equals the selection snapshot; C-DEL-1…7 are unchanged and visible: no per-item acknowledgement control, Kept status line where applicable, **Delete N screenshots…** enabled on T1 entry for a 1–50 reviewable batch, exactly one alert with the approved copy, exactly one `performChanges` with `deleteAssets`, Recently Deleted only, **Keep**/**Done**/**Cancel** and **Keep in Photos** perform 0 PhotoKit calls and 0 vault writes, and no control is labeled "Restore". Static checks and the 0-selection/marker half run here; the real deletion, the alert, and Recently Deleted are **NOT INSPECTABLE** by a bot | Simulator + static scan; T2/Recently Deleted half is human-run |

D1–D13 remain in force. Where D1, D9, or D12 say "**No text to review** filter" or "chip", read
the R2 no-content group reached from the **N have no text to review.** caption; the
reachability, unselectability, and count guarantees are unchanged. D9's "each filter" reads
"each of the five tag chips and the no-content group", and its fill order is the rendered order.
D10's first-page budget now covers the five chip counts as well (see §3.3 paging).

If a host cannot perform a tap-dependent check, record **NOT INSPECTABLE** with the reason; do
not substitute a code inspection for a runtime pass.

## 8. Rulings — resolved

The draft's open questions are resolved below. Each answer is a ruling, not a proposal. The
R1 items are **ruled**: Sentinel's 2026-12-14 review approved A-1…A-5 subject to R1-1…R1-9,
with A-3 in the individually selectable with Kept bulk rail form, and Atlas confirmed the cap.
Conditions live in the ruling report and §3.2/§3.3.

1. **Entry placement (Atlas).** Resolved: **Cleanup** action in the Review footer; no fifth tab,
   and the DEBUG `-initial-tab` contract is untouched. **Superseded by R2 (ruling 22):** the
   footer action is removed and cleanup becomes an action on the current selection in the
   select-mode bar. The "no fifth tab" and "`-initial-tab` untouched" parts stand.
2. **Batch cap (Atlas).** Resolved: **50**, matching export, enforced at selection and again
   before execution; the cap is visible and never a hidden limit.
3. **"Not useful" with no text and no card; card-linked unscored (Atlas, C-DEL-1).** Resolved:
   a screenshot with no non-whitespace OCR line and no non-empty card is excluded, because there
   is nothing to review. **R1 ruled and retires the scoring half**: a card or OCR content
   supplies the review content, and score is not a gate (A-2, ruling 15). The no-content
   exclusion stands.
4. **Card-linked asset that also has a Keep decision (Atlas).** Resolved: **Keep wins** as a
   bulk rail, not a hidden label gate. **R1 ruled**: a Kept screenshot is individually
   selectable by explicit tap only and is never bulk-selected (A-3, ruling 19); strict
   exclusion is the fallback if any Kept-rail condition cannot be proven.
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
    because it becomes false the moment the Cleanup row is tappable. **R2 retires both strings
    below** as well, because there is no footer entry and no "Cleanup" destination to name; the
    surface uses the approved browse footer pair in §3.3 instead (§8 ruling 22). The superseded
    replacement was, 88 characters:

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
    exists yet, so it must not be described as shipped. **R2 supersedes this pair: no footer
    entry exists, so neither candidate string is shipped.**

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

15. **[R1] ruled (Sentinel, C-DEL-1 A-1; R1-1/R1-2).** C0 is a Photos-style grid of **all
    indexed, reviewable** screenshots, not a two-section list of pre-labeled candidates. Any
    screenshot with at least one non-whitespace OCR line, or a saved card with a non-whitespace
    title/body or at least one non-empty field, is selectable; the decision label and the score
    are filters and badges only. The C4-9 tolerant readable-card path applies: a damaged card
    never aborts the read or count and never by itself creates eligibility; OCR plus a damaged
    card stays eligible through OCR. SQL and Swift use the same non-whitespace rule. Zero-content
    screenshots stay unselectable and are surfaced with a count and a **No text to review**
    filter. Rationale: the product owner asked for Photos parity, and the safety property is the
    mandatory per-item review (C-DEL-2), not the label. The two-section chrome is retired.

16. **[R1] ruled (Atlas).** The cap stays **50** and **Select All** fills it rather than
    replacing it: Select All checks the newest 50 eligible non-Kept tiles in the active filter,
    shows the shipped cap notice once, and changes nothing else. Existing Kept selections
    consume cap room. Atlas's alternatives, both rejected by Nova for this release: keep 50 but
    hide Select All (the owner explicitly asked for it), or raise the cap to 200 (weakens the
    blast radius for no measured benefit; export's 50 stays the house number). The cap is
    confirmed at 50; the fill order, Kept skip, and refusal of the next check stay.

17. **[R1] ruled (Sentinel, C-DEL-1 A-4; R1-4/R1-5).** **Select All** checks tiles only: in-memory
    selection, 0 PhotoKit calls, 0 vault writes, 0 marker writes, no
    T1/T2, no destructive alert, no new PhotoKit request or thumbnail export, and no identifier
    or content persistence or logging. It is disabled under the **No text to review** filter,
    when the filter holds no eligible non-Kept tile, while loading/scanning, in failed/blocked
    states, and with an interrupted marker present. It is driven by an exact filter-specific
    count and ordered set; a stale, unavailable, or failed read disables it and shows the
    failure state. It flips to **Deselect All** only when every eligible non-Kept tile in the
    filter is checked and the selection is complete; otherwise it stays **Select All**. No
    silent growth on later pages; every selected item must load for T1.

18. **[R1] (Nova, UX; no governance clause).** The pre-confirm back-out is **Keep** (plus
    **Done** and the tile checkmark), and it always performs 0 PhotoKit calls and 0 vault
    writes with no alert. The word *restore* never labels an in-app action before confirmation
    and appears only inside the approved Recently Deleted sentence. After confirmation there is
    no in-app recovery: the only path is Photos → Recently Deleted (ruling 5, C-DEL-4). A
    no-content or filtered-out screenshot is never deletable "anyway".

19. **[R1] ruled (Atlas + Sentinel, C-DEL-1 A-3; R1-3).** A screenshot marked **Keep** is
    selectable by an explicit tile tap only — never preselected, bulk-selected, selected by
    entering select mode or applying a filter, or restored from prior state. It counts toward
    the 50 cap and T2 count; T1 shows the exact Kept line before and independent of the Delete
    action, and no acknowledgement control exists (removed 2026-12-14). A decision change to or
    from `keep` unchecks the item, shows the list-changed notice, and rebuilds the batch.
    Atlas's "Keep wins over card linkage" ruling is preserved as a bulk-action rail
    instead of a label gate. Strict exclusion is the approved fallback if any Kept-rail
    condition cannot be implemented and proven; nothing else in R1 changes.

20. **[R1] (Nova, UX).** Order is newest first by creation date with a stable local-identifier
    tie-break, under every filter. No sort control, no search field, no date picker, no album
    scope, and no smart grouping inside C0. Filters are exactly **All**, **Not useful**, **In a
    card**, **No text to review**; they change the view and the Select All result, never
    eligibility. **R2 supersedes the chip set and the sort sentence** (ruling 22): the chips are
    the five tags, the sort menu is retained as view-only, and the no-content group is reached
    from the caption.

21. **[R1] (Nova, UX).** C0 pages: a first page of at most 200 tiles plus two counts, then
    keyset pages on scroll. A failed page keeps the loaded tiles and shows the failure line; it
    never renders an empty grid or drops the selection silently. Vera's ratified first-page
    budget (§9) is not loosened for the larger eligible set; the page size absorbs the cost.
    **[R2]** the counts are now the reviewable, saved-card, and four tag counts; the summed read
    is what D14/D10 measure.

22. **[R2] (Nova, UX; product-owner F6.12–F6.15).** The Review tab is the cleanup surface. A
    screenshot's tag is its review decision (**Keep** / **Needs a look** / **Not useful**) plus
    **Unreviewed**, and the tags are grouping chips in the fixed order **All · Unreviewed ·
    Keep · Needs a look · Not useful**, each showing its exact label and exact count, with
    **Unreviewed** as the permanent default. Grouping is newest-first inside every chip (A-5
    unchanged; the retained sort menu reorders the view only). Every chip supports multi-select
    and **Select All** with the unchanged 50-cap and every R1 guarantee; a chip change in select
    mode clears the selection and shows the shipped list-changed notice.
    There is **no footer or bottom Cleanup entry and no fifth tab**: cleanup is the select-mode
    bar's trailing action, labeled **Review N…**, disabled at 0, and it opens the existing
    text-review flow with exactly the selected items. C-DEL-1…7 are unchanged, and the
    zero-content set stays counted and reachable through the **N have no text to review.**
    caption after the **In a card** and no-content chips are retired. Tag changes remain
    available per item, in batch, and from the item screen; they update the counts and never
    delete. The "Keep" chip names a group; the **Keep** button and T1's **Keep in Photos** back
    out of a selection — VoiceOver distinguishes them, and if testing shows the collision costs a
    user a mistake, the chip renames to **Kept** on a later ruling.

23. **[R2] exact copy (Nova; authoritative for Iris and QA).** These strings ship verbatim; no
    paraphrase, no extra "Delete" label, no day count.

    | Element | Exact string |
    |---|---|
    | Tag chip 1 | **All** + one space + count, e.g. **All 124** |
    | Tag chip 2 (default) | **Unreviewed** + count, e.g. **Unreviewed 21** |
    | Tag chip 3 | **Keep** + count, e.g. **Keep 37** |
    | Tag chip 4 | **Needs a look** + count, e.g. **Needs a look 57** |
    | Tag chip 5 | **Not useful** + count, e.g. **Not useful 9** |
    | Counts | Plain decimal digits, no thousands separator; **0** renders in the chip |
    | Screen title / select mode | **Review** / **N Selected** (kept) |
    | Cleanup action, N ≥ 1 | **Review N…**, e.g. **Review 3…** (kept label, new role) |
    | Cleanup action, N = 0 (disabled) | **Review 0…**, dimmed; never hides, never says "Delete" |
    | Empty group title | **No screenshots here.** (existing) |
    | Empty group line | **Nothing matches this filter. Nothing was deleted.** (existing) |
    | Select-all / deselect-all | **Select All** / **Deselect All** (existing) |
    | Cap notice | **You can review up to 50 screenshots at a time.** (existing) |
    | Kept-skip notice | **Kept screenshots aren't selected in bulk. Tap one to review it.** (existing) |
    | Chip-change / list-changed notice | **This list changed. Review the screenshots again.** (existing) |
    | No-content entry | **N have no text to review.** (existing; **1 has …** for one) |
    | No-content group caption | **These have no text, so they can't be deleted here.** (existing) |
    | Tag badge in T1 / VoiceOver | **Kept**, **Needs a look**, **Not useful**, **Unreviewed**; **Not labeled** is retired |
    | Kept status line | **You marked this Keep. Deleting it removes it anyway.** (existing, unchanged) |
    | Back-out | **Keep**, **Done**, **Keep in Photos**, **Cancel** (existing, unchanged) |
    | Browse footer | **Nothing is deleted until you confirm.** + **Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them.** (existing) |
    | Entering the flow | No string at all: there is no footer entry to label |

    The **Cleanup** word survives only as the product's name for the act. It is not a button,
    a title, or a footer link in R2's surface. No string in R2 may contain "Delete" except the
    already-approved T1 **Delete N screenshots…**, T2 **Delete N screenshots?** / **Delete N
    Screenshots**, and the C2 failure lines.

## 9. Approval status, evidence, and model disclosure

**Approval status**

| Item | State | Authority |
|---|---|---|
| Phase 4 scope, C-DEL-1…7 | **APPROVED WITH CONDITIONS** at `f844cce`; C-DEL-1 amended verbatim by the R1 ruling at `18c8af7` (§6) | Sentinel |
| Phase 4 code, C4-1…C4-10 | **APPROVED**, merged `1c90ee3`; harness 895/895 at `6ecdaff` | Sentinel |
| Shipped C0 (two-class list) | Implemented and gated; this revision changes its model | Iris / Vera |
| R1 amendment (C-DEL-1 A-1…A-5) | **RULED**: APPROVED WITH CONDITIONS at `18c8af7`; A-3 in the individually selectable with Kept bulk rail form; R1-1…R1-9 bind implementation; request `b1b5cc1`, ruled text folded into §6/§3.2/§3.3/§7 | Sentinel |
| R1 Keep rail (A-3), Select All (A-4) | **RULED**: A-3 explicit-tap-only Kept rail with strict-exclusion fallback; A-4 bounded Select All (R1-3…R1-5) | Sentinel / Atlas |
| R1 grid chrome, copy, states, identifiers | Nova ruling, not a governance change; copy is authoritative for Iris | Nova |
| Cap value (50) | **Confirmed by Atlas**; fill semantics ruled (16) | Atlas |
| **R2 amendment (chips, per-chip selection, cleanup action)** | **SPEC ONLY, authored 2026-12-14**; requirements F6.12–F6.15 are the product owner's; §3.1/§3.3/§3.4/§3.7/§3.8/§4/§5/§6/§7 amended. Governance cadence is **dormant until final product sign-off** (`AGENTS.md`, 2026-12-14): no interim Sentinel review, and the final sign-off covers this diff. Atlas enforces the guards mechanically on merge; nothing here weakens C-DEL-1…7 | Nova (author) / Atlas (merge guards) |
| **R2 exact copy list** | **Ruled** by Nova (ruling 23); authoritative for Iris and QA; no screenshot exists | Nova |
| **Per-item acknowledgement removal (T1)** | **RULED** by the product owner 2026-12-14; §3.4/§3.7/§3.8/§4/§6/§7 amended, no acknowledgement control remains, Delete enabled on T1 entry; T2 alert, the iOS confirmation, Keep/back-out, Recently Deleted-only, the 50-cap, `.limited` blocking, and the marker/reconciliation rules are unchanged | Product owner / Nova |
| **R2 chip rename (Keep chip vs Keep button)** | **Open** for the product owner; current ruling keeps **Keep** and disambiguates verbally; fallback rename to **Kept** | Product owner / Nova |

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
- Tap-dependent checks (D4, D7, D9's UI half, D11, and every checkmark/notice assertion) are
  **NOT INSPECTABLE** by bots on this host; they need a human-run simulator or device pass. Do
  not report them as passes.
- No PhotoKit deletion has been run. Any device deletion still needs explicit user approval on a
  synthetic library (C-DEL-5/C-DEL-6 evidence rules), independent of this revision.
- **[R2] No R2 UI exists.** No tag chip, chip count, per-chip Select All, cleanup action, or
  removed footer entry exists in code for this revision; §3.8's chip row is a **MODEL**, not a
  screenshot, and no screen of R2 has been visually verified. The shipped R1 gate evidence
  (harness 1040/1040, sim 23/23, seven synthetic preview screens, C0 realistic p50 44.9 /
  p95 46.7 ms) describes the R1 surface and is **not** evidence for R2.
- **[R2] No R2 latency evidence.** Five chip counts replace two counts, so the first-page
  budget must be re-measured before R2 is called performant; D14/D10 own that number.
- **[R2] Source fact, not a claim:** the shipped `CleanupCopy.decisionLabel` maps `review` and
  no-decision both to "Not labeled" (`ios/ScreenshotVault/Data/Cleanup.swift`). R2 splits that
  single string into **Needs a look** and **Unreviewed**, which changes visible copy and any
  harness string equality assertion. It changes no behavior. No screenshot of the new wording
  exists.

**Model disclosure.** Deletion is the most destructive feature in the product. The original
spec took the most conservative reading everywhere; R1 keeps every one of those rails that
still protects a screenshot — per-item text review, one alert, Recently Deleted only, no purge,
no in-app undo, no background or automatic action, aggregate-only evidence, one
`performChanges` per batch — and moves the gate from "the user already labeled it" to "the user
has read its text". The 50-cap, the Kept bulk skip, and the per-item text review are what keep a
Photos-like grid from becoming a mass-delete surface. R2 adds no new destructive surface: it
groups the same screenshots by their existing tag, keeps the same selection model and cap, and
moves the entry point from a footer row onto the selection, so the distance between "I can see
these" and "these get deleted" does not shrink — T1's per-item review is still the wall.

**Next owner:** going to the product owner first for the **Keep** chip wording decision (ruling
22's open item; fallback rename to **Kept**). Then Iris implements the chips, per-chip selection,
and the cleanup action against §3.3/§3.7 and ruling 23's verbatim copy; Vera runs D1–D16 with
synthetic fixtures and aggregate-only evidence; Sentinel is dormant until final product sign-off,
whose review covers this diff (so R2 needs no interim governance review, but any guardrail
change inside it is still a stop-and-ask). No production code, schema change, new gate key, or
new permission may land from this revision, and any device deletion still needs explicit user
approval on a synthetic library.

## Addendum (2026-12-15): Library search selection seeds Cleanup

The Library search card grid's Select mode exposes **Delete** in its bottom bar. It passes
the ordered selected IDs into `CleanupView(seededIDs:)`, which hydrates live candidates,
rejects missing or zero-content items, and opens the same T1 **Review N before deleting**
sheet (text review per item, single confirm alert, iOS system dialog, Recently Deleted
only, no in-app undo). Selection is in-memory; changing the query clears it. C-DEL-1…7,
the 50-cap, `.limited` blocking, the one `performChanges` site, schema, and gate keys are
unchanged. See `docs/specs/search-ux.md` §16.
