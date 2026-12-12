# Screenshot Vault — agent team charter

The durable, shared operating contract for every agent or bot working in this
repository. Read this before changing code, plans, or designs.

## Product north star

A local-first iPhone app for screenshots: find any screenshot by the text inside it,
capture the useful content into editable cards, organize it, and only then offer reviewed
deletion of the originals. Apple Photos text search is known to miss screenshots (the
Duolingo case), so this app owns its OCR and its own full-text index.

## Current state (2026-12-12)

- Phase 0 is complete. Real gate: 23/23 Duolingo screenshots recovered by both Vision and
  RapidOCR and returned by FTS5. 115/115 content-token recall. See
  `reports/phase0/ENGINE_DECISION.md`.
- Decision: iOS uses Apple Vision on raw images, merged Latin/zh-Hans/ja-JP passes.
  No 2× preprocessing by default. RapidOCR stays an offline Python fallback.
- Phase 1 scaffold exists in `ios/` (SwiftUI, PhotoKit, Vision, SQLite FTS5). It
  typechecks against the iOS 18.5 SDK; the database and the OCR→FTS pipeline pass macOS
  harness tests.
- Simulator gate PASSED on 2026-12-11 and re-PASSED on 2026-12-12 on merged `main` with
  the search-state deltas and vault backup exclusion: iPhone 16 Pro simulator / iOS 18.6,
  clean Photos library with the 23 samples, `indexed 23 / failed 0`, 939 OCR lines,
  `duolingo` returns 23, `backupExcluded: true`, worst p95 0.24 ms. See
  `reports/phase1/simulator/` (`gate.json` is aggregate-only). Reproduce with
  `scripts/sim_gate.sh` (headless, DEBUG `-gate` launch argument).
- Search UX wave (2026-12-12): Nova's spec ruling merged (system search-bar hint accepted
  as a Phase 1 limitation, §11.1); Iris's S0 copy, `search.state.results` identifier, and
  single settled-search VoiceOver announcement merged; DEBUG `-initial-tab` and aggregate
  `failBuckets` added. Re-gated on the merged build: 23/23, 939 lines, 23 hits,
  `backupExcluded: true`, worst p95 0.85 ms, and the S0 screen visually verified
  (`search-empty.png`). `gate.json` now has 13 keys (adds integer-only `failBuckets`).
- Physical-device gate (2026-12-13): **PASS**. Full capped run: 1,100/1,100 indexed,
  0 failed, 40,181 OCR lines, `searchHits` 50 for the fixed `duolingo` query,
  `backupExcluded: true`, worst p95 6.54 ms (gate 30 ms), `freeDiskGB` 1. Evidence:
  `reports/phase1/device/run-2026-12-13-1100-pass/` (aggregate-only, gitignored).
- Phase 1 exit (2026-12-13): Vera's review (`reports/phase1/exit-review-2026-12-13.md`,
  gitignored) is **READY TO SIGN**; all four device criteria PASS. Sentinel co-signed the
  privacy exit (`reports/governance/phase1-exit-cosign-2026-12-13.md`, tracked). Phase 2 may
  start after the follow-ups Vera lists (full-library pass, forced-failure retry test,
  VoiceOver/Dynamic Type runtime checks, low-disk preflight guard).
- Device diagnosis chain (2026-12-12/13): (1) main-actor `meta(for:)` over all 14,978
  assets caused `0x8BADF00D` scene-update watchdog kills — enumeration now runs off-main
  and stops at `scanLimit` (`PhotoLibrary.scanMetas(limit:)`); (2) the remaining per-asset
  failures were `CloudPhotoLibraryErrorDomain:1005`, an iCloud-original fetch refused
  because the phone had under 1 GB free — after freeing ~2 GB, 300/300 and then 1,100/1,100
  indexed cleanly. The fast path keeps `isNetworkAccessAllowed` to materialize offloaded
  originals for OCR; a one-shot `PHAssetResourceManager` fallback exists but was not
  needed on the passing runs (`fallbackAttempted` 0). `gate.json` now has 20 keys
  (aggregate counters only: `failDomains`, `failCodes`, `failCloud`, `failProbe`,
  `fallbackAttempted`, `fallbackSucceeded`, `freeDiskGB`).
- Scan crash fix (kept): `pendingIDs(limit: Int.max)` trapped on `Int32`; LIMIT
  binds now use `sqlite3_bind_int64`. XCUITest cannot run on this host
  (macOS 27 + Xcode 16.4 testmanagerd handshake); the simctl gate is the evidence path.
- Latency evidence: the reproducible synthetic harness in `benchmarks/latency_1000/`
  (1,000 assets / 40,000 lines) measures worst p95 12.7 ms against the 30 ms gate; the
  real-OCR harness measured 1.59 ms over 39,983 lines; the full device pass measured
  worst p95 6.54 ms over 40,181 indexed lines.
- No screenshot is ever deleted automatically. No image is copied into the vault by
  default. No uploads.

## Team roster

| Call sign | Role | Owns (write access) | Never touches |
|---|---|---|---|
| **Atlas** | Coordinator / tech lead (main session or Team leader) | `AGENTS.md`, `DEV_PLAN.md`, `docs/team/**`, integration decisions | Nothing is exclusive; final say on merges |
| **Iris** | iOS engineer | `ios/**` | `phase0/**` harness logic, product guardrails |
| **Echo** | OCR & retrieval engineer | `phase0/**`, `benchmarks/**` | `ios/**` UI, deletion UX |
| **Nova** | Product / UX designer | `docs/specs/**`, Canvas artifacts, `design/**` | production Swift/Python code |
| **Vera** | QA & privacy verifier | `tests/**`, `reports/**`, review notes | production code except test scaffolding |
| **Sentinel** | Data-governance regulator (separate model, local execution) | `reports/governance/**`, audit notes | production code unless correcting a scoped permission defect |

Only one bot writes to a path at a time. Readers and reviewers may run in parallel with a
writer as long as they do not edit the same files.

## Collaboration loop

1. **Brief.** Atlas writes a task brief: goal, scope, owned paths, acceptance criteria,
   evidence required, and dependencies.
2. **Build.** One writer executes. It reports back in the handoff format below.
3. **Review.** Echo reviews retrieval/schema changes; Vera reviews correctness, privacy,
   and test evidence; Nova reviews user-facing flows and copy. Reviewers do not silently
   rewrite the writer's work.
4. **Integrate.** Atlas accepts only with evidence. Failed gates return to the writer with
   the exact failing command and output.
5. **Record.** Decisions that outlive the task go into `DEV_PLAN.md`, an engine memo, or a
   spec. Chat history is not a durable record.

Parallelism rule: the repository now has a local-only git history (no remote). Writers use
one branch and worktree each: `agent/iris`, `agent/echo`, `agent/nova`, `agent/vera`,
`agent/sentinel` under `.worktrees/`. Atlas integrates on `main` one branch at a time after
review. Never run two writers over the same path. The mechanical procedure, shared-hardware
rules, and merge commands are in `docs/team/PARALLEL.md`.

### Handoff format

```
Task:
Status: done | blocked | needs-review
Changed: <paths>
Evidence: <commands + results, screenshots, report links>
Risks / open questions:
Next owner:
```

## Quality gates

- **iOS:** `swiftc -typecheck` against the iOS SDK on every change; `xcodebuild` and a
  simulator run once the runtime is installed. Every changed screen needs a simulator
  screenshot.
- **Retrieval:** `.venv/bin/python -m pytest phase0/tests -q` plus the Phase 0 gate must
  stay PASS. Any schema/search change needs before/after recall and latency numbers.
- **Performance:** at 1,000 assets, p95 search latency under 30 ms; ingest reports
  failures instead of skipping silently.
- **Privacy:** on-device by default, no analytics, no image copies, no uploads, no
  automatic deletion. Source-app guesses show confidence and remain correctable. Chat and
  tool output are server-bound, so treat them as an external transfer: report aggregate
  counts only, never filenames, OCR text, or device identifiers.
- **Deletion:** text review is mandatory before deleting a useful screenshot; every batch
  is confirmed in iOS and lands in Recently Deleted. No bot may weaken this.

## Phase 1 backlog

| # | Task | Owner | Evidence |
|---|---|---|---|
| 1 | Finish iOS runtime install; verify `xcodebuild` + simulator boot | Atlas / Vera | build log, `simctl list` |
| 2 | Build and run the app; fix compile/runtime issues | Iris | simulator screenshots |
| 3 | PhotoKit smoke: index real screenshots, verify progress/failure/retry | Iris | screen recording or screenshots |
| 4 | Benchmark 1,000-asset search latency and Duolingo retrieval on-device | Echo / Vera | report with p50/p95 |
| 5 | Polish search/library UX; prove the Duolingo case visually | Nova / Iris | annotated screenshots |
| 6 | Phase 1 exit review | Vera | signed checklist |

Phase 2 (capture/filter) starts only after Phase 1 exit criteria are met: 1,000
screenshots indexed, on-device Duolingo query passes, search under 30 ms, and failures are
visible and retryable.

## Hard constraints

- Keep the production target native iOS + local storage. Python remains a lab/fallback.
- Never claim a gate passed without a report or command output from the current code.
- Never fabricate simulator or device evidence. If the runtime is missing, say so.
- Do not commit or push on the user's behalf without explicit approval.
- Ask before any destructive operation, signing change, or shared-state mutation.

## Data governance (2026-12-12)

Policy: **no PII leaves this machine; mask it before any transfer to a model or server.**

- Treat every chat message, tool output, log, and report as server-bound. Screenshots,
  OCR text, filenames, Apple ID, email, phone, addresses, device names/UDIDs/serials,
  local identifiers, tokens, and keys are PII. Never print or paste them; use stable
  placeholders or aggregate counts. Keep any mapping local and git-ignored.
- Process sensitive data with local scripts that emit only counts, booleans, patterns, or
  repo-relative paths. Do not open images, the Photos database, or the vault SQLite
  database in model context.
- Gate evidence contains counts, latency, and pass/fail only. `gate.json` must not include
  filenames. The vault DB is queried from a temp copy and deleted; it is never retained in
  `reports/`. Curated, aggregate-only files are the only tracked exceptions to the
  generated-evidence ignore rule: hand-written governance audits under
  `reports/governance/` and `reports/phase0/ENGINE_DECISION.md`.
- Least privilege: Photos needs `.readWrite` because PhotoKit has no read-only access
  level, but the app calls no `performChanges` and declares no add-usage string. PhotoKit
  iCloud fetch is enabled only to load offloaded originals for OCR. Any new permission,
  entitlement, background mode, network API, or third-party SDK requires Sentinel review
  and a documented justification; the production app stays on-device.
- Sentinel audits privacy, permissions, and code scope before integration and may block a
  change. Vera confirms evidence is aggregate-only. No agent may weaken these rules.
