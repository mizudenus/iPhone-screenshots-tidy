# Phase 4 R1 scope review — C-DEL-1 amendment and Select All

| Field | Value |
|---|---|
| Date | 2026-12-14 |
| Owner | Sentinel · Data Governance Officer |
| Requested by | Atlas |
| Spec under review | Nova `b1b5cc1` (`docs/specs/phase4.md`), base `bbd727e`; main `bbd727e` |
| Prior binding scope | `reports/governance/phase4-scope-review-2026-12-13.md` (canonical C-DEL-1…7), merged `f844cce` |
| Prior code verdict | C4-1…C4-10 **APPROVED** at `6ecdaff`; Phase 4 merged `1c90ee3` |
**Verdict:** **APPROVED WITH CONDITIONS** — A-1, A-2, A-3, A-4, and A-5 are approved subject to R1-1…R1-9. A-3 is approved in the **individually selectable with a Kept bulk rail** form; strict exclusion remains the required fallback if any Kept rail cannot be met. Canonical C-DEL-1 **must** be amended by Nova with the exact text in §7 before Iris implements. This review authorizes no deletion, no device run, and no new permission, network, background mode, schema, or gate key.

## 1. Scope and evidence

- `b1b5cc1` is one commit and one file: `docs/specs/phase4.md`, +455/−147. No `ios/**`, `Info.plist`, entitlement, background mode, schema migration, gate key, network API, or `performChanges` change is in the commit.
- `git show --stat b1b5cc1` confirms the one-file scope. `git grep` over `ios/**` finds no R1 Select All implementation; only shipped comments describe the old no-Select-All rule. There is no R1 code to build or run.
- No PhotoKit deletion was run. I did not open the Photos database, the vault SQLite database, screenshots, or any real-library content. No runtime gate is claimed. This is a spec-scope ruling, not code-scope approval.
- Evidence here is aggregate and repo-relative only; no filename, OCR text, card content, asset identifier, PhotoKit identifier, path, or device identifier is recorded.

## 2. Rulings A-1…A-5

### A-1 — Candidate classes: indexed and reviewable

**Ruling: APPROVED WITH CONDITIONS.**

The shift from label-gated candidates to **indexed and reviewable** is acceptable because the safety property was never the label. C-DEL-2 still requires the user to read each selected item's own OCR lines and/or saved card and switch **I reviewed this**; C-DEL-4 still requires one explicit destructive confirmation; C-DEL-6 and C-DEL-7 still govern the marker and row removal. A decision label cannot substitute for that review, and broadening the candidate set does not relax it.

Conditions:

- **Reviewable content means non-whitespace content.** At least one OCR line with non-whitespace text, or a saved card with a non-whitespace title/body or at least one non-empty field. A row or card that exists but carries only whitespace is not reviewable and cannot make an asset eligible.
- **Use the tolerant readable-card path (C4-9).** A damaged card must not abort the candidate read or its count, must not by itself create eligibility, and must not make an asset appear reviewable when it has no OCR content. An asset with OCR lines and a damaged card remains eligible through its OCR; an asset whose only card is damaged is zero-content. The strict card screen may continue to surface damage.
- **One content rule.** The SQL candidate/content count and the Swift eligibility/content read must express the same non-whitespace rule (C4-6). A row counted as eligible must be reviewable in T1; a row that T1 would block must not be counted or selectable.
- **Zero-content is excluded, not hidden.** Zero-content assets remain unselectable in every state and are surfaced by the count and **No text to review** filter under R1-2.
- **No schema shortcut.** The broadened read must be paged and counted in SQL; it must not load the whole library. Any proposed new index or schema change is a separate Sentinel review, not implied by A-1.

The product ask is “any screenshot selectable.” The approved rule is **any text-reviewable screenshot selectable**. A zero-content screenshot cannot satisfy C-DEL-2 and therefore cannot be deleted through this flow; the app must say so rather than imply otherwise.

### A-2 — Unscored assets are ordinary candidates

**Ruling: APPROVED.**

Scoring is a retrieval ranking aid, not a deletion gate. Retiring the unscored-only exclusion and the “held until scoring” hold is safe because a card or OCR line already supplies the review content. The score must not become an implicit gate in the other direction either:

- No score-based eligibility, auto-selection, bulk fill, ordering, or destructive action. A missing or stale score never blocks a reviewable screenshot and never enables a non-reviewable one.
- Decision and score remain filters/badges only; they do not reorder the grid (A-5).
- No score, confidence number, or score-derived identifier appears in cleanup evidence, logs, or the T1 destructive context.

### A-3 — Keep-marked screenshots: individually selectable, never bulk

**Ruling: APPROVED WITH CONDITIONS — individually selectable with the Kept rail. Strict exclusion is the fallback.**

The safer default in a destructive flow is to respect an explicit Keep decision absolutely. I am allowing the individually selectable form because the deletion path remains fully explicit: the user must tap the Kept tile, read its own text/card in T1, see an unambiguous Kept warning, turn on **I reviewed this**, and then confirm the single destructive alert. Select All and every bulk fill skip it. That is a genuine per-item override, not a label bypass. It also preserves Atlas’s “Keep wins” intent as a bulk-action rail rather than a hidden eligibility gate.

The conditions are mandatory. If any one cannot be implemented and proven, A-3 falls back to **Kept stays entirely excluded** before ship:

- A Kept tile is selectable **only** by an explicit tile tap in select mode. It is never preselected, never selected by Select All or any bulk fill, never selected by entering select mode, never selected by applying/removing a filter, and never restored from prior state.
- T1 shows the exact status line **You marked this Keep. Deleting it removes it anyway.** for every Kept item in the batch, before and independent of the acknowledgement. It must not be collapsed, hidden behind a disclosure, or replaced by a generic label. **I reviewed this** starts off.
- A Kept item counts toward the 50 cap and toward the T2 count. T2 copy is unchanged; there is no special “permanent” variant, no extra destructive alert, and no in-app undo.
- If an item’s decision changes to or from `keep` while it is selected, the item is unchecked, its acknowledgement is cleared, and the shipped list-changed notice is shown; the batch is rebuilt before T2.
- No bulk action may sweep a Kept item. **Deselect All** may clear a Kept selection because that is non-destructive.
- The Kept status line and the Kept badge must be available to VoiceOver as text, not color alone.

If the team wants the simpler absolute rail, strict exclusion is approved without further review. It is not a blocker to choose the stricter option.

### A-4 — Select All: bounded UI action

**Ruling: APPROVED WITH CONDITIONS.**

Select All is safe only as a selection-only UI action. It must never become a bulk-delete shortcut, a pre-acknowledgement, or a hidden content read that leaks into evidence. The 50-cap stays; Select All fills the cap, it does not create a new cap. Atlas ruling 16 is confirmed, and Atlas ruling 17 is confirmed subject to R1-4 and R1-5.

Conditions:

- Select All and Deselect All mutate only in-memory selection and in-memory acknowledgements. They perform **0 PhotoKit calls, 0 vault writes, 0 marker writes**, open no T1/T2, show no destructive alert, and persist/log no identifiers or content.
- Select All must not trigger a new PhotoKit request, permission prompt, or thumbnail export. Existing visible-tile thumbnail loading may continue; Select All itself is not a fetch trigger.
- It selects at most 50 total eligible non-Kept tiles, in the active filter’s display order, newest first with the stable tie-break. If the current selection already contains Kept items, those count toward the 50; Select All fills only the remaining room and must not exceed 50.
- It is disabled under **No text to review**, when the active filter holds no eligible non-Kept tile, while loading/scanning, in the failed/blocked states, and while an interrupted marker is present. The next manual check past 50 is refused with the shipped cap notice.
- The cap notice and the skipped-Kept notice appear once per attempt when applicable. The button flips to **Deselect All** only when every eligible non-Kept tile in the active filter is checked and the selection is complete; otherwise it stays **Select All**.
- **Exact counts, not guesses.** Select All must be driven by an exact filter-specific eligible count and ordered set. A local vault read may be used to compute that set; that is not a vault write. If the count/order is stale, unavailable, or the page read failed, Select All is disabled and the failure state is shown. It must not select a partial or guessed set and call it complete.
- **No silent growth.** Loading a later page after Select All must not silently add selections. If tiles become ineligible, disappear, or change content, uncheck them, clear their acknowledgements, and show the list-changed notice.
- **Selected items must be reviewable.** Every selected item must be loadable for T1 before Review N… is enabled. If a selected item cannot be loaded, remove it from the selection or fail visibly; never carry an unreadable item into T2.
- The accessibility tree should expose each tile’s selected/unselected state and the selected count so D9’s state assertions are not purely visual. The fill algorithm should be a pure, unit-testable function over ordered tile descriptors (content, decision, display order) so it can be proven without taps.

### A-5 — Ordering

**Ruling: APPROVED.**

Newest-first by screenshot creation date descending, with a stable local-identifier tie-break, is the shipped order and remains safe. Conditions:

- Decision, score, card state, and Kept state never reorder the grid; they only filter or badge it.
- The keyset pagination must use the same total order, so scrolling cannot duplicate or skip a tile.
- The local identifier is internal only. It must never be displayed, logged, written to evidence, or used as a filename. No sort control is added.

## 3. Extra questions

### 3.1 A-3 ruling

Answered in §2: **individually selectable with the Kept rail, conditions mandatory, strict exclusion as fallback.** This is the only point where the product-parity ask and the “Keep wins” ruling conflict; the resolution keeps Keep authoritative for every bulk action while allowing a deliberate, reviewed, single-item override.

### 3.2 Select All as a bounded UI action

Yes, provided R1-4 and R1-5 are met. “Checks tiles only” permits local reads needed to compute the exact eligible set and counts, but it forbids PhotoKit, vault writes, marker writes, T1/T2, a destructive alert, and any persistence or logging of identifiers. Select All is a selection action, not a review acknowledgement: never pre-toggle **I reviewed this**, never enable Review N… for unreviewed items, and never reduce the T2 requirement.

### 3.3 Is zero-content exclusion plus the filter sufficient?

**Yes for this reviewed-deletion flow, with conditions.** A screenshot with no non-whitespace OCR text and no non-empty saved card cannot satisfy C-DEL-2, so it is not deletable here. The app must make that exclusion explicit, not silent:

- The no-content count is visible whenever it is greater than zero and the grid is visible; the **No text to review** chip remains reachable.
- Zero-content tiles never show a checkmark, are never selectable by any route, and are never included in Select All.
- The no-content-only state is distinct from an empty vault, a filtered-empty view, a failed read, and an interrupted marker. A failed or unreadable content read must render the failure/partial state, never “no text” and never “nothing to clean up.”
- The copy says these cannot be deleted **here**; it must not claim they cannot be deleted in Photos or that they are protected forever.
- A legacy zero-content row that reaches T1 is blocked with the exact block copy and cannot reach T2.

This is sufficient because the excluded class is definitionally unreviewable, and the count/filter prevents it from disappearing silently. It is not sufficient if the count is computed by a full-library load, if a read failure is misclassified as zero-content, or if a zero-content tile can be selected through any back door.

### 3.4 Are D9–D12 the right runtime evidence set?

They are the right surface but **not sufficient as written**. Keep D9–D12 and amend them as follows; add D13 for the C4-9 regression under the broadened read.

- **D9 (Select All/cap).** Add pure selection-model tests for 0, 1, 49, 50, and 51 eligible items; Kept mixed in; no-content mixed in; a selection that already contains Kept items consuming cap room; each filter; a filter change while selected; and a later page load. Assert at most 50 total, exact newest-first fill, no Kept bulk selection, no silent growth, exact notice counts, Deselect All only when complete, 51st manual refusal, and 0 PhotoKit/vault/marker actions. The UI checkmark/notice half remains tap-dependent and **NOT INSPECTABLE by a bot** unless the state is readable from the accessibility tree.
- **D10 (paging/order/budget).** Add exact filter-specific count correctness; first page ≤200; stable total order with equal creation dates; no duplicate or skipped tile across pages; a failed page or failed count read preserves loaded tiles and selection and disables Select All rather than rendering an empty grid; first-page-plus-counts p95 ≤500 ms / p50 ≤250 ms on the synthetic 14,979-row vault. Page-size reduction is the remedy, not budget loosening.
- **D11 (Keep/back-out).** Add the Kept path: explicit tap selects, T1 shows the exact Kept line, ack is required, and Delete stays disabled until it is on. Keep, Done, and leaving select mode clear selection and acks with 0 PhotoKit / 0 vault / 0 marker / no alert; T1 Cancel retains them for the session. No control is labeled “Restore.” Tap-dependent → **NOT INSPECTABLE** by a bot.
- **D12 (zero-content/states).** Add the no-content-only state, a failed-read state that is not mislabeled as zero-content, exact count visibility, unselectable tiles with no checkmark, disabled Select All under the no-content filter, and the legacy T1 block. Verify empty, filter-empty, no-content-only, failed, blocked-scan, blocked-access, and blocked-interrupted are seven distinct renderings and none says “nothing to clean up” for a failed read.
- **D13 (damaged-card candidate parity — new).** Synthetic fixtures with malformed `fields_json`, an unknown card kind, and an unreadable timestamp. Assert: a damaged card alone is zero-content and unselectable; OCR plus a damaged card is eligible through OCR; the candidate count and Swift content rule agree; the candidate read does not abort; the strict card screen still throws; no damaged row is counted as content. Aggregate counts only.

### 3.5 Must canonical C-DEL-1 be amended by Nova before implementation?

**Yes.** A-1 and A-4 change C-DEL-1’s candidate classes and its “no Select All” clause. A ruling report alone would leave the canonical spec contradicting the approved behavior, and the spec itself says the canonical text remains binding until amended. Nova must replace canonical C-DEL-1 in `docs/specs/phase4.md` §6 with the exact paragraph in §7, update §3.2/§6.8 to ruled, and update the §9 approval table. Until that edit lands, the shipped two-class flow remains the only approved behavior and Iris must not implement R1.

## 4. Conditions Iris must satisfy

**R1-1 — Candidate/content rule.** Use the C4-9 tolerant readable-card path; non-whitespace OCR or non-empty card content only; damaged card alone is zero-content; OCR plus damaged card is eligible via OCR; SQL count and Swift content rule agree; strict card screen unchanged.

**R1-2 — Zero-content disclosure.** Visible count when >0; filter reachable; zero-content tiles unselectable and excluded from Select All; T1 legacy block; failed/unreadable read is never classified as zero-content; no “nothing to clean up” for a failed read.

**R1-3 — Kept rail.** Explicit tile tap only; never bulk/preselected/filter/entry/restore; exact Kept line in T1 before and independent of ack; ack off by default; counts toward cap and T2; decision changes uncheck and rebuild; fallback to strict exclusion if not provable.

**R1-4 — Select All purity.** In-memory selection/acks only; 0 PhotoKit, 0 vault writes, 0 marker writes, no T1/T2, no destructive alert, no new fetch trigger, no identifier/content persistence or logging.

**R1-5 — Select All determinism.** At most 50 total; exact filter-specific count and order; newest-first fill; Kept skipped; existing Kept selections consume cap; disabled under no-content/empty/loading/failed/blocked; 51st manual refused; no silent growth on later pages; selected items loadable for T1; pure unit-testable fill function; accessibility state exposed if possible.

**R1-6 — Paging, ordering, and filter changes.** First page ≤200; keyset `(created_at, id)` total order; no duplicates/skips; exact counts; failed page/count preserves loaded tiles and selection; no empty grid; no full-library load; no new schema/index without Sentinel review; internal identifier never displayed/logged/evidence. **Filter change while in select mode must either clear selection and acks with the list-changed notice (preferred) or preserve them with an aggregate off-filter count and full T1/T2 inclusion; selected items must never be hidden from review.** No silent hidden deletion.

**R1-7 — Review and confirmation unchanged.** Every selected item, including Kept and newly eligible items, requires its own OCR/card review and **I reviewed this** before Delete enables. One alert, exact C-DEL-4 copy, Recently Deleted only, one `performChanges`, marker/reconciliation, row removal, and no automatic/scheduled/background deletion remain unchanged. No in-app restore or “Restore” label; “restore” appears only in the approved Recently Deleted sentence. Keep/Done/leaving select mode are 0 PhotoKit / 0 vault / 0 marker and no alert.

**R1-8 — Evidence.** D9–D13 run aggregate-only; no filename, OCR text, card content, asset/PhotoKit identifier, path, or thumbnail export; gate remains exactly 20 keys; no DEBUG deletion probe key. Tap-dependent checks are **NOT INSPECTABLE** by a bot and must not be reported as passes. UI screenshots use synthetic fixtures only; real-library and Recently Deleted screens are not evidence.

**R1-9 — Canonical amendment and change control.** Nova replaces C-DEL-1 with the §7 paragraph and updates the status/approval tables before Iris implements. Any change to permission, network, PhotoKit mutation, schema/index, evidence, or the destructive copy voids this ruling and requires Sentinel review before integration. No device deletion is authorized by this review; a device deletion run still requires explicit user approval on a synthetic library.

## 5. Safety table confirmation

The R1 safety rows are consistent with C-DEL-1…7 once R1-1…R1-9 are applied: Keep/Done/leaving are silent and non-mutating; Select All is bounded and non-mutating; Kept is explicit-tap only; no-content is unselectable; grid failure preserves state; grid changes clear stale selection; interrupted marker blocks the grid; vault cleanup failure keeps the marker; app kill uses the C-DEL-6 marker; iCloud-only failure is stayed with no network path. No row weakens C-DEL-4 or C-DEL-7.

## 6. NOT INSPECTABLE

No R1 code exists. Therefore the following are **NOT INSPECTABLE** and no runtime pass is claimed: the real tap path; Select All checkmark/notice behavior; filter-change behavior; Kept T1 status and ack; Keep/Done/leaving; T1 Cancel; T2 confirmation; any PhotoKit deletion; Recently Deleted placement; VoiceOver; Dynamic Type; device latency and frame pacing; any real-library content. I did not open screenshots, the Photos database, or the vault SQLite database, and I ran no deletion.

## 7. Exact replacement for canonical C-DEL-1

Nova must replace the canonical C-DEL-1 block in `docs/specs/phase4.md` §6 with this text (and mark §3.2/§6.8 as ruled, not pending):

> ### C-DEL-1 — Confirmed selection only
>
> Deletion is user-initiated and batch-confirmed only. Eligible assets are indexed screenshots with reviewable content: at least one OCR line containing non-whitespace text, or a saved card with a non-whitespace title or body or at least one non-empty field, using the tolerant readable-card path so a damaged card never aborts the candidate read and never by itself creates eligibility. Decision (`keep`, `review`, `discard`, or none) and usefulness score are never eligibility gates; they are filters and badges only. Zero-content assets — no OCR line with non-whitespace text and no non-empty saved card — are never eligible or selectable, are surfaced with an aggregate count and a **No text to review** filter, and are blocked in T1 if a legacy row reaches it. A Kept asset is selectable only by an explicit tile tap; Select All and every bulk fill skip it; T1 shows the Kept status line and still requires the per-item **I reviewed this** acknowledgement. Cap 50 at selection and execution. **Select All** is permitted only as the bounded UI action in §3.3: it selects at most the 50 newest eligible non-Kept tiles in the active filter's display order, shows the cap notice once, is disabled under the **No text to review** filter and when no eligible non-Kept tile exists, never opens T1/T2, never calls PhotoKit, never writes the marker, and never persists identifiers. The next manual check past 50 is refused. No hidden per-day limit and no per-asset delete from Library, Search, or detail. One destructive batch at a time; C0 is not dismissible while a batch exists; no automatic, scheduled, background, timer, launch, scan, capture, or score-driven deletion. One explicit destructive confirmation; exactly one `PHPhotoLibrary.performChanges` with `deleteAssets` per confirmed batch. A user-initiated Try Again for stayed items is a new confirmed batch; it is never automatic.

Ordering remains §3.2/§3.3: newest first by creation date descending, stable local-identifier tie-break, with the identifier internal only.

## 8. Merge eligibility and next owner

**Nova:** amend C-DEL-1 with §7, mark R1 ruled in §3.2/§6.8/§9, and keep the exact copy strings. **Iris:** implement only after the amendment; satisfy R1-1…R1-9; no new schema/index, permission, entitlement, background mode, or network without Sentinel review. **Vera:** run D9–D13 with aggregate-only evidence; label tap-dependent checks NOT INSPECTABLE; no device deletion without explicit user approval on a synthetic library. **Atlas:** integrate the spec update; do not treat this report as code-scope approval. Sentinel did not modify `ios/**`, `docs/specs/**`, `AGENTS.md`, or `DEV_PLAN.md`, did not run deletion, and did not merge to `main`.
