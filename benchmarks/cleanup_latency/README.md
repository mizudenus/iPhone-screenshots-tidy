# C0 cleanup first-page latency benchmark (Phase 4 R1)

Pre-device latency gate for Phase 4 reviewed deletion. Measures what the Cleanup screen
waits for when it opens: `CleanupView.loadFirstPage()` starts two vault reads
concurrently (`CleanupView.swift:1271` at `717c6a8`):

```swift
async let countsResult = model.loadCleanupCounts()   // VaultDatabase.cleanupCounts()
async let pageResult   = model.loadCleanupPage(filter: .all, after: nil)
                                                     // cleanupPage(limit: Cleanup.pageSize)
```

Both land on the database's serial queue, so the wall time the user sees is the serialized
pair, not the faster of the two. **That pair is the gated measurement.** The single-query
components are printed as diagnostics.

R1 replaced the old two-class `cleanupCandidates(limit: 500)` N+1 read with:

- `cleanupCounts()` (`VaultDatabase.swift:1232`) — one indexed-row pass with a correlated
  `EXISTS` OCR-content test, plus a decode of the whole `card` table through the C4-9
  tolerant path to decide card content. It produces every filter chip's number at once, so
  the UI issues it once per first-page load, not once per filter.
- `cleanupPage(filter:after:limit:)` (`VaultDatabase.swift:1287`) — keyset page on
  `(created_at DESC, id ASC)`; SQL narrows to indexed rows with an OCR-content or card row,
  then the Swift content rule and the filter decide the row. Page size is
  `Cleanup.pageSize` = 200 (`Cleanup.swift:21`), large enough to hold the 50-tile
  selection cap, so Select All never needs a second page. No OCR text and no snippet is
  loaded.

The old harness measured `cleanupCandidates`; it would have kept compiling against a
`cleanupCandidates`-shaped shim and certified nothing, so it was rewritten, not patched.

## Budget

Atlas's budget (DEV_PLAN decision log, 2026-12-14), on the synthetic realistic vault:

| Metric | Bound |
|---|---|
| first-page p50 | ≤ 250 ms |
| first-page p95 | ≤ 500 ms |

"First page" = the `cleanupCounts()` + `cleanupPage(.all, nil, 200)` pair above. Only the
`realistic` profile is gated. `dense` is a **diagnostic upper bound**, not a gate: it
prints PASS/FAIL and never changes the exit status. Changing the budget is Atlas's call,
not the harness's.

## What it builds

A deterministic synthetic vault, generated in process through the production write API
(`register` → `markIndexing` → `saveOCR` → `markIndexed` → `createCard` → `setDecision`):

- 14,979 assets (the Phase 1 exit device count), 331 left `pending` so the
  `state = 'indexed'` predicate is real. 14,648 are indexed.
- 39,519 OCR lines (13,173 text-bearing assets × 3 lines).
- 1,512 cards: 934 body cards (`.quote`) and 578 field cards (`.receipt`, so
  `fields_json` decoding is exercised).
- Decisions on indexed rows only: 1,430 discard (10%), 1,740 keep (12%), 416 review (3%),
  11,062 undecided.
- 338 indexed rows carry no usefulness score. Under R1 that is a **positive** probe: a
  content-bearing row with a NULL score must still be a candidate, so a regression that
  puts `score IS NOT NULL` back into the predicate shows up as missing rows.
- Realized `realistic` population: **13,330** reviewable rows (11,818 text-only, 157
  card-only, 1,355 both). 1,318 indexed rows have no reviewable content and must stay out
  of All while remaining reachable through No text to review.
- All filter chips are exercised on a real page, and All is additionally walked to
  exhaustion (67 pages) so the keyset contract is checked end to end.
- The synthetic creation dates are strictly increasing, so the shipped
  `(created_at DESC, id ASC)` order equals "newest index first" and the plan can state the
  expected page order without sorting anything at measurement time.
- Word lists are generic and fixed; every byte of text is generated here. No screenshot,
  OCR text, filename, identifier, or real vault is read. Nothing but counts and latency
  is printed.

### Profiles

| Profile | Card rate | Reviewable rows | Purpose |
|---|---|---|---|
| `realistic` (default) | ~10% of assets, rate depends on decision | 13,330 | the mix Sentinel asked for; **gates the exit status** |
| `dense` | 100% of indexed assets | 14,648 | pathological upper bound: the counts card decode plus the page card decode over the whole library; **diagnostic only** |

`dense` is not a prediction about users. It is the bound the code cannot exceed, and it is
not enforced because it is a diagnostic, not a shipping condition. In dense every indexed
row is reviewable, so the zero-content probe class is absent there and the harness reports
that check as n/a rather than failing it.

## Measured (2026-12-14, macOS host, R1 data layer at `717c6a8`)

Aggregate samples from this machine; absolute numbers move with host load.

| Profile | iterations | gated pair p50 | p95 | p99 | max | first call | verdict |
|---|---|---|---|---|---|---|---|
| `realistic` | 40 | 47.0 ms | 111.1 ms | 235.3 ms | 235.3 ms | 48.8 ms | **PASS** (gate) |
| `realistic` | 40 | 47.6 ms | 51.0 ms | 53.2 ms | 53.2 ms | 48.5 ms | **PASS** (gate) |
| `realistic` | 40 | 44.8 ms | 46.9 ms | 48.1 ms | 48.1 ms | 46.8 ms | **PASS** (gate) |
| `realistic` (committed source) | 40 | 50.4 ms | 64.9 ms | 78.4 ms | 78.4 ms | 55.6 ms | **PASS** (gate) |
| `dense` (diagnostic) | 30 | 90.8 ms | 110.3 ms | 110.9 ms | 110.9 ms | 94.9 ms | PASS (not gated) |

Component split on the same runs (`cleanupCounts` alone / `cleanupPage` alone, p50/p95):

| Run | counts | page |
|---|---|---|
| realistic #1 | 19.1 / 25.4 ms | 29.3 / 32.2 ms |
| realistic #2 | 17.9 / 20.5 ms | 29.3 / 31.7 ms |
| realistic #3 | 17.3 / 19.2 ms | 28.3 / 39.2 ms |
| realistic (committed source) | 20.6 / 27.3 ms | 29.2 / 33.7 ms |
| dense | 55.0 / 62.3 ms | 33.2 / 36.7 ms |

The gated pair is close to the sum of the components, which is what a serial queue does.
The p50 stayed in a 44.8–50.4 ms band across four runs; run #1's 235 ms max is a host
spike (p99 equals max: one slow sample) and run #4's p95 is the highest non-spike value.
The full walk took 1.06–1.10 s over 67 pages (realistic) and 1.45 s over 74 pages
(dense), as a single sample.

For context, not as a like-for-like comparison: the previous harness measured the old
`cleanupCandidates(limit: 500)` read at 34.0 ms p50 / 37.3 ms p95 on this profile and host.
The R1 first page is a different pair of queries (counts over the card table plus one
page), so the two numbers answer different questions.

## Build

The harness compiles the production data layer unchanged. On a checkout older than the R1
merge (`717c6a8`) the build fails with
`type 'Cleanup' has no member 'candidateLimit'` / `value of type 'VaultDatabase' has no
member 'cleanupCandidates'`: the old API is gone, and that is expected for the old tree.

Run from the repository root **of a worktree at or after R1**:

```sh
swiftc -O -swift-version 5 \
  benchmarks/cleanup_latency/main.swift \
  ios/ScreenshotVault/Data/Models.swift \
  ios/ScreenshotVault/Data/Review.swift \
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

To pin a specific commit without touching a worktree, export its data layer first:

```sh
mkdir -p /tmp/c0-src && git -C .worktrees/echo archive 717c6a8 ios/ScreenshotVault/Data \
  | tar -x -C /tmp/c0-src
# then substitute /tmp/c0-src/ios/ScreenshotVault/Data/*.swift for ios/ScreenshotVault/Data/*.swift
```

## Run

```sh
/tmp/cleanup_latency /tmp/c0.sqlite /tmp/c0.json 40 realistic
/tmp/cleanup_latency /tmp/c0_dense.sqlite /tmp/c0_dense.json 30 dense
```

Positional arguments: `[database-path] [json-output-path] [iterations] [profile]`.
Defaults: `$TMPDIR/cleanup_latency.sqlite`, no JSON, 40 iterations, `realistic`. An empty
JSON argument means "no JSON". The database is rebuilt from scratch on every run, so runs
are independent and comparable.

Two safety rules protect the caller-supplied database path, because the harness deletes
and rebuilds its target:

- The path must resolve inside a temp root (`$TMPDIR`, `/tmp`, `/var/tmp`,
  `/var/folders`). Anything else is refused before any file operation, so a path that
  could be a copy of a real vault is never touched.
- When a database, `-shm`, or a non-empty `-wal` already exists at the path, a
  `<path>.cleanup_latency` marker sidecar must be present. The harness writes that marker
  before opening its own database. An existing file family without the marker is refused,
  never deleted.

`iterations` must be an integer ≥ 20; a smaller sample exits 2 with a message instead of
reporting an empty sample as a PASS.

### Negative checks (exercised, 2026-12-14)

| Check | Command shape | Result |
|---|---|---|
| zero iterations | `… 0 realistic` | `error: iterations must be >= 20 (got 0)…`, exit 2, no database created |
| path outside temp roots | `… /Users/<repo>/fake_vault.sqlite …` | `error: refusing to write or delete a database outside the harness temp roots…`, exit 2, no file created |
| unmarked existing file | `printf 'pretend vault copy' > /tmp/x.sqlite` then run on it | `error: refusing to delete an existing database at the target path: no .cleanup_latency marker sidecar…`, exit 2, SHA-256 unchanged |
| oracle teeth | scratch oracle requiring a non-NULL score (the old rule) | `counts_match_plan`, `filter_totals_match_plan`, `first_page_matches_plan`, `full_walk_matches_plan_order`, `filter_pages_match_plan`, `unscored_rows_included` all FAIL, `oracle: FAIL`, exit 1 |

The teeth check is the proof that the oracle is not the query restated: a one-line change
to the oracle's rule turns the realistic gate red without touching the measured code.

## Method

- The pure asset plan is the oracle. The expected `CleanupGridCounts` (all nine fields),
  each filter's expected row set, the exact expected page order, and the probe-class
  presence are derived from the plan alone and compared with the query result. A drift
  between the R1 content rule and the SQL shows up as a FAIL even when latency is fine.
- Every returned row is compared field by field with its plan: `createdAt`, `decision`,
  `score`, `lineCount`, `cardCount`, `hasOCRText`, `hasCardContent`, `hasContent`. The
  page's `nextCursor` must be the last returned row and `hasMore` must equal
  "population > page size".
- Probe classes are generated so the checks cannot be vacuous: zero-content indexed rows
  (must be out of All, in No text to review), card-only rows, text-only rows, and
  content-bearing rows with a NULL score (must be in). `probe_classes_present` fails if the
  realistic profile loses any of them.
- One cold first-page pair is timed once and printed as `first_call`; it is never folded
  into a percentile. One full keyset walk of All is timed once as `full_walk` and checked
  for order, duplicates, cursor consistency, and termination.
- The other three filters each get one timed first page, which also exercises the
  skip-and-fill path (`inCard` must skip card rows with no content; `noContent` must skip
  card-only rows).
- 3 warm-up pairs, then `iterations` measured pairs. Each sample includes the database
  serial queue hop both AppModel loaders take. Components are measured separately with the
  same iteration count.
- Nearest-rank p50/p95/p99, max, and mean on the sorted pair samples.
- `realistic` PASS requires all of: pair p50 ≤ 250 ms, pair p95 ≤ 500 ms, `Cleanup.pageSize`
  == 200, every count field equal to the plan, every filter total equal to the plan, the
  first page identical to the plan's newest 200 eligible rows (order and fields), no
  content-free row in All, the full walk identical to the plan order, all three other
  filter pages identical to plan, the probe classes present, and every unscored
  content-bearing row included. A page-size change also fails, so a silent limit change
  cannot look like a pass. Only `realistic` sets the exit status.

## Fidelity limits — read these before quoting a number

- **Warm pages, default SQLite settings.** The vault is written and read in one process.
  SQLite runs with the default WAL configuration, which auto-checkpoints at 1000 pages, so
  most of the file is already in the main database and the OS page cache is hot by the time
  measurement starts. Only the single `first_call` sample is cold-ish. A true cold start
  (app relaunch, cold cache) is not measured here.
- **macOS host, not iPhone hardware.** The vault also holds ~39.5k OCR lines against the
  device vault's 547,855, and there is no concurrent ingest during the measured calls. A
  PASS here is headroom, not a device guarantee; an iPhone is expected to exceed these
  numbers.
- **One first page, not a scroll session.** The measurement stops at the first 200-tile
  page plus the counts call. Later pages, `cleanupCandidate(assetID:)` re-reads for
  selection reconciliation, and the full walk are checked for correctness and timed once,
  but their per-call latency is not gated.
- **Well-formed rows only.** `saveOCR` drops whitespace-only lines and `createCard` rejects
  empty content, so the SQL/Swift whitespace-parity case and the damaged-card case cannot
  be produced through the write API. Those are pinned by `ios/Harness/main.swift`, not by
  this benchmark.
- Line count does not drive C0 cost: the counts query tests content existence per row and
  the page reads card rows only. The 39,519 lines are there so the vault is the right size
  and shape.

## Privacy

Every byte is generated by this program. The harness never opens `samples/`, `reports/`,
Photos, or a real vault. Output and JSON carry counts, latency, and verdict only — no asset
identifier, filename, OCR line, card value, or device detail. Generated database, marker,
and JSON artifacts go to caller-supplied temp paths; run outputs collected as evidence
belong under the gitignored `reports/` tree.
