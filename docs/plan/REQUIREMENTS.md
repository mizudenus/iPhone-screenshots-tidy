# Screenshot Vault — functional requirements

A per-feature index of what the app must do, where the binding requirement lives, and its
current status. **Precedence:** Sentinel governance rulings > `docs/specs/*` > this index.
This file summarizes; it never overrides a spec. Where a summary and a spec disagree, the spec
wins and this file gets fixed.

Non-functional bars (latency, reliability, privacy, accessibility) are in `docs/plan/NFR.md`;
how each requirement is verified is in `docs/tech/TEST_PLAN.md`.

Status values: **Shipped** (code on `main`, gated), **Partial**, **Ruled, not implemented**,
**Parked**, **Not started**.

## F1 — Scan and indexing

| ID | Requirement | Source | Status |
|---|---|---|---|
| F1.1 | Index only `PHAssetMediaSubtype.photoScreenshot` assets; no other media. | `Ingestion/PhotoLibrary.swift`; search-ux.md §3 | Shipped |
| F1.2 | Enumeration and metadata reads run off the main actor and stop at a scan cap so scene updates never watchdog-kill the app. | AGENTS.md (device diagnosis); `PhotoLibrary.scanMetas(limit:)` | Shipped |
| F1.3 | Offloaded iCloud originals are materialized for OCR with network access allowed for the fetch only; a `PHAssetResourceManager` fallback exists but is not the default. | AGENTS.md | Shipped |
| F1.4 | Every asset ends indexed or failed with a closed failure code; failures are visible and retryable; nothing is skipped silently. | AGENTS.md; gate keys `failDomains`/`failCodes` | Shipped |
| F1.5 | Low-disk guards: scanning/re-indexing pauses below the 2 GB PhotoKit floor; the one-time re-derivation pauses below a 512 MB write floor. | Sentinel C-REDERIVE-5a | Shipped |
| F1.6 | The vault and its marker are excluded from iCloud/iTunes backup. | AGENTS.md; gate key `backupExcluded` | Shipped |
| F1.7 | Progress is shown as found / scanned / failed, with retry. | `ScanView.swift`; search-ux.md | Shipped |

## F2 — OCR

| ID | Requirement | Source | Status |
|---|---|---|---|
| F2.1 | Production OCR is Apple Vision, accurate level, revision 3, on the raw image — no default 2× preprocessing. | `reports/phase0/ENGINE_DECISION.md` | Shipped |
| F2.2 | Latin, zh-Hans, and ja-JP passes are merged per image; language detection chooses passes. | ENGINE_DECISION.md; `VisionOCR.swift` | Shipped |
| F2.3 | RapidOCR remains an offline Python fallback, not a runtime dependency. | ENGINE_DECISION.md | Shipped (lab) |
| F2.4 | OCR lines are stored with normalized text, confidence, and bounding boxes; the index is line-level for highlighting. | `VaultDatabase` schema | Shipped |

## F3 — Search

| ID | Requirement | Source | Status |
|---|---|---|---|
| F3.1 | Search covers all indexed OCR text via FTS5 word (`unicode61`) and trigram indexes, fused per query. | `VaultDatabase.search`; search-ux.md | Shipped |
| F3.2 | The Duolingo case: `duolingo` returns every known matching screenshot. | search-ux.md §7; Phase 0/1 gates | Shipped |
| F3.3 | Distinct states: idle, typing, loading, results, settled-empty, failed — each with its own copy; failures never render as empty results. | search-ux.md §6 (S0…) | Shipped |
| F3.4 | Matches are highlighted at line level; results open the detail screen. | search-ux.md §8 | Shipped |
| F3.5 | VoiceOver announces the settled result state once, not per keystroke. | search-ux.md §11; AGENTS.md | Shipped (announcement wired; speech untestable by bots) |
| F3.6 | Latency budget: p95 < 30 ms at 1,000 assets. | AGENTS.md | Shipped — 6.54 ms p95 over 40,181 lines on device |
| F3.7 | Source-app confidence is displayed on results (Phase 2). | search-ux.md §9 | Shipped |

## F4 — Capture, review, cards

| ID | Requirement | Source | Status |
|---|---|---|---|
| F4.1 | Entity extraction: links, emails, phones, dates, amounts, with reference-shape candidate generation (v3) and validators. | capture-filter.md; governance C-ENTITY-1/2 | Shipped |
| F4.2 | Usefulness v1: deterministic score + closed-vocabulary reason; bands drive review sorting, never deletion. | capture-filter.md §7; `benchmarks/usefulness/` | Shipped; labels provisional |
| F4.3 | Source-app guess is keyword-only with a confidence band; the user's correction always wins and survives re-index. | governance C-SRC-5; `SourceAppLabel.swift` | Shipped |
| F4.4 | Keep / Review / Not-useful decisions are labels; no code path deletes because of a label. | capture-filter.md; phase4.md | Shipped |
| F4.5 | Capture creates an editable card: text, key-value fields, entities, category/tags, source-app metadata. Cards outlive their screenshot. | capture-filter.md §5; schema `card` | Shipped |
| F4.6 | No image, thumbnail, path, or score is stored in a card. | phase4.md; schema comments | Shipped |

## F5 — Export

| ID | Requirement | Source | Status |
|---|---|---|---|
| F5.1 | X0: one card exports to a protected temp Markdown/JSON file via the system share sheet; temp file is cleaned after dismissal. | capture-filter.md §10; `CardExportSheet.swift` | Shipped |
| F5.2 | X1: multi-card export — explicit selection, cap 50, deterministic content-free names `…-NN`, all-or-nothing protected temp set, one share sheet with N URLs; N=1 routes to X0. | phase3.md; governance C-EXPORT-1…14 | Shipped |
| F5.3 | No automatic upload; the share sheet is the only egress and the user initiates it. | AGENTS.md | Shipped |
| F5.4 | Failure half of cleanup is runtime-tested; real N>1 share/cancel and airplane-mode identity are NOT INSPECTABLE by bots. | AGENTS.md; Vera reports | Partial / NOT INSPECTABLE |
| F5.5 | **Combined screenshot-content export (2026-12-15).** Select 1–50 screenshots in Review and tap **Export N…** (or **Export text** on a single screenshot's detail) to export their stored OCR text and saved cards into **one combined Markdown file** `screenshot-vault-contents-YYYY-MM-DD.md`, in selection order. Reuses X0 escaping and the field allowlist; no asset ID, filename, path, score, or decision is exported. 0, >50, or no-content batches are rejected before any write. The protected, backup-excluded temp file lives in `tmp/ContentExport/` and is deleted on share dismissal, on sheet disappear, and by a launch sweep. Nothing is written until **Share…**; the share sheet is the only egress. No schema, permission, network, or gate-key change; deletion flows are untouched. | `docs/specs/content-export.md`; `ContentExport.swift`, `ContentExportFile.swift`, `ContentExportSheet.swift` | Shipped (working tree; harness 1251/0, typecheck 0, sim gate PASS 23/23 / 20 keys / p95 1.124 ms); taps/share NOT INSPECTABLE |

## F6 — Cleanup and reviewed deletion

Canonical text: `docs/specs/phase4.md` §6, C-DEL-1…7 (amended by R1). Code conditions C4-1…C4-10
are closed. R1 conditions R1-1…R1-9 bind the current implementation.

| ID | Requirement | Status |
|---|---|---|
| F6.1 | **C-DEL-1 — confirmed selection only.** Eligible = indexed screenshots with reviewable content (non-whitespace OCR line or non-empty saved card; tolerant damaged-card path). Decision and score are never gates. Zero-content is unselectable, counted, and reachable via a **No text to review** filter. Cap 50 at selection and execution. Select All is the bounded §3.3 action. | **Shipped** at `6045d3b` (R1 merged `0d98c13`); gate PASS with tap halves NOT INSPECTABLE |
| F6.2 | **C-DEL-2 — per-item text review.** Every selected item shows its own OCR/card content on T1, and **Delete N screenshots…** is enabled on entry for a non-empty, reviewable batch. The per-item **I reviewed this** acknowledgement was removed by product-owner ruling 2026-12-14; the single confirm alert and iOS dialog remain. | Shipped at `855c044`; ack removal gate PASS (harness 1220, sim 23/23); bot-inspectable half gated; device tap pass owner-reported PASS 2026-12-14 (human evidence, NOT INSPECTABLE by bots) |
| F6.3 | **C-DEL-3 — aggregate-only evidence.** No deletion log, no identifiers; gate stays at 20 keys. | Shipped |
| F6.4 | **C-DEL-4 — one confirm, Recently Deleted only.** Exact approved copy; one `performChanges` with `deleteAssets` per confirmed batch; no purge, no undo, no in-app restore; no control labeled "Restore". | Shipped |
| F6.5 | **C-DEL-5 / access.** `.authorized` only; `.limited` is blocked; no new permission, entitlement, background mode, or network. | Shipped |
| F6.6 | **C-DEL-6 — marker and reconciliation.** A protected, backup-excluded identifiers-only marker is written before PhotoKit and cleared only after complete row removal; launch reconciliation is marker-scoped. | Shipped |
| F6.7 | **C-DEL-7 — row removal, no tombstones.** On absence evidence, delete the asset's FTS and asset rows; cards survive; no tombstone. | Shipped |
| F6.8 | **R1 grid.** Photos-like newest-first grid with filters/badges; Select mode with N Selected / Done; Keep · Select All/Deselect All · Review N…; paging 200. | **Shipped** at `6045d3b`; static/harness gated, tap paths NOT INSPECTABLE |
| F6.9 | **R1 Keep rail.** Kept tile selectable only by explicit tap; never bulk-selected; line "You marked this Keep. Deleting it removes it anyway." shown on T1 before Delete (the per-item ack was retired 2026-12-14). Strict exclusion is the fallback. | **Shipped** at `6045d3b`; verbatim line pinned by harness, rendering tap-dependent |
| F6.10 | **R1 Select All.** In-memory only: 0 PhotoKit, 0 vault writes, 0 marker writes, no T1/T2/alert, no identifier persistence; exact filter count/order; ≤50 including existing Kept selections; 51st manual check refused; no silent growth; disabled in no-content/empty/loading/failed/blocked states. | **Shipped** at `6045d3b`; O-1 fixed `2ddd547` (pages to the 50-cap); D9.9 harness 31 checks; tap halves NOT INSPECTABLE |
| F6.11 | **R1 filter change** in select mode clears selection with the list-changed notice; no hidden off-filter selections. | **Shipped** at `6045d3b`; static/harness gated, tap path NOT INSPECTABLE |
| F6.12 | **R2 tag grouping.** A screenshot's tag is its review decision (Keep / Needs a look / Not useful) plus Unreviewed. Review shows the tag chips **on top** (All · Unreviewed · Keep · Needs a look · Not useful), each with an exact count; choosing a chip shows that group only, newest-first, and the group stays consistent with the stored decisions. Default chip is Unreviewed. Chip labels/order are Nova's exact copy. | **Shipped** — merged `8866bbc`; R2 gate PASS at `d7a923e`, delta PASS at `9e6c582` (harness 1227, sim 23/23). Tap paths NOT INSPECTABLE |
| F6.13 | **R2 tag updates retained.** Any screenshot's tag can still be changed individually or as a batch, from the Review list and the item screen; changing a tag updates the chip counts, and a row that no longer matches the active chip leaves the group on refresh (no stale rows). | **Shipped** — merged `8866bbc`; batch tag via toolbar menu, single via tile badge; gate/deferred-evidence caveat as F6.12 |
| F6.14 | **R2 selection within a tag.** Multi-select and **Select All** are available in every chip, i.e. with or without a specific tag chosen; Select All selects exactly the eligible items in the active chip, bounded by the unchanged 50-cap, in-memory only (0 PhotoKit/vault/marker writes), exact counts, no silent growth; a chip change in select mode clears selection with the list-changed notice. All R1 guarantees (F6.8–F6.11) carry over. | **Shipped** — merged `8866bbc`; per-chip Select All walks the full chip only on newest sort; non-default sorts fill the rendered page (O-3 limitation, Vera-re-raised, accepted); tap halves NOT INSPECTABLE |
| F6.15 | **R2 Cleanup is a selection action.** The footer/bottom Cleanup entry is removed. Cleanup appears as an action on the current selection in the select-mode bar (label + count, Nova's exact copy), disabled at 0 selected, and opens the existing text-review flow with exactly those items. C-DEL-1…7 as amended 2026-12-14: per-item text shown with no per-item acknowledgement, one confirm, iOS system confirmation, Recently Deleted only, no in-app undo or purge, Keep/back-out before the single confirm. No fifth tab; no new permission, entitlement, network, or schema; the 20 gate keys are unchanged. | **Shipped** — merged `8866bbc`, ack removal at `855c044`; 3-slot bar **Review N…** → seeded T1 with Delete enabled on entry; gate PASS (harness 1220, sim 23/23). Bot-inspectable halves gated; the six-fixture device tap pass (including real PhotoKit deletion to Recently Deleted) was owner-reported PASS 2026-12-14 — human evidence, NOT INSPECTABLE by bots. VoiceOver + Dynamic Type remain open human checks |

## F7 — Semantic search (parked)

| ID | Requirement | Source | Status |
|---|---|---|---|
| F7.1 | No implementation, index, or toggle until the OS model is proven present on a fresh, never-networked supported device with a clean iOS load trace; chunk-256 fixed stride within a 20 MB pilot budget; paraphrase and label thresholds met. | `docs/specs/phase3.md`; governance `csem6-ruling-2026-12-13.md` | **Parked — NO-GO** |

## F8 — Governance and evidence (continuous)

| ID | Requirement | Source | Status |
|---|---|---|---|
| F8.1 | No PII leaves the machine; reports carry counts, booleans, fixed copy, closed codes only. | AGENTS.md data governance | Enforced |
| F8.2 | `gate.json` has exactly 20 aggregate keys, no filenames, no identifiers. | AGENTS.md; `RootView.writeGateReport` | Enforced |
| F8.3 | Any new permission, entitlement, background mode, network API, schema index, or gate key requires Sentinel review before integration. | AGENTS.md | Enforced |
| F8.4 | Nothing is deleted automatically; no scheduled, launch, scan, capture, or score-driven deletion. | phase4.md C-DEL-1 | Enforced |

## F9 — Information architecture, first run, and copy (2026-12-15)

Product-owner ask after the 4-tab shell shipped: compare against real photo-manager / OCR apps
and simplify. Accepted plan: three tabs, search inside Library, Scan as a sheet, auto-scan on
launch when access is already granted, and an Export action in the Review select bar. No new
permission, entitlement, background mode, network API, schema/index, or gate key.

| ID | Requirement | Source | Status |
|---|---|---|---|
| F9.1 | **Three tabs:** Library (tag 0) · Review (tag 1) · Cards (tag 2). Search is the system search bar inside Library (`.searchable`, prompt **Search text inside screenshots**); the separate Search tab is retired. Scan is a sheet opened from the Library status pill, with its own navigation stack and a **Done** button (`scan.done`). `-initial-tab` accepts 0…2. Gate selects tab 0 so `searchHits` still measures search results. | `RootView.swift`, `LibraryView.swift`, `SearchView.swift` (`SearchContent`), `ScanView.swift`, `AppModel.swift` | Shipped (sim gate PASS 23/23 / 20 keys; visual screenshot of Library search + 3 tabs); taps NOT INSPECTABLE |
| F9.2 | **Auto-scan on launch.** When Photos access is already granted (authorized or limited; never prompting for `.notDetermined`), a database exists, no scan is running, and no low-storage warning is showing, the app starts one scan per launch. DEBUG opt-out: `-gate`, `-no-auto-scan`, and any argument ending `preview`. The Library status pill (`library.scanStatus`) shows scanning progress, storage-paused, failed count, queued count, or all-indexed, and opens the Scan sheet. | `AppModel.autoScanIfNeeded`, `LibraryView.swift` | Shipped; taps NOT INSPECTABLE |
| F9.3 | **Review select bar:** Keep · **Export N…** · **Review N…** (`ReviewSelectionBar`). Select All/Deselect All move to the Review toolbar in select mode (`cleanup.toolbar.selectAll`); Cleanup's own bar (`CleanupActionBar`) is unchanged. | `ReviewView.swift`, `CleanupChrome.swift` | Shipped; taps NOT INSPECTABLE |
| F9.4 | **Detail and copy.** Detail toolbar offers **Export text** (`detail.exportText`) and **Save as card** (`detail.captureButton`); the cards-section action is labeled **Save as card** (`detail.saveCard`). C0-empty body reads **Index your screenshots in the Library first. Nothing is deleted automatically.** Scan failure wording reads "couldn't be read"/"couldn't be indexed". | `AssetDetailView.swift`, `Cleanup.swift`, `AssetDetailView.swift` | Shipped; Nova copy review pending final sign-off |
| F9.5 | The UX wave adds no new permission, entitlement, background mode, network API, schema/index, or gate key; `gate.json` keeps exactly 20 aggregate keys; one `performChanges` site and C-DEL-1…7 are untouched. | static audit; `RootView.writeGateReport` | Enforced |

## Non-goals

- Automatic deletion, in-app undo/restore, purge of Recently Deleted, per-asset deletion from
  Library/Search/detail, a per-asset deletion log, tombstones, a hidden per-day limit.
- Copying screenshots or thumbnails into the vault; uploading anything; analytics.
- A fifth tab for Cleanup; a bulk-delete shortcut that skips per-item review.
- A fourth tab for Scan or a separate Search tab; a cloud/account surface.
- Semantic search, Core ML classifiers, CloudKit sync, or a Python runtime in the app — all
  need their own review before code.

## Acceptance evidence

Every shipped row above cites a gate report or command output in `reports/` (aggregate-only)
or `AGENTS.md`. Rows marked **Ruled, not implemented** have no evidence until Iris's build,
Sentinel's code review, and Vera's D1–D13 gate land. NOT INSPECTABLE checks are never reported
as passes.
