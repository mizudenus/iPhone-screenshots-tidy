# R2 Review-surface latency benchmark (Phase 4, paged C0 grid)

Pre-device latency evidence for the Review tab after the R2 conformance fix
(main `8866bbc`, agent/iris `84ba526`). That fix moved Review off the
`reviewRows(5_000)` + `decisionCounts()` snapshot: the shipped Review tab is the
paged C0 grid, and its first paint is a concurrent counts + default-chip page
pair. This harness now gates the two reads the shipped screen actually issues
and keeps the retired snapshot pair and the R1 cleanup pair as labelled
secondary samples.

## What is measured

**1. Review first paint — GATED.** `ReviewView.loadFirstPage()`
(`ios/ScreenshotVault/Features/ReviewView.swift:734-768`, pair at `:741-744`)
issues one concurrent pair through AppModel's detached loaders
(`ios/ScreenshotVault/App/AppModel.swift:517-535`):

```swift
async let countsResult = model.loadReviewSelectionCounts()          // VaultDatabase.swift:1304
async let pageResult   = model.loadReviewChipPage(chip: chip, after: nil)
                                                                     // VaultDatabase.swift:1379, limit Cleanup.pageSize (200)
```

`reviewSelectionCounts()` is the chip counts and the caption N; the page is the
default chip's (Unreviewed) first 200 tiles. Both are awaited before the screen
can render, so the pair is gated. The page is checked against the Unreviewed
population field by field, not just timed.

**2. Select mode + Select All walk — GATED.** `ReviewView.selectAll()`
(`ReviewView.swift:950-1019`, walk call at `:996-1003`) keeps the exact counts it
already holds and then runs `CleanupSelectAll.walk`
(`ios/ScreenshotVault/Data/Cleanup.swift:520-574`) over the active chip, reading
pages through `AppModel.loadReviewChipPage` → `VaultDatabase.reviewChipPage`
from `nil` until the 50-cap or exhaustion. The gated shape is one counts read,
one default-chip first page, and the real `CleanupSelectAll.walk` to the cap
with the shipped page reader. It is distinct from first paint because the walk
re-reads page 1 from `nil` and pays that decode again, and its result (candidate
order, stop reason, pages read, no Kept or contentless tile) is checked against
a plan-only simulation of the walk contract.

**3. Retired first-paint snapshot pair — secondary, never gates.**
`AppModel.loadReview()` (`AppModel.swift:487-508`) still runs one detached task:

```swift
let rows   = try database.reviewRows(limit: AppModel.reviewRowsLimit)  // 5,000
let counts = try database.decisionCounts()
```

Background `loadReview()` calls still use it; the Review screen's first paint no
longer does. Kept so the cross-wave number stays comparable, and its snapshot is
still compared with the plan.

**4. R1 cleanup pair — secondary, never gates.** `cleanupCounts()` +
`cleanupPage(.all, nil, 200)`. The Cleanup screen still issues it; the Review tab
does not.

Both gated shapes land on the database's serial queue, so their wall time
includes queue contention, not just the sum of the component reads. Single-query
components are printed as diagnostics.

## Budget

Atlas's budget (DEV_PLAN decision log, 2026-12-14), unchanged from R1 and applied
to **both** gated shapes on the synthetic realistic vault:

| Metric | Bound |
|---|---|
| first paint p50 / p95 | ≤ 250 ms / ≤ 500 ms |
| select walk p50 / p95 | ≤ 250 ms / ≤ 500 ms |

Only the `realistic` profile is gated. `dense` and `tagdense` are **diagnostic**
and never change the exit status. Changing the budget is Atlas's call, not the
harness's.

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
  carry a tag, so the two counters must disagree exactly by that count:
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
| `dense` | every indexed asset carries a card | 14,648 | card-decode upper bound: every counts call decodes 14,648 cards; **diagnostic only** |
| `tagdense` | 30% Not useful / 30% Keep / 20% Needs a look / 20% Unreviewed, 25% cards, 6% unscored | 13,548 (keep 4,081, not useful 4,021) | exercises the Keep and Not useful chips with large populations, card-only rows in every tag class, and 873 tagged zero-content rows; **diagnostic only** |

In `dense`, by construction no text-only and no zero-content row can exist, so those two
probe classes are reported but not required. `tagdense` requires them, plus card-only rows
inside the Keep and Not useful chips.

## Measured (2026-12-14, macOS host, R2 conformance fix at `8866bbc` merged into `agent/echo`)

Aggregate samples from this machine; absolute numbers move with host load. Every row was
measured on the committed source; all oracle checks PASSed in every run.

| Profile | iters | first paint p50 / p95 / p99 | select walk p50 / p95 / p99 | snapshot pair (sec.) p50 / p95 | R1 pair (sec.) p50 / p95 | verdict |
|---|---|---|---|---|---|---|
| `realistic` | 40 | **48.1 / 49.6 / 51.6 ms** | **73.1 / 75.0 / 76.3 ms** | 31.0 / 33.2 ms | 44.7 / 46.2 ms | **PASS** (gate) |
| `realistic` | 40 | **47.6 / 48.9 / 49.6 ms** | **72.6 / 76.1 / 88.9 ms** | 30.8 / 32.0 ms | 44.9 / 48.7 ms | **PASS** (gate) |
| `realistic` | 40 | **47.5 / 48.9 / 49.3 ms** | **72.3 / 74.5 / 75.1 ms** | 30.8 / 31.9 ms | 45.0 / 45.7 ms | **PASS** (gate) |
| `dense` (diagnostic) | 30 | 87.5 / 90.4 / 94.4 ms | 118.9 / 123.4 / 128.5 ms | 66.3 / 67.6 ms | 85.5 / 91.5 ms | PASS (not gated) |
| `tagdense` (diagnostic) | 30 | 46.2 / 48.0 / 49.9 ms | 62.3 / 64.5 / 65.0 ms | 39.0 / 41.8 ms | 56.0 / 57.2 ms | PASS (not gated) |

Component split on the committed-source `realistic` run (p50 / p95 / p99):

| Component | ms |
|---|---|
| `reviewRows(limit: 5,000)` (secondary path) | 27.7 / 28.2 / 30.6 |
| `decisionCounts()` (secondary path) | 3.1 / 3.2 / 3.4 |
| `reviewSelectionCounts()` | 22.4 / 23.4 / 24.8 |
| `reviewChipPage(.unreviewed, nil, 200)` | 24.6 / 25.2 / 25.7 |

`decisionCounts` is cheap (one indexed-row aggregate). `reviewSelectionCounts` and the chip
page each decode the card table once, so they dominate. The gated first paint is close to
`selectionCounts + chipPage` on the serial queue; the gated select walk adds the walk's own
page-1 re-read, which is why it sits about one chip page above first paint.

Chip walks (single timed samples, correctness only, not gated) matched the plan exactly:

| Profile | all | unreviewed | keep | review | not useful |
|---|---|---|---|---|---|
| `realistic` | 13,330 in 67 pages | 10,026 in 51 | 1,597 in 8 | 371 in 2 | 1,336 in 7 |
| `tagdense` | 13,548 in 68 pages | 2,743 in 14 | 4,081 in 21 | 2,703 in 14 | 4,021 in 21 |

The gated Select All walk over the default chip stopped at the cap in 1 page in every
profile (`stop=cap`, 50 candidates, 0 Kept or contentless), exactly as the plan predicts.

## Build

The harness compiles the production data layer unchanged. R2 added
`ios/ScreenshotVault/Data/ReviewTags.swift` (`ReviewChip`, `ReviewSelectionCounts`), so it
must be in the file list; a tree older than the R2 merge fails to build with
`cannot find 'ReviewChip' in scope`, which is expected.

Run from the repository root **of a worktree at or after the R2 conformance fix**:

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

### Negative and teeth checks (all exercised from this source, 2026-12-14)

| Check | Command shape | Result |
|---|---|---|
| zero iterations | `… 0 realistic` | `error: iterations must be >= 20 (got 0)…`, exit 2, no database created |
| 19 iterations | `… 19 realistic` | `error: iterations must be >= 20 (got 19)…`, exit 2 |
| path outside temp roots | `… /Users/<repo>/fake_vault.sqlite …` | `error: refusing to write or delete a database outside the harness temp roots…`, exit 2, no file created |
| unmarked existing file | `printf 'pretend vault copy' > /tmp/x.sqlite` then run on it | `error: refusing to delete an existing database at the target path: no .cleanup_latency marker sidecar…`, exit 2, 18-byte file unchanged |
| unknown profile | `… 40 bogus` | `error: unknown profile 'bogus' (realistic \| dense \| tagdense)`, exit 2 |
| directory as target | `… /tmp/negdir.sqlite …` (already a directory) | `error: the target path is a directory; refusing to touch it`, exit 2 |
| teeth: wrong gated shape | scratch copy, the first-paint page reads the Keep chip instead of the default Unreviewed | `default_chip_page_matches_plan` FAIL (`order=200 foreign=200`), `oracle: FAIL`, verdict FAIL, exit 1 |
| teeth: wrong walk expectation | scratch copy, the oracle expects the Select All walk to stop at room 49 | `select_all_walk_matches_plan` FAIL (`candidates=50/49`, `order_ok=false`), `oracle: FAIL`, verdict FAIL, exit 1 |

The teeth checks are the proof that the oracle is not the query restated: a scratch copy that
reads the wrong chip page, or that mis-states the walk contract, turns the realistic gate red
without touching the measured production code.

## Method

- The pure asset plan (decision, text, card, score) is the oracle. Expected
  `decisionCounts` (all indexed rows), expected `ReviewSelectionCounts` (five content-filtered
  counts), every chip's expected ordered population, the expected `reviewRows(limit: 5,000)`
  snapshot, the R1 cleanup counts, the exact expected page order, and the expected Select All
  walk (candidate order, stop reason, pages read) are derived from the plan alone — no query
  text is reused — and compared with the measured output.
- Every returned page row is compared field by field with its plan: `createdAt`, `decision`,
  `score`, `lineCount`, `cardCount`, `hasOCRText`, `hasCardContent`, `hasContent`. Every
  returned `ReviewRow` is compared for full struct equality against a plan-built row
  (`createdAt`, `score`, `reason`, `decision`, `sourceApp`, `ocrLineCount`, `hasOCRText`,
  `cardCount`). Each page's `nextCursor` must be the last returned row and `hasMore` must
  equal "population > page size". The gated first paint's page is checked the same way against
  the Unreviewed population.
- The gated Select All walk is checked against a plan-only simulation of the walk contract:
  the real `CleanupSelectAll.walk` must return exactly the first 50 non-Kept tiles of the
  Unreviewed population in shipped order, stop because of the cap, read exactly one page, and
  contain no Kept or contentless tile.
- Every chip is walked to exhaustion in shipped order, so the keyset contract is checked over
  the whole population of each chip, not just its first page.
- Probe classes are generated so the checks cannot be vacuous: zero-content indexed rows
  (absent from every chip and from `reviewSelectionCounts`, present in `decisionCounts` when
  tagged), card-only rows, text-only rows, and content-bearing rows with a NULL score.
- One cold first-paint pair and one cold select walk are timed once and printed as
  `first_call`; they are never folded into a percentile.
- 3 warm-up pairs of each gated shape, then `iterations` measured pairs. Each sample includes
  the database serial queue hop the AppModel loaders take.
- Nearest-rank p50/p95/p99, max, and mean on sorted pair samples; components measured
  separately with the same iteration count.
- `realistic` PASS requires all of: first-paint p50 ≤ 250 ms and p95 ≤ 500 ms, select-walk
  p50 ≤ 250 ms and p95 ≤ 500 ms, `Cleanup.pageSize` == 200, `Cleanup.maxSelectionCount` == 50,
  the pinned review snapshot limit == 5,000, `ReviewChip.default` == `.unreviewed`, every count
  field equal to the plan, the two counters differing by exactly the zero-content count, the
  retired 5,000-row snapshot identical to the plan (order and fields), the gated first-paint
  page identical to the plan, the gated walk identical to the plan, every chip's first page and
  full walk identical to the plan, the R1 secondary counts and page identical to the plan, and
  the probe classes present. A page-size, cap, or snapshot-limit change also fails, so a silent
  limit change cannot look like a pass. Only `realistic` sets the exit status.

## Fidelity limits — read these before quoting a number

- **Warm pages, default SQLite settings.** The vault is written and read in one process.
  SQLite runs with the default WAL configuration, which auto-checkpoints at 1000 pages, so
  most of the file is already in the main database and the OS page cache is hot by the time
  measurement starts. Only the single `first_call` samples are cold-ish. A true cold start
  (app relaunch, cold cache) is not measured here.
- **macOS host, not iPhone hardware.** The vault also holds ~39.5k OCR lines against the
  device vault's 547,855, and there is no concurrent ingest during the measured calls. A PASS
  here is headroom, not a device guarantee; an iPhone is expected to exceed these numbers.
- **One page, not a scroll session.** Both gated shapes stop at the first 200-tile chip page,
  and the gated walk stops at the 50-cap on that page. Later pages (the walk's own page budget
  allows them), `cleanupCandidate(assetID:)` re-reads for selection reconciliation, and the
  full chip walks are checked for correctness and timed once, but their per-call latency is
  not gated.
- **The snapshot pair is pinned to `reviewRowsLimit = 5,000`, copied from
  `AppModel.reviewRowsLimit`.** AppModel is a SwiftUI/PhotoKit file and is not linked here, so
  the constant is duplicated and checked. That pair is a secondary diagnostic; if the app drops
  `loadReview()` entirely, this harness should drop the pair with it.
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
