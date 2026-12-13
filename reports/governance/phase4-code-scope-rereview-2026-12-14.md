# Phase 4 code-scope re-review — C4-1…C4-8 closure at `71bb35f`

**Date:** 2026-12-14  
**Owner:** Sentinel · Data Governance Officer  
**Commit under review:** `71bb35f` (`agent/iris`), parent `8f64ac3`  
**Main at review:** `74505b8`; `agent/sentinel` is fast-forwarded to main.  
**Canonical conditions:** C-DEL-1…7 in `reports/governance/phase4-scope-review-2026-12-13.md`; code conditions C4-1…C4-8 in `reports/governance/phase4-code-scope-review-2026-12-13.md` (merged at `a1fb7fd`).  
**Verdict:** **APPROVED WITH CONDITIONS** — C4-1…C4-8 are closed for the specified cases except the C4-6 decode residual below. Do not merge `71bb35f` to `main` until **C4-9** and **C4-10** are fixed and re-reviewed. No PhotoKit deletion, device run, signing change, or gate-key change is authorized by this review.

## Scope and independent evidence

- `71bb35f` is one commit on `8f64ac3`: 6 files, +1034/−181, all `ios/**` (Harness, AppModel, RootView, Cleanup, VaultDatabase, CleanupView). No docs, reports, `Info.plist`, entitlement, background mode, schema migration, or gate-key change.
- `git merge-tree --write-tree main 71bb35f` is clean: tree `42708c00b01d810cb37b79bc1eee1128c5694028`. The branch predates main only in docs/reports not present in this commit.
- I independently re-ran `ios/Harness/run.sh` against a clean archive of `71bb35f`: **869 checks passed, 0 failed, exit 0**. This supersedes the Iris/Atlas-reported 869/869.
- I independently built `71bb35f` for iOS Simulator, Debug and Release, with `CODE_SIGNING_ALLOWED=NO`: **both BUILD SUCCEEDED, exit 0**.
- A strict-concurrency build (`SWIFT_STRICT_CONCURRENCY=complete`) exited 0 but emitted a warning on the new cleanup path: `AppModel.swift:803`, sending the main-actor-isolated `environment` to the `@concurrent` `CleanupDeletion.run` risks data races; Swift 6 treats it as an error. This is the basis of C4-10 below. Other warnings are pre-existing and outside this delta.
- No PhotoKit deletion was run. I did not open the Photos database, the vault SQLite database, screenshots, or any real-library content. All fixtures referenced below are synthetic. Aggregate evidence only; no PII.

## Per-condition closure

| Condition | Status | Evidence and residual |
|---|---|---|
| **C4-1** — Re-verify reviewed snapshot before mutation | **CLOSED** | `CleanupDeletion.run` checks access, an existing marker, then `await env.verifySnapshot()` before the marker write and the single delete (`Cleanup.swift:370-405`). Harness stale-line and stale-card runs stop at `["access", "marker", "verify"]` with zero marker writes, PhotoKit calls, row removals, and marker clears (`main.swift:3083-3136`). |
| **C4-2** — Invalidate acknowledgements on snapshot change | **CLOSED** | Exact item-equality retention; a nil prepare returns `snapshotFailedState()` clearing batch and acknowledgements; candidate reload uses a coarse count check and the exact check runs on reopen (`Cleanup.swift:209-259`; `CleanupView.swift:762-790,904-940`). Harness covers changed line, changed candidate, removal from batch, no previous batch, and failed snapshot (`main.swift:2814-2898`). |
| **C4-3** — Failed marker clear must not report the marker gone | **CLOSED** | `CleanupMarkerFile.clear() -> Bool` returns `!exists`; `clearCleanupMarker` sets the pending flag from the file; `markerClearFailed` keeps the flow blocked (`Cleanup.swift:631-640`; `AppModel.swift:781,892-900`). A `0o555` parent-directory harness case proves the file remains and the clear reports false (`main.swift:2976-2997`); a run-level fake proves the blocked copy (`main.swift:3184-3198`). |
| **C4-4** — Never clear the marker without row removal | **CLOSED** | `CleanupMarkerDecision.clearAfterReconcile` keeps the marker for a nil database, nil removal, an unresolved plan, or an incomplete removal, and clears only after complete removal (`Cleanup.swift:664-686`). Harness covers all five branches (`main.swift:3256-3312`). The app passes `databaseAvailable: database != nil` and the actual removal (`AppModel.swift:855-868`). |
| **C4-5** — Exact approved Recently Deleted copy | **CLOSED** | Footer and index-failure body are the exact approved sentence; confirm body, restore sentence, and `unverified` are exact strings (`Cleanup.swift:739-787`). Nova §8 ruling 14 (`89e6ca5`, merged `74505b8`) approves `unverified` as status/uncertainty copy, not a retention claim. Harness asserts whole-string equality, not only forbidden words (`main.swift:3368-3400`). |
| **C4-6** — SQL/Swift card-content parity | **CLOSED for the specified parity cases; PARTIAL for damaged cards** | SQL now tests only card-row existence; one Swift rule decides content (`Cleanup.cardHasContent`) in both the candidate count and the review snapshot (`Cleanup.swift:22-43`; `VaultDatabase.swift:1162-1233`). Synthetic raw-card fixtures cover an empty-valued field, a whitespace-only body, and a real field value under a whitespace body; the harness checks every candidate count against the live Swift rule and the limit (`main.swift:2626-2742`). Residual: a malformed `fields_json` row newly throws out of `cleanupCandidates` — **C4-9**. C0 latency at 14,979 assets is unmeasured — device-gate item below. |
| **C4-7** — No trapping duplicate-ID uniquing | **CLOSED** | First-wins `byIdentifier`; `isWellFormed` rejects duplicates; prepare and verify reject a non-well-formed batch; a duplicated batch produces zero recorder events (`Cleanup.swift:136-138,196-203`; `AppModel.swift:718-721,743-746`). Harness covers the map, the flag, and the no-op run (`main.swift:2900-2916,3231-3240`). |
| **C4-8** — Pin `requestFailed` + absence behavior | **CLOSED** | `.unverified` is a claim bucket, not a row-retention bucket; a failed request plus successful absence still removes rows; a nil after-fetch removes only already-gone rows. Comment and tests pin both directions (`Cleanup.swift:274-323`; `main.swift:3058-3081,3200-3229`). |

## New conditions (close before merge)

### C4-9 (C4-6 residual) — One damaged card must not abort the whole C0 read

**Risk.** `captureCard(from:)` throws for an unknown kind, an unreadable date, or a malformed `fields_json`; `decodeFields` throws for invalid JSON or a non-string value (`VaultDatabase.swift:1122-1153,1827-1838`). `contentCardCountLocked` calls `cardsLocked` and propagates that throw (`VaultDatabase.swift:1057-1080`), and `cleanupCandidates` does not catch it (`VaultDatabase.swift:1198-1233`). `loadCleanupCandidates` wraps the call in `try?` and returns nil (`AppModel.swift:695-700`), so `CleanupView` enters `.failed` with the vault-unreadable state (`CleanupView.swift:922-925`). A single damaged card row on any eligible asset therefore makes Cleanup unavailable for the entire library. The new decode path introduced this regression; no fixture covers it.

**Required fix.** Treat an undecodable card as **content-free** for candidate counting and review content, not as a reason to fail the candidate read. An unreadable card cannot be reviewed, so it must never make an asset eligible through card content. Valid candidates must still be returned. `cleanupReviewContent` should return the OCR lines and the readable cards (empty card list for a damaged card), or a defined nil only when the lines themselves are unreadable. Add a harness fixture that inserts a malformed `fields_json` card (and, separately or together, an unknown kind) and asserts: the candidate read succeeds; the damaged card's asset is not eligible via card content; valid candidates and counts are unchanged; no trap occurs; and a damaged card on a text asset still yields a text candidate with zero cards. Do not count the damaged row as content and do not swallow it into a false eligible card.

### C4-10 (C4-1/C4-3/C4-4 orchestrator isolation) — Keep the environment on the main actor and row removal off it

**Risk.** `AppModel` is `@MainActor`; `CleanupDeletion.run` is a nonisolated `async` function and is `@concurrent` under the compiler's concurrency model. The strict-concurrency build warns at `AppModel.swift:803` that sending the main-actor-isolated `environment` to `CleanupDeletion.run` risks data races. The synchronous closures that mutate main-actor state — `writeMarker` setting `cleanupMarkerPending = true` (`AppModel.swift:779-782`) and `clearMarker` calling `clearCleanupMarker()` (`AppModel.swift:801,892-900`) — can run on the cooperative pool. `removeRows` reads `self.database` (`AppModel.swift:795-800`) from the same nonisolated context. Separately, when the orchestrator's continuation is on the main actor, the synchronous `removeRows` closure calls `VaultDatabase.removeDeletedAssets`, which uses `queue.sync` (`VaultDatabase.swift:1266-1269`), blocking the main actor; the prior `retryCleanupIndexUpdate` and launch reconciliation deliberately used `Task.detached` for this work (`AppModel.swift:815,859`).

**Required fix.** Make the orchestrator's actor isolation explicit. Either mark `CleanupDeletion.run` `@MainActor` and make `removeRows` async, or make every state-touching closure explicitly main-actor/async and hop with `await`. Make row removal async and run `removeDeletedAssets` in a detached task, restoring the prior off-main behavior. Keep the harness fakes; they are harness-only and do not need to change shape beyond the `async` closure. Re-run the strict-concurrency build and confirm the `AppModel.swift:803` warning is gone; re-run the harness. This is a correctness/liveness fix, not a C-DEL data-scope change; no new data collection or network is implied.

## Device-gate item (not a merge blocker)

**C0 latency at scale.** `cleanupCandidates` has no SQL `LIMIT`; it scans every eligible row, performs a per-candidate card read and decode (`contentCardCountLocked`), then applies `prefix(limit)` in Swift (`VaultDatabase.swift:1170-1232`). That is an N+1 read pattern. Correctness is pinned, but the 14,979-asset C0 latency is unmeasured. Before any device deletion gate, Vera should measure C0 on a synthetic 14,979-row vault (aggregate p50/p95 only; no real library content) against an agreed budget. If it exceeds the budget, optimize before device use. This is a responsiveness gate, not a privacy finding, and it does not authorize a PhotoKit deletion.

## Answers to the three scrutiny points

**(i) C4-6 decode failure.** Yes — rule it before merge as **C4-9**. C4-6's valid-row parity is closed, but the new decode inside the candidate loop converts one damaged card into an all-library Cleanup outage. The fix is per-card fail-closed decoding, not reverting the one Swift content rule. C0 latency remains a Vera device-gate measurement, not a merge condition.

**(ii) Environment-injected orchestrator.** The fake recording adapter is acceptable as a harness-only test double; it is not production surface and its events are aggregate. The app-side wiring is not safe yet: the orchestrator crosses the main-actor boundary with a main-actor-captured environment, and row removal is synchronous. **C4-10** must be fixed before merge.

**(iii) C4-5 screenshots.** Local synthetic-fixture screenshots that are gitignored are acceptable as non-committed visual evidence; they contain no real user data and do not enter the repository. The two C4-5 strings are independently pinned by exact harness assertions. I cannot inspect the images or the rendered UI from this review; tap paths, VoiceOver, Dynamic Type, Recently Deleted placement, iCloud-only behavior, and device marker-clear failure remain **NOT INSPECTABLE**.

## Observations (not conditions)

- `CleanupDeletion.run` checks `isWellFormed` but not `isReviewable` (`Cleanup.swift:378`). The UI cannot construct an unreviewable batch, and the run would still verify content; consider adding the guard as defense in depth.
- A `markerClearFailed` result reuses the interrupted-cleanup copy and hides the completed batch counts (`Cleanup.swift:816-823`). It claims no success and no marker-gone state, so it is safe; a counts line would be clearer.
- An unreadable marker still cannot be reconciled by the interrupted state's Try Again; the flow is fail-closed but can look wedged. This was noted in the prior review and is unchanged in `71bb35f`; it is not a data risk and not part of this closure.
- The coarse acknowledgement retention on a candidate reload can keep an ack when counts and reasons match but body text changed; the exact check on reopen and the T2 verify prevent deletion of unreviewed content. No safety gap.
- Existing on-demand PhotoKit thumbnail/OCR fetches still set `isNetworkAccessAllowed = true`; the deletion adapter uses nil options. This is the pre-existing, spec-permitted path, not a C-DEL-5 regression.

## Evidence ledger

| Gate | Result | Scope |
|---|---|---|
| Harness at `71bb35f` | **869 passed, 0 failed, exit 0** (Sentinel rerun) | Synthetic data-layer harness; no PhotoKit |
| Xcode Debug build at `71bb35f` | **BUILD SUCCEEDED, exit 0** | iOS Simulator, `CODE_SIGNING_ALLOWED=NO` |
| Xcode Release build at `71bb35f` | **BUILD SUCCEEDED, exit 0** | iOS Simulator, `CODE_SIGNING_ALLOWED=NO` |
| Strict-concurrency build at `71bb35f` | Exit 0 with new-path warning at `AppModel.swift:803` | Basis of C4-10; Swift 6 error |
| Merge with `main` | Clean tree `42708c00b01d810cb37b79bc1eee1128c5694028` | No conflict |

**NOT INSPECTABLE:** any real PhotoKit deletion; Recently Deleted placement; tap paths; VoiceOver; Dynamic Type; iCloud-only behavior; device marker-clear failure; C0 latency at 14,979 assets; the local UI screenshots; any real-library content. No PhotoKit deletion or real-data read was performed.

## Required fixes and next owner

**Iris:** C4-9 per-card decode handling plus malformed-card fixture; C4-10 actor-isolation/async row removal. Re-run the harness and strict-concurrency build, then return for Sentinel re-review. **Atlas:** merge only after Sentinel closes C4-9/C4-10. **Vera:** after merge, measure C0 latency on a synthetic 14,979-row vault and run the approved device gates. A device deletion still requires explicit user approval on a synthetic library; this review does not authorize it. No production code was changed by Sentinel; no push to `main` was performed.

**Verdict for `71bb35f`:** **APPROVED WITH CONDITIONS** — C4-1…C4-8 closed for the specified cases; **C4-9** and **C4-10** open; C4-6 latency is a pre-device measurement.