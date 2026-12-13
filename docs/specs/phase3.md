# Phase 3 scoping — multi-card export and local semantic search

Owner: Nova · Status: X1 approved with conditions C-EXPORT-17…20; semantic search approved in scope with C-SEM-6…10 pending the offline proof · Date: 2026-12-13
Scope: two Phase 3 workstreams only. Deletion, sync, and organizing have their own specs.

## 1. Purpose and evidence base

Phase 2 is signed at `f710a6c` (Sentinel APPROVED, Vera PASS): 14,979/14,979 indexed, 0 failed,
547,855 OCR lines, post-scan p95 4.8 ms; forced-failure retry recovered 3 injected failures with
the index intact. Phase 1 safety and Phase 2 egress rules are the baseline. Phase 3 asks: can
multi-card export stay one user-initiated action, and can on-device meaning search help at 14,979
screenshots without regressing exact search, latency, or privacy? This draft proposes contracts.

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

### 4.1 Value case and limits

Exact FTS5 search is already strong: it recovers visible text at 4.8 ms p95. Semantic search is
justified only for vocabulary mismatch and cross-language recall, not as a replacement. OCR is
dominated by UI chrome, so embed filtered content lines only (drop confidence < 0.5 and
status-bar patterns; cap 1,000 characters). Echo freezes that filter; it defines the index.

### 4.2 On-device model options

- **NLEmbedding.sentenceEmbedding (chosen):** ships with iOS, on-device, no download or SDK.
  Verify on iOS 18: per-language availability (do not assume zh-Hans/ja-JP), runtime
  `dimension`, and that loading performs no network access.
- **NLContextualEmbedding (deferred):** stronger, token-level cost and pooling complexity.
  **CLIP (rejected):** image-text model; it reads pixels for no proven gain over OCR text.
- If the model is unavailable for the query's language, semantic search is off for that query;
  never embed CJK text with an English model.

### 4.3 Storage estimate and budget

Asset-level vector, one per screenshot, N = 14,979. Size = N × dimension × bytes/component.

| Dimension | Float32 | Float16 | Int8 |
|---|---|---|---|
| 512 (assumed English) | 30.7 MB | 15.3 MB | 7.7 MB |
| 300 | 18.0 MB | 9.0 MB | 4.5 MB |

Decision (accepted): Float16 asset-level, **≤ 20 MB** incl. metadata; Int8 fallback if measured
dimension exceeds it. Table is a projection until Echo measures; chunk-level (2–3×) needs a new budget.

### 4.4 Index lifecycle

- Opt-in **Related results** in the Search toolbar menu, default off. Off deletes the index;
  on rebuilds it in the background.
- Build after OCR in batches of 256, low QoS, pausing on thermal and low power; failures are
  counted in Scan and FTS never blocks on embedding.
- Store model identifier, dimension, and version per vector; re-embed on model change or OCR
  rewrite; delete with the asset; no separate history.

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

### 4.7 Acceptance criteria (QA-testable)

- S3-1: Duolingo gate stays 23/23 returned, 115/115 token recall; exact results are unchanged.
- S3-2: A 30-query regression set returns identical top-10 exact results with semantic on/off.
- S3-3: On a 20-probe synthetic paraphrase set, the target appears in the related top 10 for
  at least 12 probes (threshold to be validated by Echo; synthetic fixtures only).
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

## 6. Open questions for Atlas and Sentinel

1. **Sentinel (answered):** one share action with N URLs is accepted under C-EXPORT-10…20; model
   loading is a network surface to prove offline (C-SEM-6). Full text in the review.
2. **Atlas (decided 2026-12-13):** 50-card cap; Cards screen in the Library toolbar, not a
   fifth tab; Related results default off; N files over zip; Float16 asset-level ≤ 20 MB with
   Int8 fallback. Numbers remain projections until Echo measures.
3. **Echo:** confirm language coverage and dimension on iOS 18, freeze the content-line filter,
   and own the paraphrase eval set before any threshold is promised.
4. **Iris:** verify multi-item share behavior across Files and AirDrop on iOS 18.

Model disclosure: no wireframe or behavior here is shipped; numbers are aggregate evidence or
projections, and semantic latency/recall claims need a fresh run from code.
