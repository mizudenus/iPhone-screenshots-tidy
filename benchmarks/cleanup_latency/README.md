# C0 cleanup candidate-read latency benchmark

Pre-device latency gate for Phase 4 reviewed deletion. Measures the read the Cleanup
screen performs when it opens: `VaultDatabase.cleanupCandidates()` with the shipped
`Cleanup.candidateLimit` (500).

That query has **no SQL LIMIT**. It scans every eligible row, does a per-candidate card
read plus JSON decode (`contentCardCountLocked`), reads the first two OCR lines for each
row's snippet, and only then applies `prefix(limit)` in Swift
(`VaultDatabase.swift:1170-1232` at `71bb35f`). That is an N+1 read pattern: correctness
was pinned by reviewers, cost was not. Sentinel's re-review
(`reports/governance/phase4-code-scope-rereview-2026-12-14.md`) makes this a gate before
any device deletion run, on a synthetic 14,979-row vault, aggregate p50/p95 only.

## Budget

Atlas's provisional budget, reported as provisional until measured:

| Metric | Bound |
|---|---|
| p50 | ≤ 250 ms |
| p95 | ≤ 500 ms |

The harness enforces these numbers and exits non-zero on FAIL. Changing the budget is
Atlas's call, not the harness's.

## What it builds

A deterministic synthetic vault, generated in process through the production write API
(`register` → `markIndexing` → `saveOCR` → `markIndexed` → `createCard` → `setDecision`):

- 14,979 assets (the Phase 1 exit device count), 331 left `pending` so the
  `state = 'indexed'` predicate is real.
- ~40,000 OCR lines (13,173 text-bearing assets × 3 lines = 39,519).
- ~10% of assets carry one card: 934 body cards (`.quote`) and 578 field cards
  (`.receipt`, so `fields_json` decoding is exercised).
- Decisions: 1,458 discard (10%), 1,780 keep (12%), 426 review (3%), 11,315 undecided.
  Keep and review are what C-DEL-1 excludes, so they exist to prove the filter runs.
- Realized eligible population: **1,994** rows (574 both reasons, 762 marked-only,
  658 saved-only) against a 500 cap, so the query does work for roughly 4× the rows it
  returns — the shape Sentinel flagged.
- Word lists are generic and fixed; every byte of text is generated here. No screenshot,
  OCR text, filename, identifier, or real vault is read. Nothing but counts and latency
  is printed.

### Profiles

| Profile | Card rate | Eligible rows | Purpose |
|---|---|---|---|
| `realistic` (default) | ~10% of assets, rate depends on decision | 1,994 | the mix Sentinel asked for |
| `dense` | 100% of indexed assets | 12,492 | pathological upper bound: the N+1 card read over the whole library, independent of any file path or decision mix |

`dense` is not a prediction about users. It is the bound the code cannot exceed while the
query is unchanged, so a budget that holds there holds for any mix.

## Build

The harness compiles the production data layer unchanged. Phase 4 files
(`Cleanup.swift`, and the cleanup section of `VaultDatabase.swift`) exist only on
`agent/iris` until C4-9/C4-10 close and Sentinel re-reviews, so against a `main` checkout
this build fails with `value of type 'VaultDatabase' has no member 'cleanupCandidates'`.
That is expected, not a harness bug.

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
Defaults: `$TMPDIR/cleanup_latency.sqlite`, no JSON, 40 iterations, `realistic`. The
database is rebuilt from scratch on every run, so runs are independent and comparable.

## Method

- One unbounded diagnostic read (`limit: 100000`) counts the true eligible population
  and is timed once. It is printed as a single sample, never as a percentile.
- 3 warm-up calls, then `iterations` measured calls of `cleanupCandidates(limit: 500)`.
  Each sample includes the database serial queue hop, because
  `AppModel.loadCleanupCandidates()` takes the same hop.
- Nearest-rank percentiles on the sorted samples; max and mean are printed too.
- PASS requires all three of: p50 ≤ 250 ms, p95 ≤ 500 ms, and the returned count equal to
  `min(500, eligible)`. A cap change away from 500 also fails, so a silent limit change
  cannot look like a pass.

## Fidelity limits — read these before quoting a number

- **Warm macOS page cache.** The vault is written and read in one process and the WAL is
  not checkpointed. A post-scan device vault also has a WAL and hot pages, so this is the
  realistic steady-state read; a cold start is not measured.
- **macOS host, not iPhone hardware.** A PASS here is headroom, not a device guarantee.
  The iPhone numbers must come from a device run.
- **Well-formed cards only.** The harness never writes a damaged card row. C4-9
  (a damaged card must not abort the read) is pinned by `ios/Harness/main.swift`, not by
  this benchmark.
- Line count does not drive C0 cost: the query reads two lines per candidate for the
  snippet regardless of the asset's real line count. The 39,519 lines are there so the
  vault is the right size and shape, not because C0 scans them.

## Privacy

Every byte is generated by this program. The harness never opens `samples/`, `reports/`,
Photos, or a real vault. Output and JSON carry counts, latency, and verdict only — no
asset identifier, filename, OCR line, card value, or device detail. Generated database
and JSON artifacts go to caller-supplied temp paths; run outputs collected as evidence
belong under the gitignored `reports/` tree.
