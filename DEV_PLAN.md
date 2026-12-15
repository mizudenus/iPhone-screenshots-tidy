# Screenshot Vault — development plan index

The original v2 plan (2026-12-11) grew into a 1,352-line file that mixed a product plan, a tech
design, a work log, and stale pre-build decisions. On 2026-12-14 it was split by job:

| Question | File |
|---|---|
| What are we building, where do we stand, what's next? | `docs/plan/PLAN.md` |
| What must each feature do? | `docs/plan/REQUIREMENTS.md` (links to binding `docs/specs/*`) |
| What non-functional bars apply? | `docs/plan/NFR.md` |
| How does the shipped system work? | `docs/tech/TECH_DESIGN.md` |
| How is each requirement verified? | `docs/tech/TEST_PLAN.md` |
| What happened, in order? | `docs/plan/WORKLOG.md` (append-only; includes the old plan's provenance appendices) |
| Team contract, current state, hard constraints | `AGENTS.md` |

The full v2 text remains in git history before the split (parent of `51d194b`). Every sentence
that was still true was carried into one of the files above; stale sections were rewritten
rather than copied.

## Decision log

Durable decisions only — the ones a future contributor must not unknowingly reverse. Feature
requirements and their exact wording live in the specs and governance reports cited here.

| Date | Decision | Authority / record |
|---|---|---|
| 2026-12-11 | Local-first native iOS app is the product (Mode B). The Python OCR lab is development/evaluation only and is never in the critical path; backend modes are not shipped. | v2 plan; `reports/phase0/ENGINE_DECISION.md` |
| 2026-12-11 | Vision is the production OCR engine: accurate level, revision 3, raw image, merged Latin / zh-Hans / ja-JP passes. RapidOCR stays an offline fallback. | `reports/phase0/ENGINE_DECISION.md` |
| 2026-12-12 | No fifth tab. Cleanup is entered from the Review footer. | Atlas ruling; `docs/specs/phase4.md` |
| 2026-12-13 | Cleanup: cap 50; Keep wins over card linkage; no in-app undo; no purge; no per-asset deletion log; row removal includes FTS rows; per-asset deletion from Library/Search/detail is out of scope. | Atlas rulings; `docs/specs/phase4.md` C-DEL-1…7 |
| 2026-12-13 | Canonical C-DEL-1…7 approved with conditions: `.limited` access blocked; exact Recently Deleted copy, no day count; aggregate-only evidence; marker + scoped reconciliation. | Sentinel, `reports/governance/phase4-scope-review-2026-12-13.md` (`f844cce`) |
| 2026-12-13 | Footer and index-failure copy fixed to the approved Recently Deleted sentence; `unverified` stays status copy. | Nova ruling 14 (`89e6ca5`, merged `74505b8`) |
| 2026-12-13 | Semantic search parked NO-GO: no code, index, or toggle until an OS model is proven present on a fresh, never-networked supported device with a clean iOS load trace; chunk-256/20 MB pilot budget; paraphrase and label thresholds met. | Sentinel, `reports/governance/csem6-ruling-2026-12-13.md` (`17d28b5`) |
| 2026-12-14 | C0 latency budget ratified: p50 ≤ 250 ms, p95 ≤ 500 ms on the synthetic 14,979-row vault, realistic profile gates, dense is diagnostic only. Benchmark must keep its plan-derived oracle, iteration floor, realistic-only exit, and db-path safety. | Atlas ratification (`10ff808`); `benchmarks/cleanup_latency/` |
| 2026-12-14 | R1 (Photos parity): candidate = indexed and reviewable; Keep is explicit-tap-only with a bulk rail; Select All is bounded by the unchanged 50-cap; zero-content is surfaced not hidden; "restore" means Keep/back-out before the single confirm, never an in-app restore. | Sentinel, `reports/governance/phase4-r1-scope-review-2026-12-14.md` (`18c8af7`); Atlas rulings 16/17; `docs/specs/phase4.md` |
| 2026-12-14 | R1 integrated and gated: Sentinel wave review APPROVED at `717c6a8`; O-1 (Select All pages to the 50-cap) fixed `2ddd547`; R1 benchmark `db5504c`; main `6045d3b`; Vera gate PASS WITH GAPS (harness 1040, sim 23/23, C0 44.9/46.7 ms; tap-dependent checks NOT INSPECTABLE; no device deletion run). | Atlas; `reports/governance/phase4-r1-wave-review-2026-12-14.md`; `reports/phase4/r1-gate-2026-12-14.md` |
| 2026-12-14 | Documentation split into PLAN / REQUIREMENTS / NFR / TECH_DESIGN / TEST_PLAN / WORKLOG; this file becomes the index and decision log. | Atlas |
| 2026-12-14 | **Governance review cadence:** Sentinel reviews at wave boundaries (new scope, wave integration to main, or changes touching permission/network/PhotoKit/schema/evidence/deletion/governance), not on every commit. Routine fixes, copy, tests, refactors, and docs inside a reviewed scope do not need Sentinel. Substance unchanged; changes outside a reviewed diff void the review. | Product owner direction; `AGENTS.md` |
| 2026-12-14 | **Sentinel dormant until final product sign-off** (supersedes the wave-boundary cadence above). No interim Sentinel reviews; the final sign-off covers the accumulated product diff. Atlas still enforces all hard constraints and evidence mechanically on every merge; guardrail-weakening changes remain stop-and-ask. | Product owner direction; `AGENTS.md` |
| 2026-12-14 | R2 (tag groups): tags stay editable; chips on top (All · Unreviewed · Keep · Needs a look · Not useful), default Unreviewed, exact counts summing to All; per-chip multi-select/Select All under the unchanged 50-cap; footer Cleanup entry replaced by the select-mode action **Review N…** opening the existing text-review flow; C-DEL-1…7 untouched. | Product owner ask; Nova spec §3.3/§3.4/§3.7/§9; `docs/plan/REQUIREMENTS.md` F6.12–F6.15 |
| 2026-12-14 | R2 integrated and gated: Iris `8866bbc`; Echo C0 re-point `aea2085`/`d7a923e`; Vera PASS at `d7a923e` (first paint p50/p95/p99 48.78/56.60/62.90 ms and Select-All walk 73.92/80.84/87.25 ms); O-1 fixed `5881426`/`9e6c582`; Vera DELTA PASS (harness 1227, sim 23/23, 20 keys, p95 0.223 ms). O-2 documented residual (unreachable `.inCard` filter row); O-3 accepted limitation (non-newest sort Select All = rendered scope); O-4 non-blocking overlay-wording observation for Nova. | Atlas; `reports/phase4/r2-gate-2026-12-14.md` |
| 2026-12-14 | **R2.1: per-item acknowledgement removed** (product-owner ruling amending C-DEL-2). T1 still shows every item's text and saved cards plus **Keep in Photos**; **Delete N screenshots…** is enabled on entry for a non-empty, reviewable batch (1–50). One confirm + iOS dialog remain; C-DEL-3…7, Recently Deleted-only, 50-cap, `.limited` blocking, marker rules, schema, permissions and the 20 keys unchanged. Spec `4945653`; code `ab85946`; merged `855c044`; Vera PASS (harness 1220, sim 23/23, fresh 4 T1 screens; C0 declared delta). The C-DEL-1 clause change is in Sentinel's final sign-off scope. | Product owner ruling; `docs/specs/phase4.md` §3.4/§6; `reports/phase4/r21-ack-gate-2026-12-14.md` |

| 2026-12-14 | **R2.1 device tap pass: product-owner reported PASS** on the six synthetic fixtures (human-run on the installed `1a6ef62` build; real PhotoKit deletion to Recently Deleted; Keep/Done back-outs). Human evidence, NOT INSPECTABLE by bots; no per-asset log or counts recorded. Phase 4 device-side deletion evidence closed on the owner report; VoiceOver/Dynamic Type/N>1 share stay open human checks. | Product owner report; `AGENTS.md`; `docs/plan/PLAN.md` §6 |

| 2026-12-14 | **Phase 4 closed; next phase is Phase 5 (minimal editor).** Product-owner choice after the owner-reported R2.1 device pass. Spec first: Nova drafts `docs/specs/phase5.md`; no editor code until the spec is approved. Any image/thumbnail storage or PhotoKit mutation needs an explicit privacy review first. | Product owner; `docs/plan/PLAN.md` §5 |
| 2026-12-15 | **Three-tab IA and auto-scan.** Product-owner ask after a real-app UI comparison: tabs are Library (0) · Review (1) · Cards (2); Search lives inside Library (`.searchable`); Scan is a sheet from the Library status pill (`showsScanSheet`, `scan.done`); Cards is its own tab. Auto-scan runs once per launch when Photos access is already granted (never prompts for `.notDetermined`; skipped for `-gate`, `-no-auto-scan`, preview args, low disk, already scanning). No new permission, entitlement, background mode, network API, schema/index, or gate key; gate selects tab 0 and keeps 20 keys. | Product owner direction; `docs/plan/PLAN.md` §9; `docs/plan/REQUIREMENTS.md` F9.1–F9.2 |
| 2026-12-15 | **Combined screenshot-content export.** In Review select mode, select 1–50 and tap **Export N…** to export their OCR text and saved cards into **one** Markdown file (`screenshot-vault-contents-YYYY-MM-DD.md`); also **Export text** on a single screenshot's detail. Reuses X0 escaping and field allowlist; no identifiers; protected, backup-excluded temp file in `tmp/ContentExport/`, swept on dismissal/launch; written only on **Share…**, share sheet is the only egress; deletion stays a separate reviewed action. Review bar becomes Keep · Export N… · Review N… with Select All/Deselect All in the toolbar; Cleanup's own bar unchanged. Spec `docs/specs/content-export.md` (recorded by Atlas while Nova is dormant; Nova copy review pending final sign-off). | Product owner ask; `docs/plan/REQUIREMENTS.md` F5.5, F9.3; `docs/specs/content-export.md` |
| 2026-12-15 | **UX wave implemented and verified (uncommitted).** ContentExport data/file/sheet, AppModel auto-scan + content loader, RootView 3-tab + Scan sheet, Library search + status pill, Review export bar, detail Export text / Save as card, C0-empty copy update. Harness 1251/0; typecheck 0 errors against iPhoneOS 27.2 SDK; **sim gate PASS** (23/23, 0 failed, 939 lines, 23 hits, exactly 20 keys, `backupExcluded` true, worst p95 1.124 ms; Library search + 3-tab screenshot visually verified). **Device gate on the unlocked iPhone PASS** (new Debug build installed, `RESET_INDEX=0`: 14,979/14,979, 0 failed, 548,026 lines, 50 hits, 20 keys, `backupExcluded` true, worst p95 14.595 ms; no deletion run). Taps, auto-scan-on-launch, share handoff, VoiceOver, Dynamic Type NOT INSPECTABLE by bots. | Atlas; `AGENTS.md` current state; `docs/plan/WORKLOG.md` |
## How the loop works

Brief → one writer per path → reviews (Echo for retrieval/schema, Vera for correctness/privacy/
evidence, Nova for UX/copy, Sentinel for governance/code scope) → Atlas integrates only with
evidence → decisions land here or in a spec. Branches and worktrees: `docs/team/PARALLEL.md`.
No bot merges without the required review; failed gates return to the writer with the exact
command and output.
| 2026-12-15 | **Use case 01 search rebuild (uncommitted).** 2-column result card grid, Select mode (Select all/Clear all), tap + drag multi-select, select bar (Manual check › / Export content / Delete), Manual check pager detail with Flag | Confirm, combined content export and T1 seeded deletion. Harness 1308/0; typecheck 0 errors (iPhoneSimulator27.2 SDK); sim gate PASS (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true, worst p95 0.592 ms); six synthetic preview screens verified. Taps, drag-select, share handoff, real deletion, VoiceOver, Dynamic Type NOT INSPECTABLE. See `docs/specs/search-ux.md` §16. | Atlas; `AGENTS.md`; `docs/specs/search-ux.md` §16 |
| 2026-12-15 (later) | **Use case 01 full rebuild follow-up (uncommitted).** 3-col grid, chips, long-press select, "N selected" top bar, export options half-sheet (Images/PDF/ZIP disabled — privacy review), Manual check "Mark as checked". Harness 1322/0; typecheck 0 errors; sim gate PASS (23/23, 939 lines, 23 hits, 20 keys, worst p95 13.916 ms); previews verified. | Atlas; `AGENTS.md`; `docs/specs/search-ux.md` §17 |
