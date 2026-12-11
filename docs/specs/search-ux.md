# Search UX — Phase 1 specification

Owner: Nova · Status: draft for Iris (implementation) and Vera (acceptance) · Date: 2026-12-12
Scope: the Search tab only. Library, detail, capture, review, and cleanup have their own specs.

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
  switches to the Scan tab. N is a count only.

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
  Scan tab owns the repair path.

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

## 12. Boundaries (must not regress)

1. **No deletion from Search.** No swipe-to-delete, no context menu, no trash symbol, no
   multi-select. Rows only navigate. Deletion is a separate reviewed flow.
2. **No uploads or sharing.** No share sheet, no export, no clipboard-except-copy-on-detail.
   Search makes no network calls; it must work in airplane mode.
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
