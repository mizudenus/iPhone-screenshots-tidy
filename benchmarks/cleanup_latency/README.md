# C0 cleanup candidate-read latency benchmark

Pre-device latency gate for Phase 4 reviewed deletion. Measures the read the Cleanup
screen performs when it opens: `VaultDatabase.cleanupCandidates()` with the shipped
`Cleanup.candidateLimit` (500).

That query has **no SQL LIMIT**. It scans every eligible row, does a per-candidate card
read plus JSON decode (`contentCardCountLocked`), reads the first two OCR lines for each
row's snippet, and only then applies `prefix(limit)` in Swift
(`VaultDatabase.swift:1212-1276`, with `contentCardCountLocked` at `:1117`, both at
`6ecdaff`). That is an N+1 read pattern: correctness
was pinned by reviewers, cost was not. Sentinel's re-review
(`reports/governance/phase4-code-scope-rereview-2026-12-14.md`) makes this a gate before
any device deletion run, on a synthetic 14,979-row vault, aggregate p50/p95 only.

## Budget

Atlas's provisional budget, reported as provisional until measured:

| Metric | Bound |
|---|---|
| p50 | ≤ 250 ms |
| p95 | ≤ 500 ms |

Only the `realistic` profile is gated. `dense` is a **diagnostic upper bound**, not a
gate (DEV_PLAN `10ff808`): it prints PASS/FAIL and never changes the exit status. The
harness enforces the numbers for `realistic` and exits non-zero on FAIL. Changing the
budget is Atlas's call, not the harness's.

## What it builds

A deterministic synthetic vault, generated in process through the production write API
(`register` → `markIndexing` → `saveOCR` → `markIndexed` → `createCard` → `setDecision`):

- 14,979 assets (the Phase 1 exit device count), 331 left `pending` so the
  `state = 'indexed'` predicate is real. 14,648 are indexed.
- 39,519 OCR lines (13,173 text-bearing assets × 3 lines).
- 1,512 cards: 934 body cards (`.quote`) and 578 field cards (`.receipt`, so
  `fields_json` decoding is exercised).
- Decisions are counted on indexed rows only: 1,430 discard (10%), 1,740 keep (12%),
  416 review (3%), 11,062 undecided. Keep and review are what C-DEL-1 excludes, so they
  exist to prove the filter runs.
- 338 indexed rows are left **unscored** (about 3% of the undecided rows, mostly
  card-bearing). They are a negative probe class: an unscored undecided row is never a
  candidate even when it has a saved card, so the oracle's exclusion check is not
  vacuous.
- Realized `realistic` eligible population: **1,980** rows (574 both reasons, 762
  marked-only, 644 saved-only; 1,856 have a snippet) against a 500 cap, so the query does
  work for roughly 4× the rows it returns — the shape Sentinel flagged.
- Word lists are generic and fixed; every byte of text is generated here. No screenshot,
  OCR text, filename, identifier, or real vault is read. Nothing but counts and latency
  is printed.

### Profiles

| Profile | Card rate | Eligible rows | Purpose |
|---|---|---|---|
| `realistic` (default) | ~10% of assets, rate depends on decision | 1,980 | the mix Sentinel asked for; **gates the exit status** |
| `dense` | 100% of indexed assets | 12,154 | pathological upper bound: the N+1 card read over the whole library, independent of any file path or decision mix; **diagnostic only** |

`dense` is not a prediction about users. It is the bound the code cannot exceed while the
query is unchanged, so a budget that holds there holds for any mix — and it is not
enforced, because it is a diagnostic, not a shipping condition.

## Measured (2026-12-14, macOS host, Iris phase-4 data layer at `6ecdaff`)

Aggregate samples from this machine; absolute numbers move with host load.

| Profile | iterations | first call | p50 | p95 | p99 | max | verdict |
|---|---|---|---|---|---|---|---|
| `realistic` | 40 | 38.6 ms | 34.0 ms | 37.3 ms | 38.0 ms | 38.0 ms | PASS (gate) |
| `dense` (diagnostic) | 30 | 227.9 ms | 225.4 ms | 235.1 ms | 281.1 ms | 281.1 ms | PASS (not gated) |

Repeat runs on the same host stayed in these bands (`realistic` p95 37.3–39.9 ms,
`dense` p95 235.1–285.7 ms), so treat the table as a representative run, not a fixed
fingerprint.

## Build

The harness compiles the production data layer unchanged. Phase 4 merged at `1c90ee3`,
so a current `main` checkout compiles. On a checkout older than the Phase 4 merge the
build fails with `value of type 'VaultDatabase' has no member 'cleanupCandidates'`; that is
expected for the old tree, not a harness bug.

Run from the repository root **of a worktree that contains the Phase 4 code**:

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
mkdir -p /tmp/c0-src && git -C .worktrees/iris archive <sha> ios/ScreenshotVault/Data \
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
reporting `0 realistic` as a PASS.

## Method

- The pure asset plan is the oracle. The expected eligible count, both reason classes,
  snippet coverage, and the exact eligible identifier set are derived from the plan alone
  (`expectation(of:)`), never from the query helper, and compared with the query result.
  A drift between `CleanupEligibility` and the SQL shows up as a FAIL even when latency is
  fine.
- Negative probe classes are generated so the exclusions are testable: unscored undecided
  rows with a card (must be excluded), undecided rows with text but no card (must be
  excluded), discard rows with no text and no card (must be excluded). The
  `negative_classes_present` check fails if the unscored class is ever missing.
- One cold first call (statement prepare plus first page reads) is timed once and printed
  as a single `first_call` sample. It is never folded into a percentile.
- One unbounded diagnostic read (`limit: 100000`) counts the true eligible population
  and is timed once, also as a single sample.
- 3 warm-up calls, then `iterations` measured calls of `cleanupCandidates(limit: 500)`.
  Each sample includes the database serial queue hop, because
  `AppModel.loadCleanupCandidates()` takes the same hop.
- Nearest-rank p50/p95/p99, max, and mean on the sorted samples.
- `realistic` PASS requires all of: p50 ≤ 250 ms, p95 ≤ 500 ms, the returned count equal
  to `min(500, plan eligible)`, the eligible population and both classes equal to the
  plan, the eligible identifier set equal to the plan, no keep/review rows, no unscored
  undecided rows, no content-free rows, and consistent reasons. A cap change away from 500
  also fails, so a silent limit change cannot look like a pass. Only `realistic` sets the
  exit status.

## Fidelity limits — read these before quoting a number

- **Warm pages, default SQLite settings.** The vault is written and read in one process.
  SQLite runs with the default WAL configuration, which auto-checkpoints at 1000 pages,
  so most of the file is already in the main database and the OS page cache is hot by the
  time measurement starts. Only the single `first_call` sample is cold-ish. A true cold
  start (app relaunch, cold cache) is not measured here.
- **macOS host, not iPhone hardware.** The vault also holds ~39.5k OCR lines against the
  device vault's 547,855, there is no concurrent ingest during the measured calls, and the
  harness calls `cleanupCandidates` directly on the database serial queue — it does not
  model the detached-task hop the app's C4-10 row-removal path adds, or any SwiftUI work.
  A PASS here is headroom, not a device guarantee; an iPhone is expected to exceed these
  numbers, and `dense` is a diagnostic upper bound rather than a shipping condition.
- **Well-formed cards only.** The harness never writes a damaged card row. C4-9
  (a damaged card must not abort the read) is pinned by `ios/Harness/main.swift`, not by
  this benchmark.
- Line count does not drive C0 cost: the query reads two lines per candidate for the
  snippet regardless of the asset's real line count. The 39,519 lines are there so the
  vault is the right size and shape, not because C0 scans them.

## Privacy

Every byte is generated by this program. The harness never opens `samples/`, `reports/`,
Photos, or a real vault. Output and JSON carry counts, latency, and verdict only — no
asset identifier, filename, OCR line, card value, or device detail. Generated database,
marker, and JSON artifacts go to caller-supplied temp paths; run outputs collected as
evidence belong under the gitignored `reports/` tree.
