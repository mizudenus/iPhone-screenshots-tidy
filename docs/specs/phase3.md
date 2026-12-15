# Phase 3 scoping — multi-card export and local semantic search

Owner: Nova · Date: 2026-12-13
Status: X1 approved with conditions C-EXPORT-17…20 (implemented). Workstream B is **PARKED /
unshipped**: C-SEM-6 came back NOT INSPECTABLE on iOS, Sentinel ruled NO-GO on 2026-12-13, and
no model, index, or toggle ships.
Scope: two Phase 3 workstreams only. Deletion, sync, and organizing have their own specs.

**Amendment (2026-12-15, product-owner direction; Atlas recorded it while Nova is dormant):**
the shell is now three tabs — Library (0) · Review (1) · Cards (2). The Cards list is the
**Cards tab** (its own `NavigationStack`), no longer a Library toolbar entry; Search is the
Library search bar; Scan is a sheet from the Library status pill. X1 multi-card export
behavior, format, cap, names, and C-EXPORT conditions are unchanged. See
`docs/specs/content-export.md` for the separate combined screenshot-content export.

## 1. Purpose and evidence base

Phase 2 is signed at `f710a6c` (Sentinel APPROVED, Vera PASS): 14,979/14,979 indexed, 0 failed,
547,855 OCR lines, post-scan p95 4.8 ms; forced-failure retry recovered 3 injected failures with
the index intact. Phase 1 safety and Phase 2 egress rules are the baseline. Phase 3 asks: can
multi-card export stay one user-initiated action, and can on-device meaning search help at 14,979
screenshots without regressing exact search, latency, or privacy? This spec records both
contracts; only X1 is implemented, and B is parked unshipped (§4).

## 2. Non-goals

- No cloud sync, accounts, network API, analytics, or third-party SDK. Ever, in this phase.
- No deletion, cleanup, or PhotoKit change request. Deletion is Phase 4 and user-reviewed.
- No image embeddings, CLIP, thumbnails in exports, or pixel data leaving the vault; no zip
  archive, mixed-format batch, background/timed export, or destination preselection; no tags,
  collections, duplicates, or card-text search (separate Phase 3 draft).

## 3. Workstream A — multi-card export (X1)

### 3.1 User flow

1. Library toolbar gains **Cards**, a list of saved cards (newest first). It is a screen, not a
   fifth tab; tabs stay Library, Search, Review, Scan.
2. **Select** enters multi-select with 44 pt checkmarks. Bottom bar: **Export N…**, disabled at
   0. No **Select All** and no "export all"; the cap is 50 cards.
3. X1 review sheet, title **Export N cards**: selected rows (title or kind label, date), a
   format picker (**Markdown** default, **JSON**), total count and size, privacy footer, and
   **Share…**. An empty card blocks with the existing **Add something to the card first.**
4. **Share…** builds every file in memory, writes N protected temp files, and presents one
   share sheet with N URLs. N = 1 keeps today's X0 sheet and filename; C2 stays single-card.

### 3.2 Format decision — N files, not an archive

- **N files (chosen, accepted):** no compression dependency, each file is independently previewable, and
  `UIActivityViewController` already accepts multiple URL items.
- **Zip (deferred):** one item is destination-friendly but hides contents and adds a codec.
  **Folder bundle (rejected):** directory URLs are unreliable across share destinations.
  Revisit N files only if destination testing shows multi-item friction.

### 3.3 Names and collisions

- Batch names: `screenshot-vault-card-YYYY-MM-DD-NN.md` (or `.json`), `NN` zero-padded in
  selection order. No title, card text, UUID, asset ID, or app name in the name.
- Unique within a batch. Across exports the destination resolves collisions; the app writes
  only temp files and never overwrites a user file. Single-card names stay
  `screenshot-vault-card-YYYY-MM-DD.md`.

### 3.4 Partial failure and claims

- **All-or-nothing before the sheet.** If any file cannot be prepared or written, delete every
  temp file and show **Couldn't prepare N files. Nothing was shared.** with **Try Again**;
  the sheet never opens with a partial set.
- After the sheet opens, delivery belongs to the OS: no success claim, no "saved" toast, no
  destination memory; cancel is a normal dismissal. Cleanup matches X0: protected,
  backup-excluded, deleted on completion, cancel, error, and launch; no stale
  `screenshot-vault-card-*` files.

### 3.5 C-EXPORT extension (Sentinel: 10…16 accepted; 17…20 conditions)

C-EXPORT-1 ("One card, one file, one item") applies to single-card export (X0). Batch export is
governed by C-EXPORT-10…20 and permits one user-initiated share action carrying N file items
(N ≤ 50) in a single presentation. C-EXPORT-4 (allowlist) and -5 (no egress) remain in force per
file; -6 and -7 need batch wording (15–16).
C-EXPORT-10…16 are accepted as written; 17…20 are added by title only (canonical text in
`reports/governance/phase3-scope-review-2026-12-13.md`): **17** Preflight, cap, and serializer
reuse; **18** Batch temp set integrity and content-free names; **19** Batch lifecycle and egress; **20** Batch evidence.

- **C-EXPORT-10 — Batch scope and cap.** 1–50 cards selected explicitly; no select-all,
  export-all, background, or timed export; Share disabled when empty or a card is empty.
- **C-EXPORT-11 — One action, one format.** N URLs, one format; no mixed Markdown/JSON; no
  destination preselected, remembered, or inferred.
- **C-EXPORT-12 — Deterministic names.** §3.3 applies; no content, UUID, asset ID, or app
  label; single-card naming unchanged.
- **C-EXPORT-13 — All-or-nothing preparation.** Allowlist bytes in memory; temps written only
  after **Share…**; any failure deletes all and opens no sheet.
- **C-EXPORT-14 — Temp lifecycle.** `FileProtectionType.complete` or stronger, backup-excluded,
  deleted on completion, cancel, error, and launch.
- **C-EXPORT-15 — Copy and claims.** States file count and user-chosen destination; no
  encryption, backup, cloud, or delivery promise.
- **C-EXPORT-16 — Batch evidence.** Count, names, parsed keys, sizes, redaction booleans only;
  no content, title, or OCR text.

### 3.6 Acceptance criteria (QA-testable)

- X1-1: Selecting 1–50 cards enables **Export N…**; 0 or an empty card disables Share with the
  existing empty-card copy.
- X1-2: One format per batch; Markdown is default; switching format re-previews count and size.
- X1-3: Names are unique in-batch, follow §3.3, and contain no card text or identifier.
- X1-4: A forced write failure on file k shows the failure copy, leaves no temp files, and
  opens no share sheet.
- X1-5: The share sheet receives exactly N URLs in one presentation; cancel leaves no files.
- X1-6: Airplane mode produces identical files and no network error state; batch evidence has
  count, names, keys, and booleans only.

## 4. Workstream B — optional local semantic search

**PARKED / unshipped (2026-12-13).** C-SEM-6 is NOT INSPECTABLE on iOS and Sentinel ruled
NO-GO; no production code, index, or toggle exists. This section stays a spec for future work
and may not be implemented without a new brief.

### 4.1 Value case and limits

Exact FTS5 search is already strong: it recovers visible text at 4.8 ms p95. Semantic search is
justified only for vocabulary mismatch and cross-language recall, not as a replacement. OCR is
dominated by UI chrome, so embed filtered content lines only. Echo froze this filter
(`benchmarks/semantic/filter_rules.py`); Sentinel signed R1–R7, including R4, on 2026-12-13.

The frozen content-line filter (R1–R7) is **semantic-index-only**: it shapes only the text sent
to an embedding model. It must never be applied to FTS rows, OCR storage, the deletion/review
path, or evidence; those keep every line exactly as OCR produced it.

1. **R1** — confidence < 0.5: drop.
2. **R2** — status-bar chrome, matched on the whole line after NFKC and whitespace collapse:
   clock `\d{1,2}:\d{2}`, clock with AM/PM, battery `\d{1,3}\s?%`, and
   `5G|5G+|LTE|4G|3G|E|Wi-Fi|WLAN|VPN|SOS|No SIM|Searching…`: drop.
3. **R3** — empty line: drop.
4. **R4** — normalized length < 2 (added after R3; the only addition beyond the pre-amendment
   §4.1): drop.
5. **R5** — exact duplicate normalized line: keep the first, drop the rest.
6. **R6** — join survivors with one space and cut at the last whole line that keeps ≤ 1,000
   characters.
7. **R7** — if nothing survives: no vector, no semantic hit.

The filter's known false drops are R2 chrome, not R4: a line that is only a clock, or only
`83%`, carries content but matches the status-bar pattern and is dropped; both cases stay in the
filter self-test.
No stemming, lowercasing, or language detection: extra normalization is not reproducible across
model revisions.

### 4.2 On-device model options

- **NLEmbedding.sentenceEmbedding — NOT accepted for implementation (Sentinel, 2026-12-13).**
  Sentinel ruled that an OS-delivered MobileAsset is conditional availability, not a
  fresh-device guarantee. Any future model must be present on a fresh, never-networked supported
  iOS device, load with a clean iOS runtime trace (no OS fetch), and its absence must mean
  feature-off. Redefining this bar requires a spec amendment plus the same proof, not a waiver.
- **Measured availability (aggregate only, 2026-12-13):** absent in both the iOS 18.6 and
  iOS 27.2 simulators. On macOS 27.2, en is 512 dims rev 1, zh-Hans is 640 dims, and ja is
  absent. No host tested has shown ja; the macOS trace cannot sign off an iOS gate, and both
  simulators lack the asset entirely, so ja-JP stays unsupported and unclaimed.
- **NLContextualEmbedding (deferred):** stronger, token-level cost and pooling complexity; its
  assets are an OTA download by design (`hasAvailableAssets` false everywhere tested).
  **CLIP (rejected):** image-text model; it reads pixels for no proven gain over OCR text.
- If a model is unavailable for the query's language, semantic search is off for that query;
  never embed CJK text with an English model.

### 4.3 Storage — measured at N = 14,979

Storage is measured, not projected. `benchmarks/semantic/storage_model.py` builds a real SQLite
database at the current vault size with metadata included (asset id, 46 B model id, revision,
quantization tag, created). en is 512 dims × Float16 (1,024 B per vector); zh-Hans is 640 dims
× Float16 (1,280 B per vector).

| Layout | en Float16 | zh-Hans Float16 | en Int8 | zh-Hans Int8 |
|---|---|---|---|---|
| Row-per-asset | 20.50 MB FAIL | 20.50 MB FAIL | 8.79 MB | 12.31 MB |
| Chunk-256 fixed stride (required) | **15.63 MB PASS** | **19.47 MB PASS** | 7.96 MB | 9.88 MB |
| Sidecar file + meta table (measured, not chosen) | 16.32 MB | 20.16 MB FAIL | 8.65 MB | 10.57 MB |

Row-per-asset is rejected: Float16 at 512 dims spills payloads over ~1,004 B on a 4 KiB page,
so even en lands at 20.50 MB and fails the ceiling. Chunk-256 fixed stride is required and
passes with 22% (en) and 2.7% (zh) headroom; it is a precondition for any future implementation
(Sentinel, 2026-12-13). Int8 passes on size (7.96 / 9.88 MB) but is allowed only after a C-SEM-9
quality evaluation; no Int8 or zh-Hans retrieval evaluation exists yet.

**Budget: 20 MB total for the pilot (Atlas, 2026-12-13).** en plus zh (15.63 + 19.47 MB) does
not fit, so at most one language index is enabled at a time; enabling another language deletes
the first index and rebuilds. Over budget is a hard fail with semantic search off for that
language — never silent truncation.

Store model identifier, dimension, and revision per index; rebuild on revision change (the OS
can change vectors with no app change, and the revision is storable, not pinnable); keep C-SEM-3
parity and cascade delete. Storage values not in this table are unmeasured.

### 4.4 Index lifecycle

- Opt-in **Related results** in the Search toolbar menu, default off. Off deletes the index;
  on rebuilds it in the background.
- Build after OCR in batches of 256, low QoS, pausing on thermal and low power; failures are
  counted in Scan and FTS never blocks on embedding.
- Store model identifier, dimension, and version per vector; re-embed on model change or OCR
  rewrite; delete with the asset; no separate history.

None of this exists: workstream B is parked (C-SEM-6 NOT INSPECTABLE), so there is no index, no
build pass, and no **Related results** toggle in the app.

### 4.5 Hybrid ranking

Tiered, not blended, in Phase 3: FTS5 keeps today's order and content untouched; semantic-only
assets are appended in a distinct section by cosine, capped at 20. Reciprocal-rank fusion is
deferred until an evaluation set shows no exact-ranking regression.

Query cost: 14,979 × 512 ≈ 7.7 M multiply-adds, vectorized; projected < 5 ms added, total p95
under 30 ms. Projections until Echo measures them.

UI (extends `search-ux.md`): **Related by meaning**, caption **Not an exact text match. Matched
on this iPhone.** When FTS finds nothing but related results exist, S4 becomes **No exact text
matches** above that section. A partial index adds **Covers N of M screenshots.** Toggle off
means Phase 2 behavior exactly.

None of this is shipped: B is parked, so there is no hybrid ranker, no related section, and no
UI. The latency figures here are unmeasured projections; the only measured numbers are §4.1
filter self-tests, §4.3 storage at N = 14,979, the macOS availability table, and the 11/20
paraphrase result.

### 4.6 Privacy and governance (Sentinel)

- **C-SEM-1 — OS model only.** Vectors derive from OCR text: sensitive derived data. OS-shipped
  NLEmbedding/NLContextualEmbedding only; no weights, network, third-party model, or SDK.
- **C-SEM-2 — No egress, no evidence.** Vectors are never exported, logged, printed, or
  included in reports or gate JSON; evidence is aggregate counts only.
- **C-SEM-3 — Parity with the vault.** Same file protection and backup exclusion as the vault;
  vectors cascade-delete with the asset; toggling off deletes them.
- **C-SEM-4 — Ranking only.** Never delete, hide, triage, or capture; never displace an exact hit.
- **C-SEM-5 — Fallback honesty.** Unsupported languages show no section; no cross-language embedding.

C-SEM-1…5 are accepted as written; 6…10 are added by title only (the review is canonical):
**6** Network-surface proof before integration; **7** Vector storage parity and lifecycle; **8**
Query and vector confidentiality; **9** Quantization acceptance; **10** Ranking and scope guard.

**C-SEM-6 status (2026-12-13): NOT INSPECTABLE / NO-GO on iOS.** Echo's proof
(`benchmarks/semantic/OFFLINE-PROOF-2026-12-13.md`, merged `022d01b`) could produce no iOS
trace: `sentenceEmbedding` has no assets in the iOS 18.6 or iOS 27.2 simulators, so there was
nothing to load or trace. The only clean zero-socket trace with a working positive control is
macOS 27.2 — the wrong platform to sign off an iOS gate. Sentinel accepted NOT INSPECTABLE as
the compliant outcome, ruled that an OS-delivered MobileAsset is conditional availability, not a
fresh-device guarantee (§4.2), and requires the model question to be re-scoped under a new brief
before any implementation. No device probe is authorized; B stays parked with no device mutation.

### 4.7 Acceptance criteria (future workstream B only — none of this is shipped behavior)

- S3-1: Duolingo gate stays 23/23 returned, 115/115 token recall; exact results are unchanged.
- S3-2: A 30-query regression set returns identical top-10 exact results with semantic on/off.
- S3-3: On a 20-probe synthetic paraphrase set, the target appears in the related top 10 for
  at least 12 probes. Echo measured 11/20 hit@10 on macOS on 2026-12-13, below the threshold;
  the 12/20 threshold is unchanged and not lowered. Synthetic fixtures only.
- S3-4: p95 under 30 ms at 14,979 assets with semantic on and ≤ 5 ms added; storage ≤ 20 MB,
  reported as a size, never content.
- S3-5: Toggle off restores Phase 2 and removes vectors; unsupported language shows no section
  or error; no vector, query, or OCR text reaches logs, reports, or gate JSON.

## 5. Not in scope

- CloudKit/sync, accounts, any network call, analytics, crash reporting, third-party SDK; zip
  archives, mixed-format export, PDF/print, destination memory, export history; no tags,
  collections, duplicate grouping, or card-text search (separate Phase 3 draft).
- Automatic deletion, cleanup, batch deletion, or any trash affordance — never in this product;
  also no image/thumbnail embedding, CLIP, visual search, or OCR re-runs for semantics.

## 6. Question log and rulings (status 2026-12-13)

1. **Sentinel (answered):** one share action with N URLs is accepted under C-EXPORT-10…20.
   Model loading is a network surface to prove offline (C-SEM-6); the proof came back
   NOT INSPECTABLE / NO-GO on iOS, and an OS model delivered as a MobileAsset is conditional
   availability, not a fresh-device guarantee. B requires a model present on a fresh,
   never-networked supported device with a clean iOS load trace — a spec amendment plus the
   same proof, not a waiver. No device probe is authorized; ja-JP stays unsupported; R1–R7
   (including R4) are signed as a semantic-only filter; chunk-256 storage is a precondition.
   Full text in the review.
2. **Atlas (decided 2026-12-13):** 50-card cap; Cards screen in the Library toolbar, not a
   fifth tab; Related results off for the pilot; N files over zip. Budget: Float16 baseline,
   chunk-256 fixed stride, 20 MB total for the pilot — one language index at a time, so
   enabling another deletes and rebuilds the first; Int8 only after C-SEM-9. Measured values
   replace the earlier projections.
3. **Echo (answered):** proof merged `022d01b`. Language coverage and dimension measured
   (en 512 rev 1, zh-Hans 640, ja absent on macOS; all absent in both iOS simulators); the
   content-line filter is frozen at R1–R7; the paraphrase eval set is delivered at 11/20
   hit@10 against the unchanged 12/20 threshold. No Int8 or zh-Hans retrieval evaluation
   exists yet.
4. **Iris:** real N>1 share across Files and AirDrop remains NOT INSPECTABLE on this host (no
   tap automation); X1 shipped with N=1 routing to the X0 sheet. This is not a pass.

Model disclosure: X1 (§3) is implemented and merged; nothing in §4 is shipped — workstream B is
parked and its designs are future work. Numbers here are aggregate measurements from Echo's
2026-12-13 proof or explicitly labeled projections, and any semantic latency or recall claim
needs a fresh run from code.
