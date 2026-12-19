# Search UX — Phase 1 specification

Owner: Nova · Status: draft for Iris (implementation) and Vera (acceptance) · Date: 2026-12-12
Scope: the Search tab only. Library, detail, capture, review, and cleanup have their own specs.

**Amendment (2026-12-15, product-owner direction; Atlas recorded it while Nova is dormant):**
the separate Search tab is retired. Search is the system search bar inside the **Library** tab
(`.searchable`, same prompt **Search text inside screenshots**); the states, copy,
identifiers, result rows, and the single settled VoiceOver announcement are unchanged.
Where this spec says "Scan tab", read **Scan sheet** (opened from the Library status pill or
**View scan**); **Open Library** now clears/switches within Library. The S0 examples chip row
is retired with the tab.

## 1. Purpose

Search is the product's proof. A user must be able to type a word they remember seeing in a
screenshot and get that screenshot back, with the matching text visible and the result count
honest. Search is read-only: it finds screenshots; it never deletes, exports, or uploads.

Product claim we are allowed to make: this app scans screenshots itself and searches its own
on-device index. We do not claim how Apple Photos behaves in general. We may cite only the
known case recorded in `DEV_PLAN.md` §2.2: a text search in Apple Photos did not return
screenshots in which "Duolingo" was visibly present.

## 2. Non-goals

- No deletion, swipe actions, context menus, or "clean up" affordances from search results.
- No sharing, export, copy-all, or upload from search in Phase 1 (open a result to see text).
- No analytics, telemetry, query logging, or persisted search history.
- No source-app classifier in Phase 1 (no `source_app` data exists yet). The row reserves space
  for it; the chip and its confidence rules ship in Phase 2.
- No semantic search, filters, date ranges, or pagination in Phase 1.

## 3. What search covers

- Searches OCR line text only, not filenames, tags, or dates.
- Index lookup order (existing engine behavior): FTS5 word/prefix → trigram substring (≥3
  characters) → `LIKE` fallback. Single characters and CJK terms are expected to work.
- Results are grouped by screenshot; ordering is relevance (bm25), then line order. Not date.
- Maximum 50 results per query in Phase 1. The UI must say so rather than silently truncating.

## 4. Screen map

Search lives in the middle tab between Library and Scan. One screen, six mutually exclusive
states, plus a persistent search field and optional footers.

| # | State | Trigger | Primary content |
|---|---|---|---|
| S0 | Empty query | Field empty (also after relaunch) | Prompt + curated examples + provenance |
| S1 | First search loading | Non-empty query, no prior results | Centered progress + label |
| S2 | Refining | Query changed while results are shown | Previous results stay, inline progress |
| S3 | Results | ≥1 hit | Count header, rows, optional footers |
| S4 | No matches | Search completed, 0 hits | Explanation + next actions |
| S5 | Search failed | Database read error | Error + retry + reassurance |

Rules that apply to all states:

- The search field is always visible and editable; it is never disabled.
- Never show S4 for a failed read. Failure and emptiness are different messages.
- Never block search on indexing. If the scan is still running, show S3/S4 with a
  partial-index footer (S3f) so a zero result is not read as "you never saved this".
- Debounce input by 180 ms (current behavior) and cancel the previous query.
- Do not clear S3 while a refinement is in flight (see §6.2).

## 5. Wireframe — MODEL, not shipped

The layout below is a design model. It is not a screenshot of the app and does not describe
verified behavior. A real simulator screenshot is still required before this spec is called
implemented (see §11).

```
┌────────────────────────────────────────────┐
│ Search                            [field]  │  navigation title + searchable field
├────────────────────────────────────────────┤
│ 23 screenshots                             │  header: count, not a filter
│ ┌────┐  12 Dec 2026                        │  metadata row (no filename)
│ │thumb│ Lesson complete · +10 XP · 3 day…  │  snippet, match bold + tinted
│ │52×72│ 3 matching lines                    │  secondary detail (only when >1)
│ └────┘                                     │
│ ┌────┐  11 Dec 2026                        │
│ │thumb│ …continue your Duolingo streak…    │
│ └────┘                                     │
│                                            │
│ Matches come from this iPhone's own index  │  provenance footer (caption)
└────────────────────────────────────────────┘
        Library          Search          Scan
```

Row anatomy, left to right: thumbnail (fixed 52×72 pt, corner radius 7, clipped), then a
vertical stack: metadata line, snippet (up to 3 lines at default type), match-count line.
The whole row is one `NavigationLink` to the screenshot detail. No trailing controls.

## 6. State specifications

### 6.1 S0 — Empty query

Content, centered, on the grouped background:

- Icon `text.magnifyingglass`, 44 pt, secondary.
- Title: **Search what you see**
- Body: **Every scanned screenshot is searched on this iPhone, in its own on-device index.**
- Section label: **Try a search**
- Chips (capsules, ≥44 pt tall): `duolingo`, `streak`, `XP`, `知识库`, `order`, `18 min`.
  Tapping a chip fills the field and runs the search. Chips are static; they are not
  personalized from history.
- Provenance caption under the chips: **Apple Photos search is not involved. Nothing leaves
  this iPhone.**

No spinner, no results header, no partial-index footer in S0.

### 6.2 S1 / S2 — Loading

- S1 (no results yet): centered `ProgressView` with the label **Searching indexed text…**.
  Show only if the query is still running after 150 ms; a fast search should not flash a
  spinner.
- S2 (results already on screen): keep S3 visible. Replace the count in the header with
  **Searching…** and show a small inline `ProgressView` at the trailing edge of the header.
  Do not blank the list; do not drop scroll position.
- Never show a skeleton grid. There is no layout shift between S2 and S3.

### 6.3 S3 — Results

Header (exact strings, pluralized in code, localized later):
- 1 hit: **1 screenshot**
- 2–49 hits: **N screenshots**
- 50 hits (cap reached): **50+ screenshots**

Each row:
1. Thumbnail from the local thumbnail store; decorative for VoiceOver.
2. Metadata line: creation date, abbreviated (`12 Dec 2026`), secondary caption. No filename.
3. Snippet: whitespace-collapsed OCR text, 180 characters max, windowed so the first match
   appears near the start (existing `snippet` behavior). Up to 3 lines; truncate with an
   ellipsis, never mid-word if avoidable.
4. If the screenshot has more than one matching line: **N matching lines** in caption2.

Footers, only when applicable, rendered below the last row, never as a section header:
- Provenance (always in S3): **Matches come from this iPhone's own index.** caption.
- Partial index (S3f), when `stats.pending > 0`:
  **Still scanning — N screenshots aren't searchable yet.** with a **View scan** button that
  opens the Scan sheet (2026-12-15 amendment). N is a count only.

Empty-result and failure states never render the results header.

### 6.4 S4 — No matches

- Title: **No text matches**
- Body: **No indexed screenshot contains “{query}”. If you can see this text in a screenshot,
  it may not be scanned yet.**
- Primary action: **Open Library** (switches to the Library tab; retry/re-index lives there).
- Secondary action: **Search again** (re-runs the same query; useful after a scan finishes).
- If `stats.pending > 0`, insert: **N screenshots are still waiting to be scanned.**
- If the query is 1–2 characters, add: **Short terms match more loosely; try a full word.**

Copy must not say or imply "Apple Photos fails at this." Use only the scoped known-case line
(§7) elsewhere.

### 6.5 S5 — Search failed

Triggered by a database read error (today `AppModel.search` swallows the error and yields an
empty list — see §10, delta 1).

- Title: **Search is unavailable**
- Body: **The on-device index couldn't be read. Your screenshots and text are unchanged.**
- Primary action: **Try Again** (re-runs the query).
- Footnote: **Search runs locally; nothing was uploaded.**
- Do not include the thrown error string, the query, or any filename in the UI or logs.
- If the database failed to open at launch, S5 is the default state for every query, and the
  Scan sheet / Library status pill owns the repair path (2026-12-15 amendment).

## 7. The Duolingo proof-of-value story

Where it appears:
1. In S0, the first chip is `duolingo`, so the proof is one tap from a cold start.
2. In S3, the header count plus per-row highlights make the hit set auditable at a glance.
3. In S4 only, one scoped sentence may explain the wedge. Approved wording:

   > **Known case:** a text search in Apple Photos didn't return screenshots where the word
   > “Duolingo” was visible. This app reads the screenshots itself.

Rules:
- Never generalize to "Apple Photos can't search screenshots" or "Apple Photos misses text."
  We have one documented case, not a product claim about another app.
- Never hardcode the gate count (e.g. "we found all 23") in the app. Counts come from the
  user's index at runtime.
- When the query is `duolingo` and hits exist, the header count is the evidence: if the known
  set is fully indexed, the count matches the set. Do not add a special "proof" badge.
- Highlight every occurrence of every query token, including prefix matches (`duol` →
  **duol**ingo), so the match is visible without opening the screenshot.

## 8. Highlight rules

- Tokenize the query on whitespace; highlight every token, case- and diacritic-insensitively,
  as a prefix where the token is 2+ characters.
- Style: semibold + accent color, plus underline. Color alone is not sufficient.
- Do not highlight inside the metadata line or the provenance footer.
- Highlight only what is displayed; do not re-render OCR boxes on the row.
- If no token is found in the snippet (fallback match from trigram/LIKE), show the snippet
  unhighlighted and keep the row visible. Do not hide a hit because highlighting failed.

## 9. Source-app confidence (Phase 2, specified now)

No source-app data exists in Phase 1. The metadata line reserves one trailing slot so adding
the chip is a layout no-op.

- High confidence (≥ 0.80): chip **Likely Duolingo** (neutral tint).
- Medium confidence (0.50–0.79): chip **Maybe Duolingo** (dashed border, secondary tint).
- Low/none (< 0.50): no chip. Absence must not read as "not Duolingo."
- The guess is a label, never a fact: the word "Likely"/"Maybe" is always present.
- Correction: tapping the chip opens a small sheet with **Yes, that's right**, **Choose app…**,
  **Not now**. Corrections are local, authoritative, and override future guesses for that app.
- VoiceOver: "Source app guess: Duolingo, likely. Double-tap to change."
- Chips never replace OCR matching; a source-app match alone may appear only if the engine
  records it with a reason (Phase 2 retrieval change, Echo review).

## 10. Implementation deltas from today's code

Read from `ios/ScreenshotVault/Features/SearchView.swift` and `App/AppModel.swift` at base
`bd5a73c` (source inspection, not a runtime claim). Iris owns these changes.

1. **Failure is invisible.** `AppModel.search` catches and sets `hits = []`; S4 is shown for a
   database error. Add a published failure (message-free), render S5, retry.
2. **Refinement blanks the list.** `isSearching` takes over the whole view. Keep S3 during
   refinement and show inline progress (S2).
3. **Highlight is partial.** Only the first whitespace token is highlighted, and only exact
   substring (no prefix). Highlight all tokens and prefixes; add underline.
4. **Filename is the metadata line.** Replace with creation date; do not expose filenames in
   accessibility labels. Reserve the chip slot for Phase 2.
5. **The 50-result cap is silent.** Emit **50+ screenshots** when the cap is reached.
6. **No partial-index notice.** Add S3f using `stats.pending`.
7. **Zero-result copy overreaches.** Current text says Apple Photos search "is not used here"
   and to re-index; keep the re-index path but use the scoped copy in §6.4/§7.
8. **Accessibility hooks are thin.** Add the identifiers and labels in §11.

## 11. Accessibility

Dynamic Type:
- All text uses semantic styles; no fixed font sizes on row text.
- Row height is intrinsic; the snippet wraps to 3 lines at default size, up to 4 at AX sizes.
- At AX3 and above, the thumbnail may grow to 64 pt wide; do not let it squeeze the snippet
  below 2 lines.
- Header, footer, and both S4/S5 actions must remain reachable without horizontal scrolling.

VoiceOver:
- Search field: the system search bar announces its placeholder
  **Search text inside screenshots**. The full label and hint are deferred to Phase 2; see
  §11.1.
- Results header: "23 screenshots" (or "50 plus screenshots").
- Row (single element): "Match in screenshot, 12 December 2026. {snippet}. 3 matching lines.
  Double-tap to open." The word "Match" conveys the highlight without color.
- Thumbnail: `.accessibilityHidden(true)`.
- Announced results: after a search settles for 500 ms, post
  `UIAccessibility.post(notification: .announcement, argument: "23 screenshots found")`.
  Do not announce on every keystroke.
- Focus order: field → header → rows → footer. On S4/S5, focus moves to the title.
- The **Try a search** chips read as buttons with their term; the section label is not repeated
  per chip.

Visual:
- Highlight contrast ≥ 4.5:1 against the row background; verify light and dark appearance.
- Touch targets ≥ 44×44 pt (chips, retry, Open Library, View scan).
- Respect Reduce Motion; do not animate highlights or list insertion.
- The empty/zero/failure illustrations are SF Symbols only; no generated imagery.

Stable identifiers for QA:

### 11.1 Known Phase 1 limitation — system search bar

SwiftUI's `.searchable` on the current deployment target cannot attach an
`accessibilityHint` or an `accessibilityIdentifier` to the system search bar. Phase 1 keeps
the system field (native cancel, focus, keyboard, and Dynamic Type behavior) and relies on
its placeholder **Search text inside screenshots** for scope. Accepted consequences:
VoiceOver hears the placeholder and the "Search" navigation title, not the full hint; QA
cannot address the field by `search.field` and must assert the placeholder instead. A custom
field is deferred to Phase 2 unless native search-bar accessibility improves.

| Identifier | Element |
|---|---|
| `search.field` | not exposed — system search bar, assert placeholder instead (§11.1) |
| `search.state.empty` | S0 container |
| `search.state.loading` | S1 progress |
| `search.state.results` | S3 list |
| `search.resultsHeader` | count header (exists) |
| `search.resultRow` | each row |
| `search.state.noResults` | S4 container |
| `search.state.error` | S5 container |
| `search.retry` | S5 Try Again |
| `search.openLibrary` | S4 Open Library |
| `search.partialIndex` | S3f footer |
| `search.provenance` | provenance footer |

**Superseded identifiers (2026-12-15 card-grid rebuild, §16):** `search.resultRow` is
replaced by `search.resultCard`; the header now reads **N results for “query”** (or
**50+ results for “query”** at the cap). New identifiers: `search.resultsMeta`,
`search.select`, `search.select.cancel`, `search.select.all`, `search.select.hint`,
`search.select.bar`, `search.select.count`, `search.select.manualCheck`,
`search.select.notice`, `search.select.export`, `search.select.delete`,
`manual.back`, `manual.prev`, `manual.next`, `manual.position`, `manual.counter`,
`manual.status.primary`, `manual.status.flag`, `manual.meta`, `manual.bar`,
`manual.hint`, `manual.flag`, `manual.confirm`, `manual.error`.

## 12. Boundaries (must not regress)

1. **No deletion from Search without review.** No swipe-to-delete, no context menu, no
   trash symbol. Deletion is only reachable through the Select-mode **Delete** button,
   which seeds the existing T1 reviewed flow (**Review N before deleting** → text review →
   confirm alert → iOS system dialog → Recently Deleted). No in-app undo; no automatic
   deletion. (Amended 2026-12-15, §16.)
2. **No uploads or sharing without the user's tap.** No automatic share. **Export content**
   and **Export text** open the existing combined Markdown export sheet (X0 rules: writes
   only on **Share…**, protected temp dir, cleaned up on dismissal). Search makes no
   network calls; it must work in airplane mode. (Amended 2026-12-15, §16.)
3. **No analytics or history.** No query logging, no event tracking, no persisted recent
   searches, no personalized chips. The query lives in memory and resets on relaunch.
4. **No filename exposure** in row metadata or accessibility labels.
5. **No silent truncation.** The 50-hit cap is disclosed.
6. **No unverified claims** about other apps' search. One scoped known case only.
7. **Source-app guesses never assert.** Confidence word required; correction always available
   (Phase 2).

## 13. Acceptance criteria (QA-testable)

Test against the 23-screenshot Duolingo gate library on a simulator; report aggregate counts
only. Each criterion names the expected observable.

- AC1 S0: clearing the field shows title, body, six chips, provenance; no list, no spinner.
- AC2 Debounce: typing a term produces one search after ~180 ms idle; no query per keystroke.
- AC3 S1/S2: a fast query shows no full-screen spinner; refining a shown query keeps prior
  rows visible and shows inline progress.
- AC4 Counts: exact singular/plural; rows == header count; 50 hits shows **50+ screenshots**.
- AC5 Row content: thumbnail, creation date, snippet with all query tokens highlighted
  (including prefix), match-count line only when >1; no filename visible.
- AC6 Highlight is bold + underlined and readable in grayscale.
- AC7 Duolingo: query `duolingo` returns 23 rows; every row's snippet contains at least one
  highlighted occurrence. (Requires a simulator run; this spec does not claim it passed.)
- AC8 S4: exact copy, both actions present; Open Library changes tab; Search again re-runs.
- AC9 S5: inject a read failure in DEBUG; S5 appears with Try Again, no error text, no query,
  no filename; Try Again re-runs.
- AC10 VoiceOver: the search bar exposes the placeholder **Search text inside screenshots**
  (full hint and `search.field` are out of scope per §11.1); row reads as one element with
  "Match in screenshot"; thumbnails skipped; announce fires once per settled search.
- AC11 Dynamic Type AX3 and AX5: no clipped primary snippet, header and actions reachable.
- AC12 Boundaries audit: no delete, share, or upload affordance in the Search tab.
- AC13 Privacy: relaunch leaves the field empty; no query history surface exists.
- AC14 Airplane mode: search returns the same counts as online; no network error state.
- AC15 Partial index: with pending > 0, S3f shows the count and View scan switches tabs; S4
  includes the pending sentence.

## 14. Evidence status and open questions

Evidence status (2026-12-12):
- This is a spec, not an implemented screen. No simulator screenshot of these states exists.
- Source facts (states, debounce, snippet window, cap, swallowed error) are read from the
  files listed in §10; runtime behavior is unverified here.
- The only shipped UI evidence remains the Phase 1 gate screenshot in
  `reports/phase1/simulator/` (23/23 retrieval), which predates this spec.

Open questions:
1. Should S4 deep-link to a specific failed screenshot instead of the Library tab? (Needs a
   stable failure list UI; Iris feasibility.)
2. Is 50 the right Phase 1 cap, or should results page by 50 with a "Load more"? Recommendation:
   keep 50 and disclose; revisit after real-library latency numbers.
3. Is the metadata date always populated from PhotoKit `creationDate`? If not, fall back to
   nothing rather than a filename.
4. Is dark mode in scope for Phase 1? Recommendation: it is system-driven today; verify
   contrast in both, design remains light-first.
5. Should the provenance footer stay in S3 permanently, or appear only on the first search of
   a session? Recommendation: permanent; it is the honesty cue for the Duolingo story.

Next owner: Iris for implementation (deltas §10), then Vera for AC1–AC15 and an annotated
simulator screenshot set. Echo reviews only if the result ordering or cap changes.

## 15. Model disclosure

Any wireframe, chip treatment, or highlight style in this document is a design model. It is
not shipped code and must not be cited as evidence that search looks or behaves this way. Until
a simulator screenshot from current `ios/` code is attached, treat §5 as intent only.

## 16. Addendum (2026-12-15): Use case 01 card-grid rebuild, multi-select and drag-select

Product-owner direction: rebuild the search-results interface to the Use case 01 wireframe
(`ios-image-app-usecase1-wireframe.html`) with multi-selection that can be dragged across
cards for select. Recorded by Atlas while Nova is dormant; Nova copy review is pending
final product sign-off. This section supersedes §5–§13 where they conflict.

States and behavior:
- **Browse (wireframe 01).** Search results render as a two-column card grid (thumbnail,
  line-count pill, "Screenshot" tag, source-app title or "Screenshot", date · line count,
  highlighted snippet, match-count line). Header: **N results for “query”** (singular
  "1 result for"; "50+ results for" at the cap); right meta **Screenshots · OCR**. Toolbar
  trailing **Select**. Tapping a card opens **Manual check** (wireframe 03/04).
- **Select mode (wireframe 02).** Toolbar: **Cancel** · title **Select** · **Select all**
  (toggles to **Clear all** when every result is selected; Kept rows are skipped with a
  notice and never included). Each card shows a check circle and a selected ring. The
  bottom bar reads **N selected of M** (M = "50+" when the search cap is reached) and
  rows **Manual check ›** (enabled only at exactly one selection), **Export content**
  (primary), **Delete**. `Select all` fills in result order up to the unchanged 50-cap
  and the bar shows the cap notice when the cap blocks more; selection is in-memory only
  and never touches PhotoKit, the vault, or any marker.
- **Drag to select (product-owner addition).** A horizontal-dominant drag across the
  grid toggles tiles along the path: starting on an unselected tile adds every unselected
  tile touched (skipping Kept, 50-cap enforced), starting on a selected tile removes them.
  Vertical movement is left to scrolling. The drag is sampled every 6 pt against measured
  tile frames (`SearchSelectionRules.tileIDs`).
- **Manual check (wireframe 04).** Navigation stack detail titled **Manual check** with
  a **‹ Results** back button and a `NN / MM` position label; **Prev** / **2 of 24**
  **Next** pager that wraps through the current result list; status pills (review status
  and Flag state); meta strip (Captured, Source app, Text lines · cards); **Recognized
  text**; existing cards section; bottom **Flag | Confirm** toggling the existing
  `ReviewDecision` labels (Flag = `.review`, Confirm = `.keep`, tapping the active one
  clears it). Export text and Save as card stay in the toolbar. Returning to Results
  preserves the selection.
- **Export (wireframe 05 adapted).** **Export content** opens the combined Markdown
  `ContentExportSheet` for the 1–50 selected IDs. No PDF/PNG/ZIP or image copies exist;
  the system share sheet stays the only egress, and nothing is written until **Share…**.
- **Delete (wireframe 06 adapted).** **Delete** opens the existing T1 reviewed flow with
  the selected IDs seeded (`CleanupView(seededIDs:)`): **Review N before deleting** shows
  each screenshot's recognized text and saved cards, then the single confirm alert, the
  iOS system dialog, and Recently Deleted only. There is no in-app undo (wireframe undo
  is intentionally not implemented). `.limited` Photos access stays blocked by Cleanup.
- **Exits.** Changing the query or the result set leaves select mode and clears the
  in-memory selection. Returning from Cleanup re-runs the search and re-hydrates.
- **Kept rule.** Kept screenshots are never bulk-selected or drag-selected; they can
  still be selected by an explicit tap.

Guardrails unchanged: 50-cap, `.limited` blocked, one `performChanges` site, no in-app
undo, no automatic deletion, no uploads, aggregate-only evidence, no filename/size/device
identifiers in UI. Known limitation: the system `.searchable` bar cannot be visually
disabled in select mode; it remains visible but is only used to change the query, which
exits select mode.

Evidence (2026-12-15, working tree): harness **1308/0**, `swiftc -typecheck` against
iPhoneSimulator27.2 SDK 0 errors, simulator gate **PASS** (23/23 indexed, 0 failed,
939 OCR lines, 23 hits, 20 gate keys, `backupExcluded` true, worst p95 0.592 ms).
Synthetic preview screens verified: browse, select (4), single select (1, Manual check
enabled), manual check (pager/status/Flag|Confirm), export sheet, delete review sheet.
NOT INSPECTABLE by bots: every tap path, drag-to-select gestures, share handoff,
real PhotoKit deletion and Recently Deleted, VoiceOver, Dynamic Type, `.limited` as a
real state.

## 17. Addendum (2026-12-15, later): full interface rebuild per attached wireframe

Product-owner direction: rebuild search per the attached Use case 01 wireframe (3-column
thumbnail grid, sort/filter chips, long-press select, export options half-sheet, large
Manual check preview, "Mark as checked"). Supersedes §16 where they conflict. Recorded by
Atlas; Nova copy review pending final sign-off.

- **Search & results:** system search bar (`duolingo`), then a chip row (**Screenshots**
  active · **Newest first / Oldest first** menu · **Filters · N** source-app menu from
  the hydrated labels), then **N results for “query”** and meta **Screenshots · OCR**.
  Cards are a 3-column thumbnail grid (thumbnail, source app, date; no filename, size,
  or format). Changing sort/filter re-orders or filters results and leaves select mode.
- **Selection:** **Select** in the toolbar or **long-pressing a card** enters select mode.
  Each card gets a ring + check circle. Top bar: **Cancel · “Select” / “N selected” ·
  Select all / Clear all**. Bottom bar: **N selected of M**, **Manual check ›** (enabled
  only at exactly one), **Export content**, **Delete**. Tap or horizontal drag toggles
  tiles; Kept skipped; 50-cap.
- **Export:** **Export content** presents a half-sheet (`presentationDetents`
  medium/large): subtitle **N screenshot(s) selected · OCR text and saved cards
  included**; **What to export** tiles **Text & cards** (selected), **Images** and
  **Both** shown as *Not in this build*; **Format** tiles **Markdown .md** (selected),
  **PDF** and **ZIP** *Not in this build*; **Where it goes** = System share sheet (you
  choose the app/location; nothing sent until you pick one); file summary, included
  screenshots, preview; primary button **Export N items** writes the protected Markdown
  temp file only on tap and opens the share sheet.
  *Guardrail note:* image/PDF/PNG/ZIP export and image copies are not implemented — they
  need an explicit privacy review before code; the tiles are disabled and labeled
  honestly.
- **Delete:** **Delete** seeds `CleanupView(seededIDs:)` (**Review N before deleting**:
  per-item recognized text and saved cards → destructive **Delete N screenshot(s)…**
  confirm alert → iOS system dialog → Recently Deleted). No direct delete dialog and no
  in-app undo; recovery is Photos' Recently Deleted, as the footer states.
- **Manual check:** tapping a card opens the detail screen (not a modal sheet): larger
  preview (420 pt), **‹ Results**, `NN / MM`, **Prev | 2 of 24 | Next** wrapping pager,
  status pills, meta strip, **Recognized text**, captured cards, and bottom **Flag |
  Mark as checked** toggling existing review labels (`.review` / `.keep`).
- **Evidence (working tree):** harness **1322/0** (+14), typecheck against
  iPhoneSimulator27.2 SDK 0 errors, sim gate **PASS** (23/23, 0 failed, 939 OCR lines,
  23 hits, 20 keys, `backupExcluded` true, worst p95 13.916 ms — under the 30 ms gate).
  Preview screens verified: 3-col browse + chips, select 4 (top bar "4 selected",
  rings/checks, bottom bar), single select, Manual check ("Mark as checked"), export
  half-sheet, delete review sheet. NOT INSPECTABLE by bots: taps, long-press,
  drag-select, sort/filter menus, share handoff, real deletion, VoiceOver, Dynamic Type,
  `.limited` as a real state.

## 18. Single Library shell (2026-12-15)

Product-owner ruling: remove the 3-tab separation — no Review tab, no Cards tab.
`RootView` now presents `LibraryView` directly (no `TabView`, no tab labels); search,
chips, 3-column grid, select mode, Manual check, Export content, T1 delete, and the
Scan sheet are unchanged inside Library. Review and Cards source views remain in the
project but are unreachable from the app shell (Review-only/Cards-only DEBUG preview
args still exist). `AppModel.selectedTab` is retained for the headless gate and
ReviewView compile. Evidence: harness 1322/1322, typecheck 0 errors (iPhoneSimulator27.2
SDK), sim gate PASS (23/23, 0 failed, 939 lines, 23 hits, exactly 20 keys,
`backupExcluded` true), `app-screenshot.png` shows no tab bar.

### 18.1 Select-mode scroll and detail entry (2026-12-15)

Product-owner fix: the SwiftUI `DragGesture` on the grid swallowed vertical pans on
device, so select mode could not scroll. Replaced with `SweepPanRecognizer`, a
horizontal-only `UIPanGestureRecognizer` attached to the enclosing `UIScrollView`
(begins only when the drag is horizontal-dominant; vertical drags stay with the scroll
view, so scrolling works in browse and select modes). Removed the `Manual check ›`
select-bar button and all visible "Manual check" copy: tapping a card in browse mode
opens its detail screen directly; detail top bar shows only the position (`02 / 23`)
with `‹ Results`, Prev/Next, Flag | Mark as checked. Select bar keeps `N selected of M`
plus **Export content** and **Delete** with matching label fonts. Evidence: harness
1323/1323, typecheck 0 errors (iPhoneSimulator27.2 SDK), sim gate PASS (23/23, 0
failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true); select preview shows the
two-button bar; detail preview shows no "Manual check" title. Scroll-in-select is NOT
INSPECTABLE by bots (tap/drag paths) and needs the device check.

### 18.2 Denser scaled-down grid (2026-12-15)

Product-owner ask: scale the tiles down so more screenshots fit on screen at once in
both browse and select modes. Search results now use a 4-column flexible grid (6 pt
column spacing, 8 pt row spacing), 12 pt side padding, 10 pt thumbnail corners, an
18 pt check ring with 2.5 pt selected border, and a single-line `Source · Date`
caption (`.caption2`, `minimumScaleFactor(0.75)`); the separate select-mode hint
paragraph was removed (the meta line still reads "Tap or drag to select"). Animated
with `.snappy(0.22)` on `selectMode`. Evidence: harness 1326/1326 (+4 cardCaption
checks), typecheck 0 errors (iPhoneSimulator27.2 SDK), sim gate PASS (23/23, 0
failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true); browse and select
previews show 4 columns / more rows per screen. Nothing committed.

### 18.3 Recent search cache (2026-12-19)

Product-owner ask: keep the top five previous searches and let them be reused with one
tap, via a editable local cache. Rules live in `Data/RecentSearches.swift` (pure, no
I/O): recording trims, ignores blanks, moves a case-insensitive duplicate to the front,
and caps the list at 5; manual edits trim, drop blanks and case-insensitive duplicates,
and cap at 5. `AppModel` persists the list in the app's own `UserDefaults` under
`search.recentSearches.v1` (local only — no network, schema change, log line, or
evidence field). A settled query is recorded when the keyboard Search is submitted or
when the user opens a result, enters select mode, or reuses a chip. With an empty
search field the Library shows a "Recent searches" section under the search bar: up
to five tappable chips (tap runs the search immediately) and an **Edit** button that
opens a sheet to rename inline, remove a row, or clear the list. Queries are only ever
shown in the app UI; the harness and evidence use synthetic strings.
Evidence: harness **1333/0** (+11), typecheck 0 errors (iPhoneSimulator27.2 SDK), sim
gate **PASS** (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true).
Preview screens verified: `library-recents.png` (chips under the search bar) and
`library-recents-edit.png` (edit sheet with fields and remove buttons). NOT INSPECTABLE
by bots: chip taps, keyboard submit, inline editing, remove/save taps, persistence
across relaunch on device, VoiceOver, Dynamic Type.
