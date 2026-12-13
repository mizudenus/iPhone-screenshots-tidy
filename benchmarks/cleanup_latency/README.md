# R2 review-surface latency benchmark (Phase 4, tag chips)

Pre-device latency evidence for the Review tab after R2 (tag chips, per-chip Select All,
Cleanup as a selection action). R2 made Review the tag-grouped selection surface, so the
R1 cleanup pair is no longer what the screen waits for. This harness measures the two reads
the R2 Review tab actually awaits, and keeps the R1 pair as a labelled secondary sample.

## What is measured

**1. Review first paint — gated.** `ReviewView.start()` → `AppModel.loadReview()`
(`AppModel.swift`) runs one detached task:

```swift
let rows   = try database.reviewRows(limit: AppModel.reviewRowsLimit)  // 5,000
let counts = try database.decisionCounts()
```

`decisionCounts()` is what the five chip labels show (`ReviewChipCounts(queue:)`). The chip
*pages* are **not** fetched on first paint: `ReviewChipFiltering.ordered(rows, chip:sort:)`
filters the in-memory snapshot. The pair is awaited before the list can render, so it is
gated. `reviewRows` itself decodes the whole `card` table once (C4-9 tolerant path) and the
app-rule map, so its cost scales with the card count, not only with the 5,000-row limit.

**2. Select mode + Select All — gated.** `ReviewView.loadSelectionCounts()` runs
`VaultDatabase.reviewSelectionCounts()` (the five exact content-filtered counts), and
`CleanupSelectAll.walk` pages the active chip through `AppModel.loadReviewChipPage` →
`VaultDatabase.reviewChipPage(chip:after:limit:)`. The gated shape is one counts call plus
the first page of the default chip (Unreviewed) at `Cleanup.pageSize` (200), both awaited on
detached tasks.

**3. R1 cleanup pair — secondary, never gates.** `cleanupCounts()` +
`cleanupPage(.all, nil, 200)`, the pair the R1 grid awaited. Kept so the R1 numbers stay
comparable across waves; the Review tab no longer issues it. The Cleanup screen still does.

Both gated shapes land on the database's serial queue, so the wall time is the serialized
sum, not the faster of the two reads. Single-query components are printed as diagnostics.

## Budget

Atlas's budget (DEV_PLAN decision log, 2026-12-14), unchanged from R1 and applied to **both**
gated R2 pairs on the synthetic realistic vault:

| Metric | Bound |
|---|---|
| first paint p50 / p95 | ≤ 250 ms / ≤ 500 ms |
| select pair p50 / p95 | ≤ 250 ms / ≤ 500 ms |

Only the `realistic` profile is gated. `dense` and `tagdense` are **diagnostic** and never
change the exit status. Changing the budget is Atlas's call, not the harness's.

## What it builds

A deterministic synthetic vault, generated in process through the production write API
(`register` → `markIndexing` → `saveOCR` → `markIndexed` → `createCard` → `setDecision`):

- 14,979 assets (the Phase 1 exit device count), 331 left `pending` so the
  `state = 'indexed'` predicate is real. 14,648 are indexed.
- 39,519 OCR lines (13,173 text-bearing assets × 3 lines).
- 1,512 cards in `realistic`: 934 body cards (`.quote`) and 578 field cards (`.receipt`, so
  `fields_json` decoding is exercised).
- Decisions on indexed rows: 1,430 discard (10%), 1,740 keep (12%), 416 review (3%),
  11,062 undecided.
- 338 indexed rows carry no usefulness score (309 of them with content). Under R1/R2 that is
  a **positive** probe: a content-bearing row with a NULL score must still be counted,
  paged, and listed, so a regression that puts `score IS NOT NULL` back into a predicate
  shows up as missing rows.
- Realized `realistic` population: 13,330 reviewable (unreviewed 10,026, keep 1,597,
  review 371, not useful 1,336). 1,318 indexed rows carry no reviewable content; 282 of them
  carry a tag, so the two R2 counters must disagree exactly by that count:
  `decisionCounts.indexed - reviewSelectionCounts.reviewable == 1,318`.
- The synthetic creation dates are strictly increasing, so the shipped
  `(created_at DESC, id ASC)` order equals "newest index first" and the plan can state the
  expected order without sorting anything at measurement time.
- Word lists are generic and fixed; every byte is generated here. No screenshot, OCR text,
  filename, identifier, or real vault is read. Nothing but counts and latency is printed.

### Profiles

| Profile | Mix | Reviewable | Purpose |
|---|---|---|---|
| `realistic` (default) | R1 decision mix, R1 card rates | 13,330 | **gates the exit status** |
| `dense` | every indexed asset carries a card | 14,648 | card-decode upper bound: `reviewRows` and both counts calls decode 14,648 cards; **diagnostic only** |
| `tagdense` | 30% Not useful / 30% Keep / 20% Needs a look / 20% Unreviewed, 25% cards, 6% unscored | 13,548 (keep 4,081, not useful 4,021) | exercises the Keep and Not useful chips with large populations, card-only rows in every tag class, and 873 tagged zero-content rows; **diagnostic only** |

In `dense`, by construction no text-only and no zero-content row can exist, so those two
probe classes are reported but not required. `tagdense` requires them, plus card-only rows
inside the Keep and Not useful chips.

## Measured (2026-12-14, macOS host, R2 data layer at `56c5e38` merged into `agent/echo`)

Aggregate samples from this machine; absolute numbers move with host load. Both gated pairs
were measured on the committed source.

| Profile | iters | first paint p50 / p95 / p99 | select pair p50 / p95 / p99 | R1 pair (secondary) p50 / p95 | verdict |
|---|---|---|---|---|---|
| `realistic` | 40 | **31.3 / 33.4 / 35.8 ms** | **47.6 / 50.9 / 52.3 ms** | 45.1 / 48.0 ms | **PASS** (gate) |
| `realistic` | 40 | 32.0 / 34.8 / 37.8 ms | 47.9 / 50.0 / 67.4 ms | 45.0 / 48.2 ms | **PASS** (gate) |
| `realistic` | 40 | 32.1 / 36.7 / 53.9 ms | 48.5 / 52.2 / 59.2 ms | 45.1 / 49.5 ms | **PASS** (gate) |
| `dense` (diagnostic) | 30 | 66.5 / 70.7 / 90.0 ms | 88.4 / 93.9 / 100.0 ms | 84.6 / 88.6 ms | PASS (not gated) |
| `tagdense` (diagnostic) | 30 | 39.9 / 44.6 / 44.6 ms | 46.2 / 51.0 / 51.6 ms | 58.2 / 67.0 ms | PASS (not gated) |

Component split on the committed-source `realistic` run (p50 / p95 / p99):

| Component | ms |
|---|---|
| `reviewRows(limit: 5,000)` | 28.1 / 31.0 / 41.5 |
| `decisionCounts()` | 3.2 / 3.5 / 3.7 |
| `reviewSelectionCounts()` | 22.6 / 24.7 / 26.0 |
| `reviewChipPage(.unreviewed, nil, 200)` | 24.7 / 27.1 / 29.2 |

`decisionCounts` is cheap (one indexed-row aggregate); `reviewRows` and
`reviewSelectionCounts` dominate because both decode the card table, and `reviewRows` also
loads 5,000 rows. The first-paint pair is close to `reviewRows + decisionCounts`; the select
pair is close to `selectionCounts + chipPage`, which is what a serial queue does.

Chip walks (single timed samples, correctness only, not gated) matched the plan exactly:

| Profile | all | unreviewed | keep | review | not useful |
|---|---|---|---|---|---|
| `realistic` | 13,330 in 67 pages | 10,026 in 51 | 1,597 in 8 | 371 in 2 | 1,336 in 7 |
| `tagdense` | 13,548 in 68 pages | 2,743 in 14 | 4,081 in 21 | 2,703 in 14 | 4,021 in 21 |

## Build

The harness compiles the production data layer unchanged. R2 added
`ios/ScreenshotVault/Data/ReviewTags.swift` (`ReviewChip`, `ReviewSelectionCounts`), so it
must be in the file list; a tree older than the R2 merge fails to build with
`cannot find 'ReviewChip' in scope`, which is expected.

Run from the repository root **of a worktree at or after the R2 merge**:

```sh
swiftc -O -swift-version 5 \
  benchmarks/cleanup_latency/main.swift \
  ios/ScreenshotVault/Data/Models.swift \
  ios/ScreenshotVault/Data/Review.swift \
  ios/ScreenshotVault/Data/ReviewTags.swift \
  ios/ScreenshotVault/Data/Card.swift \
  ios/ScreenshotVault/Data/SourceAppLabel.swift \
  ios/ScreenshotVault/Data/SourceAppHeuristic.swift \
  ios/ScreenshotVault/Data/UsefulnessScorer.swift \
  ios/ScreenshotVault/Data/EntityExtractor.swift \
  ios/ScreenshotVault/Data/EntityRescore.swift \
  ios/ScreenshotVault/Data/Cleanup.swift \
  ios/ScreenshotVault/Data/VaultDatabase.swift \
  -o /tmp/cleanup_latency
```

The file must stay named `main.swift`: it uses top-level `await`, which Swift only accepts in
`main.swift`, so a renamed copy (e.g. for a teeth check) does not compile.

## Run

```sh
/tmp/cleanup_latency /tmp/r2.sqlite /tmp/r2.json 40 realistic
/tmp/cleanup_latency /tmp/r2_dense.sqlite /tmp/r2_dense.json 30 dense
/tmp/cleanup_latency /tmp/r2_tags.sqlite /tmp/r2_tags.json 30 tagdense
```

Positional arguments: `[database-path] [json-output-path] [iterations] [profile]`.
Defaults: `$TMPDIR/cleanup_latency.sqlite`, no JSON, 40 iterations, `realistic`. An empty
JSON argument means "no JSON". The database is rebuilt from scratch on every run, so runs are
independent and comparable.

Two safety rules protect the caller-supplied database path, because the harness deletes and
rebuilds its target:

- The path must resolve inside a temp root (`$TMPDIR`, `/tmp`, `/var/tmp`, `/var/folders`).
  Anything else is refused before any file operation, so a path that could be a copy of a
  real vault is never touched.
- When a database, `-shm`, `-journal`, or a non-empty `-wal` already exists at the path, a
  `<path>.cleanup_latency` marker sidecar must be present. The harness writes that marker
  before opening its own database. An existing file family without the marker is refused,
  never deleted. A directory at the path is refused too.

`iterations` must be an integer ≥ 20; a smaller sample exits 2 with a message instead of
reporting an empty sample as a PASS.

### Negative checks (exercised, 2026-12-14)

| Check | Command shape | Result |
|---|---|---|
| zero iterations | `… 0 realistic` | `error: iterations must be >= 20 (got 0)…`, exit 2, no database created |
| 19 iterations | `… 19 realistic` | `error: iterations must be >= 20 (got 19)…`, exit 2 |
| path outside temp roots | `… /Users/<repo>/fake_vault.sqlite …` | `error: refusing to write or delete a database outside the harness temp roots…`, exit 2, no file created |
| unmarked existing file | `printf 'pretend vault copy' > /tmp/x.sqlite` then run on it | `error: refusing to delete an existing database at the target path: no .cleanup_latency marker sidecar…`, exit 2, SHA-256 unchanged |
| unknown profile | `… 40 bogus` | `error: unknown profile 'bogus' (realistic \| dense \| tagdense)`, exit 2 |
| directory as target | `… /tmp/negdir.sqlite …` (already a directory) | `error: the target path is a directory; refusing to touch it`, exit 2 |
| oracle teeth | scratch copy, content rule changed to require a non-NULL score (the pre-R1 rule) | `selection_counts_match_plan`, `selection_counts_exclude_contentless`, `default_chip_page_matches_plan`, `chip_pages_match_plan`, `chip_walks_match_plan`, `r1_cleanup_counts_match_plan`, `r1_cleanup_page_matches_plan`, `probe_classes_present` all FAIL, `oracle: FAIL`, exit 1 |

The teeth check is the proof that the oracle is not the query restated: a one-line change to
the oracle's content rule turns the realistic gate red without touching the measured code.

## Method

- The pure asset plan (decision, text, card, score) is the oracle. Expected
  `decisionCounts` (all indexed rows), expected `ReviewSelectionCounts` (five content-filtered
  counts), every chip's expected ordered population, the expected `reviewRows(limit: 5,000)`
  snapshot, the R1 cleanup counts, and the exact expected page order are derived from the
  plan alone — no query text is reused — and compared with the measured output.
- Every returned page row is compared field by field with its plan: `createdAt`, `decision`,
  `score`, `lineCount`, `cardCount`, `hasOCRText`, `hasCardContent`, `hasContent`. Every
  returned `ReviewRow` is compared for full struct equality against a plan-built row
  (`createdAt`, `score`, `reason`, `decision`, `sourceApp`, `ocrLineCount`, `hasOCRText`,
  `cardCount`). Each page's `nextCursor` must be the last returned row and `hasMore` must
  equal "population > page size".
- Every chip is walked to exhaustion in shipped order, so the keyset contract is checked over
  the whole population of each chip, not just its first page.
- Probe classes are generated so the checks cannot be vacuous: zero-content indexed rows
  (absent from every chip and from `reviewSelectionCounts`, present in `decisionCounts` when
  tagged), card-only rows, text-only rows, and content-bearing rows with a NULL score.
- One cold first-paint pair and one cold select pair are timed once and printed as
  `first_call`; they are never folded into a percentile.
- 3 warm-up pairs of each gated shape, then `iterations` measured pairs. Each sample includes
  the database serial queue hop the AppModel loaders take.
- Nearest-rank p50/p95/p99, max, and mean on sorted pair samples; components measured
  separately with the same iteration count.
- `realistic` PASS requires all of: first-paint p50 ≤ 250 ms and p95 ≤ 500 ms, select pair
  p50 ≤ 250 ms and p95 ≤ 500 ms, `Cleanup.pageSize` == 200, the pinned review snapshot limit
  == 5,000, `ReviewChip.default` == `.unreviewed`, every count field equal to the plan, the two
  R2 counters differing by exactly the zero-content count, the 5,000-row review snapshot
  identical to the plan (order and fields), every chip's first page and full walk identical to
  the plan, the R1 secondary counts and page identical to the plan, and the probe classes
  present. A page-size or snapshot-limit change also fails, so a silent limit change cannot
  look like a pass. Only `realistic` sets the exit status.

## Fidelity limits — read these before quoting a number

- **Warm pages, default SQLite settings.** The vault is written and read in one process.
  SQLite runs with the default WAL configuration, which auto-checkpoints at 1000 pages, so
  most of the file is already in the main database and the OS page cache is hot by the time
  measurement starts. Only the single `first_call` samples are cold-ish. A true cold start
  (app relaunch, cold cache) is not measured here.
- **macOS host, not iPhone hardware.** The vault also holds ~39.5k OCR lines against the
  device vault's 547,855, and there is no concurrent ingest during the measured calls. A PASS
  here is headroom, not a device guarantee; an iPhone is expected to exceed these numbers.
- **One page, not a scroll session.** The gated select pair stops at the first 200-tile chip
  page. Later pages, `cleanupCandidate(assetID:)` re-reads for selection reconciliation, and
  the chip walks are checked for correctness and timed once, but their per-call latency is not
  gated.
- **The first-paint pair is pinned to `reviewRowsLimit = 5,000`, copied from
  `AppModel.reviewRowsLimit`.** AppModel is a SwiftUI/PhotoKit file and is not linked here, so
  the constant is duplicated and checked; if the app changes it, this harness must change too.
- **Well-formed rows only.** `saveOCR` drops whitespace-only lines and `createCard` rejects
  empty content, so the SQL/Swift whitespace-parity case and the damaged-card case cannot be
  produced through the write API. Those are pinned by `ios/Harness/main.swift`, not by this
  benchmark.

## Privacy

Every byte is generated by this program. The harness never opens `samples/`, `reports/`,
Photos, or a real vault. Output and JSON carry counts, latency, and verdict only — no asset
identifier, filename, OCR line, card value, or device detail. Generated database, marker, and
JSON artifacts go to caller-supplied temp paths; run outputs collected as evidence belong
under the gitignored `reports/` tree.
