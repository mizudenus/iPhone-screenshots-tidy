# Screenshot Vault — technical design

How the shipped system actually works. Written from the code on `main`, not from the original
plan — where the two disagree, this file describes the code. Specs define behavior
(`docs/specs/*`); this defines implementation.

Last updated: 2026-12-14 (reflects `main` at the R1 spec merge `51d194b`; R1 code is not yet on
`main`).

## 1. System shape

One native iOS app. No server, no network, no analytics. Everything — OCR, indexing, search,
capture, export, cleanup — runs on device. Python exists only as an offline lab (`phase0/`,
`benchmarks/`) and never in the app's critical path.

```
ScreenshotVaultApp
  └─ AppModel (@MainActor)            single state hub
       ├─ Ingestion/PhotoLibrary      PhotoKit enumeration + image fetch
       ├─ Ingestion/VisionOCR         Apple Vision text recognition
       ├─ Ingestion/CleanupPhotoLibrary   the only performChanges site
       ├─ Data/VaultDatabase          raw SQLite + FTS5 (serial queue)
       ├─ Data/Cleanup                cleanup rules, batch, marker, orchestrator
       ├─ Data/EntityExtractor, UsefulnessScorer, SourceAppHeuristic, EntityRescore
       └─ Features/*                  SwiftUI screens (Library, Search, Review, Cards, Cleanup,
                                      Capture, Export, Detail)
```

Four tabs: Library, Search, Review, Cards. Cleanup is entered from the Review footer, not a
fifth tab. `RootView` hosts the tab shell and the DEBUG gate launcher.

## 2. Data layer

`VaultDatabase` is a thin wrapper over the SQLite C API (`sqlite3_prepare_v2`/`step`/`bind`),
one serial `DispatchQueue`, WAL not assumed. No GRDB. All statements run through `queue.sync`
unless a caller explicitly hops off-main (cleanup row removal does).

### 2.1 Shipped schema

```sql
asset(id TEXT PK, filename, created_at, pixel_width, pixel_height,
      state, error, ocr_engine, ocr_language, ocr_at, updated_at,
      source_guess, source_confidence, source_override, source_override_at,
      usefulness_score, usefulness_reason)          -- later columns via ensureColumn()
ocr_line(id INTEGER PK, asset_id → asset ON DELETE CASCADE, line_index,
         text, normalized, confidence, x, y, width, height)
asset_entity(id INTEGER PK, asset_id → asset ON DELETE CASCADE, kind, value,
             line_id → ocr_line, created_at)
asset_decision(asset_id TEXT PK → asset, decision, updated_at)   -- label only
card(id TEXT PK, asset_id TEXT (no FK — cards outlive the screenshot), kind,
     title, body, fields_json, source_date, source_app_label, source_app_band,
     source_app_corrected, source_app_scope, created_at, updated_at)
source_app_rule(guess TEXT PK, label, updated_at)               -- user corrections
meta(key TEXT PK, value)
search_fts    FTS5(text, asset_id UNINDEXED, tokenize='unicode61 remove_diacritics 2')
search_trigram FTS5(text, asset_id UNINDEXED, tokenize='trigram')
```

Notes that matter:

- Cards intentionally have no foreign key: deleting the screenshot must not delete the card.
- `asset_decision` is a label. No deletion path reads it as permission.
- Schema upgrades are guarded `ALTER TABLE` helpers (`ensureColumn`), so existing vaults upgrade
  in place; there is no versioned migration system.
- The vault and its directory are marked `isExcludedFromBackup`. The cleanup marker is written
  atomically with `.completeFileProtection`.
- The PhotoKit identifier lives in `asset.id` internally. It is never displayed, logged,
  announced, exported, or written to gate evidence. `filename` exists in the local vault only.

### 2.2 Search

`search(query)` runs the same expression against `search_fts` (word) and `search_trigram`
(substring/CJK), dedupes by asset id, and returns `SearchHit`s ordered for display. Word search
handles Latin tokens; trigram covers CJK, partial words, and OCR noise. Query text is escaped
through an FTS expression builder — never interpolated raw.

Measured: p95 6.54 ms over 40,181 indexed lines on device (gate 30 ms at 1,000 assets);
synthetic harness `benchmarks/latency_1000/` worst p95 12.7 ms.

## 3. Ingestion pipeline

1. **Access.** Request `.readWrite` (PhotoKit has no read-only level). `.limited` is surfaced as
   a partial-library state and never implied to be full coverage.
2. **Enumerate.** `PhotoLibrary.scanMetas(limit:)` runs off the main actor, filters
   `mediaSubtypes.contains(.photoScreenshot)`, and stops at the scan cap. Running this loop on
   the main actor previously caused `0x8BADF00D` scene-update watchdog kills.
3. **Fetch.** Full-resolution image data is requested with `isNetworkAccessAllowed = true` so
   offloaded iCloud originals can be OCR'd. No copy is persisted.
4. **OCR.** `VisionOCR` runs `VNRecognizeTextRequest` at `.accurate`, revision 3, over merged
   language passes (Latin / zh-Hans / ja-JP). Lines (text, normalized text, confidence, box)
   are stored; the raw image is discarded.
5. **Concurrency.** `withTaskGroup`, `ocrConcurrency = 3` (DEBUG override `-ocr-concurrency`).
   Failures are recorded per asset with a closed code and retried later; nothing is skipped.
6. **Enrich.** Entities (v3 candidate generation → validators), usefulness v1 score + reason,
   keyword-only source-app guess with confidence band.
7. **Low-disk guards.** Scanning pauses below the 2 GB PhotoKit floor; the one-time entity
   re-derivation pauses below a 512 MB byte-level write floor.

State per asset: `pending → indexed` or `failed(error)`; retry is user-initiated. The one-time
entity re-derivation is resumable via marker keys and a retry list in `meta`.

## 4. Vision OCR and language passes

- Accurate level, revision 3, raw image; no default 2× upscale. Phase 0 proved raw-image
  recognition recovers the Duolingo corpus (23/23, 115/115 content tokens).
- Passes are merged, not blindly stacked: one dominant-language pass, plus targeted passes when
  script detection or mixed kana/Han content warrants it.
- RapidOCR (ONNX) remains a benchmarked offline fallback; it is not embedded in the app.

## 5. Capture, entities, usefulness, source app

- **Entities.** v3 generates candidates from reference shapes — phone numbers from the reference
  format, dates from month-name and numeric regexes, links via `NSDataDetector` — then runs the
  unchanged validators. Month-name dates are day-range validated; numeric dates are
  calendar-validated. Stored entities are PII: they never appear in evidence or logs.
- **Usefulness v1.** Deterministic score in `[0,1]` plus a closed-vocabulary reason; bands
  (useful / review / not-useful) only sort and badge. The classifier is deferred.
- **Source app.** Keyword-only heuristic with a confidence band; the guess is a label, the user's
  correction (`source_app_rule`, `asset.source_override`) always wins and survives re-index.
- **Cards.** `Card` + `CardExport` serialize to Markdown/JSON. No image or thumbnail is stored.
  Export writes one protected temp file per card (or one protected temp set for multi-card) and
  presents the system share sheet; temp files are removed after dismissal.

## 6. Search UX states

`SearchView` implements distinct states (idle, typing, loading, settled results, settled empty,
failed) with stable accessibility identifiers (`search.state.results`, the S0 empty copy) and a
single settled-result VoiceOver announcement. A failed read renders the failure copy, never an
empty result set.

## 7. Cleanup and reviewed deletion

### 7.1 Shipped flow (two-class candidates, pre-R1)

1. C0 lists eligible screenshots: indexed, decision `discard`, or unscored-but-card-linked —
   computed by `cleanupCandidates()` + `CleanupEligibility`.
2. Selecting up to 50 opens T1 per item: thumbnail, OCR lines, saved cards, off-by-default
   **I reviewed this**. All items must be acknowledged before Review enables.
3. T2 is one alert with the exact C-DEL-4 copy; confirming builds a batch that is re-verified
   (`verifyCleanupBatch`) against a fresh snapshot right before deletion.
4. `CleanupDeletion.run` (app's only `performChanges` path, `@MainActor` orchestrator):
   access check (`.authorized` only) → marker guard → snapshot re-verify → write marker →
   presence-before → one `PHAssetChangeRequest.deleteAssets` → presence-after → classify
   (already gone / present / unverified) → removable set → row removal → conditional marker
   clear. Marker clear requires complete row removal (`!exists`).
5. Row removal runs in `Task.detached` via `BEGIN IMMEDIATE` + per-asset `SAVEPOINT`: delete
   `search_fts`, `search_trigram`, then the `asset` row (cascades `ocr_line`/`asset_entity`);
   cards are untouched.
6. Launch reconciliation is marker-scoped: if `cleanup-pending.json` exists and the vault rows
   are gone, the marker is cleared; otherwise the interrupted state blocks C0 until reconciled.
   The marker is `{"version":1,"identifiers":[...]}` — identifiers only, `.completeFileProtection`,
   backup-excluded.

### 7.2 R1 design (ruled `18c8af7`; implementation in progress on `agent/iris`, not on `main`)

- Candidate rule becomes **indexed and reviewable**: ≥1 OCR line with non-whitespace text, or a
  saved card with non-whitespace content, via the tolerant readable-card path (a damaged card is
  dropped, never an abort, never eligibility). Decision and score become filters/badges.
- Zero-content screenshots are unselectable in every state, counted, and surfaced through a
  **No text to review** filter; a legacy row reaching T1 is blocked with the exact copy.
- C0 becomes a Photos-like 3-column newest-first grid with paging (200/page, keyset order
  `(created_at DESC, id)`) and SQL counts per filter. No full-library load, no new index.
- Selection is a pure function over ordered tile descriptors: ≤50 total, newest-first, skips
  Kept, existing Kept selections consume cap room, 51st manual check refused, Select All flips
  to Deselect All only when complete. Select All is in-memory only — 0 PhotoKit, 0 vault writes,
  0 marker writes, no T1/T2, no alert, no identifier persistence.
- Kept tiles are selectable only by explicit tap, show the exact T1 line, and still require the
  ack. Filter change in select mode clears selection and acks with the list-changed notice.
- Everything downstream of T1 (T2 copy, single alert, marker, `performChanges`, row removal) is
  unchanged.

## 8. Evidence, gates, and harnesses

| Surface | What it does |
|---|---|
| `scripts/sim_gate.sh` | Boots a simulator, installs the Debug build, launches with `-gate`, waits, pulls `gate.json`. Headless evidence path. |
| `scripts/device_gate.sh` | Builds for `generic/platform=iOS` with provisioning, installs/launches via `devicectl`, redacts identifiers from output through `perl` sanitizers. Device id is read from a local file and never echoed. |
| `gate.json` | Exactly 20 aggregate keys: scan state, counts, OCR lines, fixed `duolingo` hit count, latency buckets, failure domains/codes/buckets, cloud/fallback counters, free disk, `backupExcluded`. No filenames or identifiers. |
| `ios/Harness/run.sh` | Compiles the data layer + harness on macOS and runs hundreds of checks (C4 cleanup conditions, entity v2/v3, export, decoding, rules). Last on `main`: 895/895. |
| `benchmarks/cleanup_latency/` | Synthetic 14,979-row vault; plan-derived oracle (10 checks), realistic (gating) and dense (diagnostic) profiles; iterations ≥ 20; refuses non-temp db paths. Budget p50 ≤ 250 ms / p95 ≤ 500 ms. |
| `benchmarks/latency_1000/` | 1,000 synthetic assets / 40,000 lines; search p95 gate. |
| `phase0/` | Python OCR/FTS benchmark that proved the Duolingo case. |
| `benchmarks/usefulness/`, `benchmarks/semantic/` | Usefulness calibration and the parked semantic offline proof. |

XCUITest cannot run on this host (macOS 27 + Xcode 16.4 `testmanagerd` handshake), so the
simctl/Debug-gate path is the simulator evidence. Tap-dependent flows (share handoff, delete
confirmation, VoiceOver) remain human checks and are never reported as bot passes.

## 9. Privacy boundaries in code

- No network API anywhere in the app. The only egress is the user-initiated share sheet.
- The PhotoKit identifier is internal; `filename` stays in the local vault.
- Gate evidence is aggregate-only; DEBUG gate code writes counts, booleans, fixed copy, and
  closed codes.
- The vault, marker, and rules tables are backup-excluded.
- Any new permission, entitlement, background mode, schema index, or gate key requires Sentinel
  review before it can merge.

## 10. Known constraints

- One serial SQLite queue; long reads block writers unless hopped off-main (cleanup does).
- `cleanupCandidates` narrows in SQL but decides card content in Swift (C4-6 parity), because
  `fields_json` needs decoding; R1 must keep SQL counts and the Swift rule identical.
- The app indexes only true screenshot assets; test fixtures must be real device screenshots
  (an AirDropped PNG is not a `.photoScreenshot`).
- Human-only checks remain: VoiceOver, Dynamic Type, Recently Deleted placement, real tap
  flows, real multi-card share.

## Appendix — licensing notes (carried from the original plan)

| Dependency | Use | License |
|---|---|---|
| RapidOCR | Phase 0 benchmark / offline fallback | Apache-2.0 |
| PaddleOCR | Phase 0 benchmark, high-accuracy lab | Apache-2.0 |
| Docling | Layout/table extraction in the lab | MIT |
| GRDB.swift | Considered; **not used** (raw SQLite) | MIT |
| gyotaku | Architecture reference only — do not copy code | GPL-3.0 |
| Yank, Rewind | Patterns/snippets reusable with attribution | MIT |
| sqlite-vec | Considered for semantic search; not used | MIT / Apache-2.0 |
