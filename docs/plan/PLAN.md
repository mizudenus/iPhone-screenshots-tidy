# Screenshot Vault — product plan

What we are building, where it stands, and what happens next. Functional requirements live in
`docs/plan/REQUIREMENTS.md`, non-functional bars in `docs/plan/NFR.md`; the shipped architecture
lives in `docs/tech/TECH_DESIGN.md` and verification in `docs/tech/TEST_PLAN.md`; the
binding operating contract is `AGENTS.md`. This file answers "what and when", not "how".

Last updated: 2026-12-15.

## 1. Why this exists

Apple Photos search misses text that is visibly on screen — the Duolingo case: 23 screenshots
with the word rendered, zero results in Photos. Screenshots are also a junk drawer: the useful
content (a prompt, a receipt, a link) is buried in a pile of disposable images. Screenshot
Vault owns its OCR and its full-text index, extracts the useful content into editable cards,
and only then offers reviewed deletion of the originals.

## 2. The core loop

1. **Index** every screenshot on the device with on-device OCR; failures are visible and
   retryable, never skipped silently.
2. **Find** any screenshot by the text inside it, fast, including CJK and stylized UI text.
3. **Capture** the useful content into an editable card (text, fields, entities, source-app
   guess with confidence).
4. **Review** what is useful vs. disposable, explainably.
5. **Clean up** originals through a text-reviewed, user-confirmed deletion that lands in
   Recently Deleted — never automatic.

## 3. Non-negotiable rules

- Nothing is deleted automatically. Every batch is explicitly confirmed after per-item text
  review, and lands in Recently Deleted; the app offers no purge and no in-app restore.
- No image is copied into the vault by default; no uploads, no analytics, no network. The
  user-initiated share sheet is the only egress.
- On-device by default. Python is a lab/fallback, never in the critical path.
- Evidence is aggregate-only: counts, latency, pass/fail. No filenames, OCR text, identifiers.
- No new permission, entitlement, background mode, network API, schema index, or gate key
  without Sentinel review.

Full rules: `AGENTS.md` (Hard constraints, Data governance) and
`docs/specs/phase4.md` (canonical C-DEL-1…7).

## 4. Where we are

| Phase | Scope | Status | Evidence |
|---|---|---|---|
| **0. OCR gate** | Duolingo recall, engine decision | **Done** 2026-12-11 | 23/23 screenshots recovered by Vision and RapidOCR; 115/115 content tokens; `reports/phase0/ENGINE_DECISION.md`. Vision production (raw image, merged Latin/zh-Hans/ja-JP passes); RapidOCR offline fallback. |
| **1. Ingestion + search** | PhotoKit screenshots, Vision OCR, FTS5, search UI | **Done** | Sim gate 2026-12-12; device 1,100/1,100 then full library 14,979/14,979 indexed, 0 failed, 547,855 OCR lines; search p95 6.54 ms at 40,181 lines (gate 30 ms); Duolingo 23/23. |
| **2. Capture + filter** | Entities, usefulness, source app, cards, single-card export | **Done** | B1/C1 signed `e05b2f0`; entity candidate v3 `68bbc7c`; X0 export `f710a6c`; usefulness v1 upheld on the device corpus (`38af394`). Labels remain provisional. |
| **3. Organize** | Multi-card export; semantic search | **Partial** | X1 multi-card export merged `0427afc`. Semantic search **parked NO-GO** (`reports/governance/csem6-ruling-2026-12-13.md`): OS model absent on fresh simulators, storage and paraphrase thresholds unmet. |
| **4. Reviewed deletion** | Text-reviewed batch deletion of originals | **Merged; R2.1 integrated** | C-DEL-1…7 (C-DEL-2 amended 2026-12-14: no per-item ack); code C4-1…C4-10 APPROVED, merged `1c90ee3`. R1 merged `0d98c13`–`6045d3b`, gate PASS WITH GAPS. R2 merged `8866bbc`; C0 re-point `d7a923e`; Vera PASS (first paint p50/p95/p99 48.78/56.60/62.90 ms and Select-All walk 73.92/80.84/87.25 ms); O-1 `9e6c582`. R2.1 spec `4945653` + code `ab85946` merged `855c044`; Vera PASS at `855c044` (harness 1220, sim 23/23, p95 0.617 ms). Device tap pass: product-owner reported PASS 2026-12-14 (human-run, not bot-verifiable). |
| **5. Editor** | Crop, annotate, redact | **Scoping** (chosen 2026-12-14) | Nova drafting `docs/specs/phase5.md`; no code until spec approved. Any image/thumbnail storage or Photos mutation needs its own privacy review before code. |
| **UX wave (2026-12-15)** | 3-tab shell, auto-scan, combined screenshot-content export | **Implemented in working tree; sim + device gate PASS; uncommitted** | Product-owner comparison/plan accepted 2026-12-15. Three tabs Library · Review · Cards; Search inside Library; Scan sheet from status pill; auto-scan on launch when access already granted; Review select bar Keep · Export N… · Review N… with Select All in the toolbar; combined one-file Markdown export of OCR text + saved cards (`docs/specs/content-export.md`, 1–50, protected temp file, share-sheet only); detail Export text / Save as card; C0-empty copy updated. Evidence: harness 1251/0, typecheck 0 errors (iPhoneOS 27.2), sim gate PASS (23/23, 0 failed, 939 lines, 23 hits, 20 keys, `backupExcluded` true, worst p95 1.124 ms), Library search + 3-tab screenshot visually verified; device gate on the unlocked iPhone PASS (new build, `RESET_INDEX=0`: 14,979/14,979, 0 failed, 548,026 lines, 50 hits, 20 keys, `backupExcluded` true, worst p95 14.595 ms). No schema/permission/network/gate-key change. Taps, auto-scan-on-launch, share handoff, VoiceOver, Dynamic Type NOT INSPECTABLE. |
| **6. Release** | TestFlight, App Store, privacy manifest | **Not started** | Signing expires 2026-12-18. |

## 5. What happens next (ordered)

1. **UX wave (2026-12-15) — finish and verify.** Code and docs are updated; run the
   simulator gate, then the product owner's human checks on a device: 3-tab shell, Library
   search, status pill → Scan sheet, auto-scan on launch with access granted, Review
   select → **Export N…** → combined file share (Files round-trip, airplane-mode identity),
   detail **Export text**, and the unchanged cleanup flow. No schema, permission, network, or
   gate-key change; Sentinel stays dormant until final sign-off.
2. **Phase 5 — minimal editor (chosen 2026-12-14).** Spec first: Nova drafts
   `docs/specs/phase5.md` (crop / annotate / redact, entry points, where an edited result
   lives, export only via the share sheet unless ruled otherwise); no editor code until the
   spec is approved. Any image/thumbnail storage or PhotoKit mutation needs an explicit
   privacy review before code. Phase 6 (release hardening, signing deadline 2026-12-18) is
   still unscoped and follows.
3. **Remaining human device checks** (bots cannot do these): VoiceOver speech/focus, Dynamic
   Type AX-XXXL, real N>1 share/cancel and airplane-mode identity, and the UX-wave device
   pass above. The R2.1 device tap pass is reported PASS by the product owner (2026-12-14,
   six synthetic fixtures, human-run).
4. **Signing renewal** before 2026-12-18.
5. **Semantic search** reopens only if Sentinel's conditions can be met: a model present on a
   fresh, never-networked supported device plus a clean iOS load trace, chunk-256 index in the
   20 MB pilot budget, and passing paraphrase/label calibration. Otherwise it stays parked.

## 6. Open items that need a human or an approval

| Item | Owner | State |
|---|---|---|
| R2.1 device tap pass | Human user | Product-owner reported PASS 2026-12-14 (six synthetic fixtures); NOT INSPECTABLE by bots |
| Device deletion on a synthetic library | Human user | Executed by the product owner on the six synthetic fixtures; reported PASS 2026-12-14 (human evidence, no per-asset log) |
| VoiceOver, Dynamic Type, Recently Deleted placement | Human user | NOT INSPECTABLE by bots; still open after the owner-reported tap pass |
| X1-5 real N>1 share/cancel and airplane-mode identity | Human user | NOT INSPECTABLE; X1-4 is PARTIAL |
| UX-wave device pass (3 tabs, status pill/Scan sheet, auto-scan, Export N… combined share, detail Export text) | Human user | NOT INSPECTABLE by bots; pending after the simulator gate |
| Nova copy/UX review of the 2026-12-15 UX wave (3-tab IA, new copy strings) | Nova (dormant) / final sign-off | Open; specs amended by Atlas under product-owner direction |
| Signing renewal | Human user | Deadline 2026-12-18 |
| Usefulness thresholds and human labels | Human user + Echo | Frozen until calibrated on the real corpus |

## 7. Budgets and quality bars

| Metric | Bar | Measured |
|---|---|---|
| Search latency | p95 < 30 ms at 1,000 assets | 6.54 ms p95 over 40,181 lines (device); synthetic 12.7 ms |
| Duolingo recall | All known matches recovered | 23/23 screenshots, 115/115 content tokens |
| C0 first page + counts (R1) | p50 ≤ 250 ms, p95 ≤ 500 ms on the synthetic 14,979-row vault | **Met on host** at `6045d3b`: p50 44.9 / p95 46.7 ms (realistic); dense diagnostic 85.2/87.5 ms. Device C0 not measured. |
| Gate evidence | Exactly 20 aggregate keys | Enforced by sim/device gates |
| Cleanup cap | 50 per batch, enforced at selection and execution | Shipped |
| Content export cap | 1–50 screenshots per combined file, rejected before any write | Shipped |
| Tab count | 3 tabs (Library, Review, Cards); no fourth/fifth tab | Shipped |

## 8. Risks that remain

| Risk | Mitigation in place | Residual |
|---|---|---|
| Vision misses stylized UI text | RapidOCR offline fallback; Phase 0 benchmark | Fallback is not embedded; rare misses stay unindexed |
| App Store review rejects a delete feature | User-initiated, system-confirmed, never automatic | A "mark for deletion" fallback is not implemented |
| No image copy → visual detail is gone after Recently Deleted expires | Mandatory per-item text review; keep-original default; no purge | Irrecoverable by design; the review screen is the safety net |
| Large-library performance | Scan caps, paging, off-main reads, budgets | R1 host benchmark met (p95 46.7 ms); device first-page cost and later-page walks not measured |
| Usefulness labels are provisional | Thresholds frozen until calibrated | Mis-banding is possible; it never deletes |
| Host cannot run XCUITest/VoiceOver | simctl gate + human device tasks | Tap/VoiceOver/Dynamic Type checks stay open |

## 9. Live product decisions

- Deployment: local-first app is the product (Mode B); the Python lab is not a runtime service.
- **Information architecture (2026-12-15, product-owner direction after a real-app comparison):**
  three tabs — **Library (0) · Review (1) · Cards (2)**. Search lives in the Library as the
  system search bar; Scan is a sheet from the Library status pill; Cards is its own tab (no
  longer a Library toolbar button). Auto-scan starts once per launch when Photos access is
  already granted (never prompts, never while low-storage/scanning; DEBUG opt-outs `-gate`,
  `-no-auto-scan`, preview args). No fourth tab, no separate Search tab.
- **Combined screenshot-content export (2026-12-15):** in Review select mode, select 1–50 and
  tap **Export N…** to build **one** Markdown file holding each screenshot's OCR text and saved
  cards (also **Export text** on a single screenshot's detail). `screenshot-vault-contents-
  YYYY-MM-DD.md`, X0 escaping and field allowlist, no identifiers; protected, backup-excluded
  temp file in `tmp/ContentExport/`, swept on dismissal/launch; nothing written until
  **Share…**; share sheet is the only egress. Spec: `docs/specs/content-export.md`. Deletion
  stays a separate reviewed action (Review N…).
- Deletion UX: Cleanup is a selection action (**Review N…**) in the Review select bar
  (**Keep · Export N… · Review N…**; Select All/Deselect All in the toolbar), not a footer
  entry and not a fifth tab; review copy is Nova's exact sentences; "restore" refers only to
  Recently Deleted in Photos; no per-item acknowledgement (C-DEL-2 amended 2026-12-14).
- R1: any text-reviewable screenshot is selectable; Keep is explicit-tap-only and never
  bulk-selected; Select All is bounded by the unchanged 50-cap; zero-content screenshots cannot
  be deleted here and are surfaced, not hidden.
- Remaining open: Phase 5 scope (crop-only vs annotation suite) and whether CloudKit ever
  ships (no, without a separate privacy review).

## 10. Document map

| File | Job |
|---|---|
| `AGENTS.md` | Team operating contract, current state, hard constraints, data governance |
| `docs/plan/PLAN.md` | This file — what and when |
| `docs/plan/REQUIREMENTS.md` | Functional requirements index, with binding spec links and status |
| `docs/plan/NFR.md` | Non-functional requirements with measurable bars and current status |
| `docs/tech/TECH_DESIGN.md` | How the shipped system works (architecture, schema, pipelines, gates) |
| `docs/tech/TEST_PLAN.md` | How each requirement is verified, what bots may not claim |
| `docs/specs/*.md` | Binding per-feature specifications |
| `docs/plan/WORKLOG.md` | Chronological record of merges, gates, decisions (append-only) |
| `DEV_PLAN.md` | Index + decision log (formerly the combined v2 plan) |
| `reports/governance/*.md` | Sentinel's binding privacy/code-scope rulings |
