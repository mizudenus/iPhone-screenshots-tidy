# Screenshot Vault — non-functional requirements

Numbered, measurable requirements the product must meet regardless of feature. Functional
requirements are in `docs/plan/REQUIREMENTS.md`; the verification matrix is in
`docs/tech/TEST_PLAN.md`. Where a bar is not yet measured, it says so — a planned bar is never
reported as met.

Bars marked **(proposed)** were added in this review and are not yet ratified by a gate run.
Owner for measurement: Vera, with Echo for retrieval/benchmark numbers.

## NFR-1 — Latency

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-1.1 | Search latency at 1,000 assets | p95 < 30 ms | **Met** — 6.54 ms p95 over 40,181 lines on device; synthetic 12.7 ms |
| NFR-1.2 | Cleanup first page + counts on the synthetic 14,979-row vault | p50 ≤ 250 ms, p95 ≤ 500 ms (realistic profile; dense is diagnostic only) | **Met on host** — R2 pair at `d7a923e` (Vera, own run, 40 iters): first paint p50/p95/p99 48.78/56.60/62.90 ms, Select-All walk 73.92/80.84/87.25 ms. Device not measured |
| NFR-1.3 | No UI-thread blocking on long reads | Vault reads that can touch the whole library run off the main actor or are paged | **Met** — cleanup counts/pages/row removal run detached/off-main; scan off-main; R2 paging (200-tile keyset) gated at `9e6c582` |
| NFR-1.4 | One heavy run at a time | One simulator gate and one device run at a time (`.locks/`) | Enforced by scripts |

## NFR-2 — Reliability and data safety

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-2.1 | No silent skips | Every screenshot ends `indexed` or `failed` with a closed code; failures visible and retryable | Met; forced-failure retry test PASS on device |
| NFR-2.2 | No watchdog kills | Enumeration/metadata reads run off the main actor; scan is capped | Met (the `0x8BADF00D` path is fixed) |
| NFR-2.3 | Interrupted work resumes cleanly | DB open resets `indexing → pending`; the one-time re-derivation is resumable (done key, cursor, bounded retry) | Met; mid-pass kill/resume NOT INSPECTABLE |
| NFR-2.4 | Deletion is recoverable-by-OS only | One `performChanges`; deleted assets land in Recently Deleted; no purge, undo, or in-app restore | Met (C-DEL-4) |
| NFR-2.5 | Interrupted deletion is reconciled, not guessed | Marker written pre-PhotoKit; rows removed only on absence evidence; marker cleared only after complete removal; launch reconciliation is marker-scoped | Met (C-DEL-6/7) |
| NFR-2.6 | Damaged data fails closed | One damaged card never aborts the cleanup read and never creates eligibility; strict card screens still surface damage | Met (C4-9, R1-1) |

## NFR-3 — Privacy and security

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-3.1 | On-device, offline | No network API in the app; share sheet is the only, user-initiated egress | Met; enforced by review |
| NFR-3.2 | Least privilege | Photos `.readWrite` only (minimum capable); `.limited` blocked for deletion; no add-usage, entitlement, or background mode | Met |
| NFR-3.3 | PII never in evidence | No filenames, OCR text, entity values, asset/PhotoKit identifiers, or device IDs in gates, logs, reports, or crash output | Met; audit checks in each gate |
| NFR-3.4 | Protected local artifacts | Marker and export temp files (card export and combined content export) use `.completeFileProtection` and are backup-excluded; vault, marker, and rules are backup-excluded; export dirs are swept at launch and dismissal | Met (harness-tested; iOS protection attributes platform-conditional for the macOS harness) |
| NFR-3.5 | Internal identifiers stay internal | PhotoKit identifiers are never displayed, announced, logged, exported, or used as filenames | Met |
| NFR-3.6 | No new surface without review | Permission, entitlement, background mode, network API, schema/index, or gate-key changes require Sentinel review | Enforced (see governance cadence in `AGENTS.md`) |

## NFR-4 — Accessibility

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-4.1 | Dynamic Type | Screens render without clipping through AX-XXXL (truncation acceptable) | Evidence captured for Search/Library/Card/export; **R1 grid unverified at AX sizes** |
| NFR-4.2 | VoiceOver | Controls have labels; state is announced; search results announced once when settled; selected state exposed on tiles | Labels/identifiers wired; speech and focus are human-only (NOT INSPECTABLE by bots) |
| NFR-4.3 | Never color-only | Status (Kept, decision, score band) is expressed as text/labels, not just color | Met in spec; R1 tile badges to be checked in the human pass |
| NFR-4.4 | Stable identifiers | Key UI exposes stable accessibility identifiers for state assertions | Met for search states, R1 Select All/bar, and 2026-12-15 content-export/status-pill controls |

## NFR-5 — Data integrity

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-5.1 | Cards outlive screenshots | Card rows have no cascading FK; deletion leaves cards intact | Met |
| NFR-5.2 | SQL and Swift agree | Candidate counts and the content rule use one definition; a row counted is reviewable in T1, and vice versa | Met for C4-6; R1 parity covered by harness (D13) |
| NFR-5.3 | Search index follows rows | Deleted assets' `search_fts` and `search_trigram` rows are removed with the asset; no tombstones | Met |
| NFR-5.4 | Upgrades never lose data | Schema changes use guarded `ALTER` helpers; no destructive migrations | Met |
| NFR-5.5 | One writer per path | No two writers edit the same files concurrently; merges are serial on `main` | Process rule |

## NFR-6 — Evidence and auditability

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-6.1 | Fixed gate schema | `gate.json` has exactly 20 aggregate keys; no DEBUG deletion probe key | Met |
| NFR-6.2 | Evidence from current code | Every pass cites the commit and a command/report from that commit | Enforced |
| NFR-6.3 | Honest labels | Tap/VoiceOver/Dynamic Type/Recently Deleted checks are labeled NOT INSPECTABLE, never passes; partial conditions labeled PARTIAL | Enforced |
| NFR-6.4 | Aggregate-only artifacts | Tracked reports carry counts, booleans, fixed copy, closed codes only | Enforced |

## NFR-7 — Build quality

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-7.1 | Typechecks on every change | `swiftc -typecheck` against the iOS SDK, 0 errors | Met on every reviewed wave |
| NFR-7.2 | Builds both configurations | Debug and Release BUILD SUCCEEDED for the simulator | Met |
| NFR-7.3 | Harness stays green | `ios/Harness/run.sh` all checks pass (last: 1,251/1,251 on the 2026-12-15 UX wave working tree) | Met at last run |
| NFR-7.4 | Strict concurrency on the cleanup path | No isolation warnings in cleanup files | Met (C4-10) |

## NFR-8 — Resource limits

| ID | Requirement | Bar | Status |
|---|---|---|---|
| NFR-8.1 | Disk floors | Scanning/fetch pauses below 2 GB; the one-time re-derivation pauses below 512 MB of byte-level headroom | Met (C-REDERIVE-5a) |
| NFR-8.2 | Disk reporting | The app reports free disk space in gate evidence | Met (`freeDiskGB`) |
| NFR-8.3 | Bounded batch | OCR concurrency is capped (default 3; DEBUG override) and cleanup batches cap at 50 | Met |

## Change control

A change to a bar in this file needs a decision-log entry (`DEV_PLAN.md`) and, if it tightens a
privacy or deletion rule, Sentinel review. Unmeasured bars must stay visibly unmeasured until a
gate run at the relevant commit.
