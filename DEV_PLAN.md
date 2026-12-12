# Screenshot Knowledge Base — Redrawn Development Plan (v2)

A screenshot-first iPhone app that makes screenshots reliably searchable, captures their
content into structured cards, filters useful vs. low-value screenshots, organizes the
captured knowledge, and safely deletes originals after the content is secured.

This version merges the two proposed plans:

- **Claude plan:** fully native, on-device — SwiftUI, PhotoKit, Vision OCR, rules + Core ML,
  GRDB/SQLite FTS5, no full image copy, CloudKit later.
- **Gemini plan:** thin native client + Python backend — deterministic PhotoKit ingestion,
  RapidOCR/PaddleOCR, VLM/app tagging, FastAPI, two-stage triage, knowledge cards, fast vs.
  verified purge.

---

## 1. Decision summary

**Recommended architecture: local-first hybrid.**

| Concern | Decision |
|---|---|
| Default runtime | Native iOS app; everything essential works offline and on-device. |
| OCR default | Apple Vision, multi-pass by language group, with language/script detection. |
| OCR escalation | Python OCR lab (RapidOCR / PaddleOCR) in Phase 0; optional self-hosted service for hard screenshots and batch re-indexing. |
| Source-app detection | Heuristics + user aliases first; small Core ML thumbnail classifier second; optional VLM only for ambiguous cases. |
| Usefulness filter | Deterministic rules first; small Core ML classifier trained in Python; optional local LLM/VLM last. |
| Storage | SQLite + FTS5 via GRDB: OCR lines + boxes, tags, source app, thumbnail; no full image copy. |
| Deletion | User-initiated, text-reviewed, batch PhotoKit delete with system confirmation. |
| Sync | CloudKit later; schema is sync-ready from day one. |
| Editor | Phase 5; PencilKit + Core Image. |

**Why not backend-only (Gemini) as the default:** a required Python server means no offline
use, privacy/consent complexity, server cost, and App Store friction. It is ideal for a
personal power-user setup, not for the default consumer app.

**Why not fully on-device only (Claude) as the default:** Vision is excellent but can miss
stylized mobile UI fonts; training the app classifier and benchmarking OCR is much faster in
Python. Keep Python in the loop for Phase 0, model training, and optional high-accuracy
reprocessing.

**Evidence that search itself is the wedge:** Apple Photos returned no results for
"Duolingo" even though the word is visibly present in many screenshots. That is an
OCR/indexing/matching gap. The app must first prove it can find those screenshots. Source-app
detection is a valuable enhancement, not the initial gate.

### Deployment modes

| Mode | Architecture | Best for | Trade-off |
|---|---|---|---|
| **A. Local personal** | iPhone + Python service on your Mac/home server, local network | Personal use, maximum OCR accuracy, Python-first | Requires Mac server running; not App Store-friendly |
| **B. Local-first app (recommended default)** | Everything essential on-device; Python only for development/eval, optional high-accuracy export | App Store / general users | Slightly lower OCR ceiling on stylized fonts |
| **C. Cloud backend** | iPhone + hosted OCR/VLM service | Large-scale service | Privacy, cost, latency, compliance; not recommended for v1 |

Start with Phase 0 in Python. Build Mode B as the product; expose Mode A as an optional
"Advanced processing" setting if you want maximum accuracy for your own library.

---

## 2. Product thesis and acceptance test

### 2.1 Core loop

1. **Ingest** — enumerate screenshots only (`PHAssetMediaSubtype.photoScreenshot`), force
   iCloud downloads, and track every asset in a state machine.
2. **Index** — OCR every screenshot, store text lines + bounding boxes, detect language,
   extract entities, guess source app, score usefulness.
3. **Search** — full-text search with highlights; filters by date, category, source app,
   tag, usefulness.
4. **Capture** — turn useful screenshots into editable knowledge cards (text, links, QR,
   key-value fields, optional crop).
5. **Organize** — categories, tags, smart collections, duplicate grouping.
6. **Clean up** — review captured content, then batch-delete the originals via PhotoKit.

### 2.2 The Duolingo gate (Phase 0 go/no-go)

- Take 20–30 Duolingo screenshots where the word is visibly present.
- Run Vision and RapidOCR/PaddleOCR on the same set.
- Confirm the word "Duolingo" appears in the OCR output.
- Index the text in SQLite FTS5 and run the query `duolingo`.
- **Pass:** every known matching screenshot is returned (or every miss has a documented,
  fixable root cause). **Fail:** change engine/preprocessing before building UI.

If this gate fails, the core promise fails. Do not postpone it.

### 2.3 Search quality bar

- 30-query baseline from a real library: app names, UI strings, numbers/amounts, dates,
  Chinese terms, partial words, typos, and logo-only edge cases.
- Compare against Apple Photos; record recall@10 and zero-result rate.
- Target ≥95% recall for queries with textual evidence; Duolingo set at 100% or documented.
- Keep the suite as a regression test for every search change.

---

## 3. Architecture

```
┌──────────────────────────── iPhone app (SwiftUI) ────────────────────────────┐
│                                                                              │
│  PhotoKit ingestion ──► Asset state machine ──► Download queue               │
│  screenshots only        discovered → downloaded → ocr_done → enriched       │
│  iCloud download         → captured → delete_queued → deleted                │
│  progress counter                                                            │
│                                                                              │
│  OCR (Vision) ──► language detection ──► entities ──► source-app guess      │
│  multi-pass          Latin / CJK / JA        links, dates,   heuristics +    │
│  line boxes          custom words            phones, QR      Core ML         │
│                                                                              │
│  Usefulness: rules ──► Core ML classifier (trained in Python) ──► review    │
│                                                                              │
│  GRDB / SQLite + FTS5 ◄───────────────────────────────────────────────────┐ │
│  assets · ocr_line · cards · tags · collections · delete_log · sync_state  │ │
│                                                                              │ │
│  UI: Library · Search · Review · Cards · Collections · Cleanup · Settings   │ │
│  Search: FTS5 word + trigram, prefix/fuzzy, line-level highlights           │ │
│  Delete: text review → PhotoKit batch delete → system confirmation          │ │
└──────────────────────────────────────────────────────────────────────────────┘
              │ optional, explicit opt-in
              ▼
┌──────────────────── Python lab / optional service (Mac or home server) ─────┐
│  Phase 0 + ongoing:                                                          │
│  • RapidOCR / PaddleOCR benchmarks and fallback OCR                         │
│  • PaddleOCR-VL / Docling for dense layouts, tables, ambiguous screens      │
│  • imagehash duplicates, usefulness feature engineering                     │
│  • Core ML export (coremltools), model evaluation, golden dataset           │
│  • Optional FastAPI endpoints for batch re-index or high-accuracy mode      │
└──────────────────────────────────────────────────────────────────────────────┘
```

**Critical rule:** the Python service is never in the critical path. If it is unavailable,
the app still ingests, OCRs with Vision, searches, captures, and deletes.

### 3.1 Asset state machine

Every screenshot gets a row and a state; no silent skips.

```
discovered → downloaded → ocr_pending → ocr_done → enriched
     → captured → delete_queued → deleted
                  ↘ failed(retry_count, last_error)
```

- Track `localIdentifier` from PhotoKit; reconcile on every launch and on library changes.
- Onboarding shows "X screenshots found, Y scanned, Z failed" with a retry action.
- iCloud-offloaded assets: request full resolution with `isNetworkAccessAllowed = true`;
  show download progress and handle offline/retry.
- Limited photo access: surface which screenshots are not visible and offer the system
  limited-library picker; never imply full coverage.

### 3.2 Ingestion details

- Filter by `PHAssetMediaSubtype.photoScreenshot`; optionally use the screenshots smart
  album as a fast path, but reconcile with the subtype predicate.
- Request image at OCR resolution (max dimension ~2048–2560 px) rather than full original;
  retain the asset identifier, not a full image copy.
- Store a small thumbnail (e.g., 256–512 px JPEG) for the grid and for post-deletion review.
  Budget: 10k screenshots ≈ 300–500 MB; make thumbnail size configurable.
- Persist an `index_job` row per asset so indexing resumes after termination.
- Batch OCR with concurrency cap (2–3), low QoS, pause on thermal pressure/low power.

---

## 4. Tech stack

| Layer | Default | Optional / fallback | Notes |
|---|---|---|---|
| App | Swift 6 + SwiftUI | — | iOS 18 minimum; iOS 26 features gated |
| Library access | PhotoKit, screenshots only | — | Only supported way to enumerate/delete screenshots |
| OCR | Apple Vision `RecognizeTextRequest` | RapidOCR (ONNX) on-device or PaddleOCR via Python | Vision first; escalate only when Phase 0 shows misses |
| Language passes | Latin+English; Chinese+English; Japanese+English | — | Detect script/language first; don't run all passes blindly |
| Text/custom words | Vision accurate mode, language correction, custom vocabulary | Preprocess 2× upscale/contrast | Helps stylized UI and brand names |
| Entities | `NSDataDetector` (links, dates, phones, addresses) + Vision barcodes/QR | Regex for codes/amounts | Store normalized entities |
| Source app | OCR cues + UI rules + user alias; Core ML thumbnail classifier | Local VLM via Python for ambiguous cases | Confidence shown; user corrects |
| Usefulness | Deterministic rules | Core ML classifier trained in Python; optional Foundation Models (iOS 26+) | Rules sort; classifier only for ambiguous |
| Storage | SQLite + FTS5 via GRDB | — | Line-level boxes, tags, source app, thumbnail |
| Search | FTS5 `unicode61` + `trigram`; prefix/fuzzy | Semantic embeddings later | Hybrid ranking optional in Phase 3 |
| Sync | None in v1 | CloudKit private DB | Schema sync-ready |
| Editor | PencilKit + Core Image (Phase 5) | — | Crop, annotate, redact, highlight |
| Python | RapidOCR, PaddleOCR, PaddleOCR-VL/Docling, imagehash, scikit-learn/PyTorch, coremltools, FastAPI | Ollama/local VLM | Lab, training, evaluation, optional service |

**Licensing:** PaddleOCR (Apache-2.0), RapidOCR (Apache-2.0), Docling (MIT), GRDB (MIT),
sqlite-vec (MIT/Apache-2.0). gyotaku is GPL-3.0: architecture reference only, do not copy
code. Yank and Rewind are MIT: patterns/snippets reusable with attribution.

---

## 5. OCR strategy

### 5.1 On-device Vision pipeline

1. Run one accurate pass with the dominant language group:
   - Latin languages + English
   - Chinese + English
   - Japanese + English
2. Detect script/language from the first pass (or `NLLanguageRecognizer` on the image text);
   run a second targeted pass only if kana/Han characters or mixed-language confidence
   indicate it.
3. Use `recognitionLanguages`, `usesLanguageCorrection`, and a custom-words list containing
   app/brand names, currency terms, and common UI strings.
4. Retain line-level text, normalized bounding boxes, confidence, and language.
5. If text coverage or confidence is low, retry with 2× upscale/high-contrast preprocessing.
6. Verify Japanese support on the target device with
   `supportedRecognitionLanguages(for:revision:)`; do not assume. Only add an ONNX fallback
   if Phase 0 proves Vision is insufficient.

### 5.2 Python OCR lab (Phase 0)

- Benchmark **RapidOCR** and **PaddleOCR** on 50–100 real screenshots across five languages
  (confirm the five: default EN, ZH-Hans, JA, ES, FR).
- Measure word/character error rate, line coverage, "Duolingo" recall, and latency.
- Compare against Vision on the same set.
- Use PaddleOCR-VL or Docling for dense layouts/tables if needed; not for every screenshot.
- Decide: Vision-only, Vision + preprocessing, RapidOCR on-device, or Python service for
  hard cases. Record the decision and rationale.

### 5.3 Engine decision matrix

| Phase 0 result | Production choice |
|---|---|
| Vision recovers brand/UI text reliably | Vision-only; no extra runtime |
| Vision misses stylized text, RapidOCR succeeds | Add RapidOCR/ONNX on-device if app size/complexity acceptable; otherwise optional Python re-index |
| Both on-device engines miss, PaddleOCR succeeds | Optional Python high-accuracy service; app keeps Vision baseline |
| Only VLM succeeds | Optional backend VLM for ambiguous screens; do not block core app |

---

## 6. Source-app detection

Goal: make "duolingo" work even when the word never appears on screen — and increase recall
when it does.

**Stage 1 — deterministic cues (MVP):**
- OCR keywords and UI strings (e.g., "XP", "Streak", "Continue", lesson vocabulary).
- Layout/color priors per app; status-bar/time patterns; known category heuristics.
- User aliases and manual tags (always authoritative).

**Stage 2 — small Core ML thumbnail classifier (Phase 2):**
- Train in Python/Create ML on thumbnails; start with the top 10–20 apps the user actually
  has, ~50+ examples per app.
- Export to Core ML; run on a 256 px thumbnail; threshold confidence; show "app guess".
- Handle redesigns with periodic retraining and user corrections.

**Stage 3 — VLM (optional, backend):**
- Use a local VLM only when rules + classifier are ambiguous; never required for search.

**Guardrail:** source-app detection is an enhancement. Text search must work without it.

---

## 7. Usefulness filter and content capture

### 7.1 Two-stage triage

**Stage A — rules (always on):**
- Not useful: perceptual-hash duplicates, near-empty OCR (lock/home screen), expired one-time
  codes, system settings screens, low text density.
- Useful: URLs, order/tracking numbers, addresses, receipts/amounts, dense text, language
  study cards, recipes, tickets, QR codes.
- Output: keep / review / discard + a human-readable reason.

**Stage B — classifier (for review/ambiguous):**
- Train on labeled screenshots from the review queue (active learning).
- Features: OCR text (TF-IDF/embeddings) + image embedding + metadata (source app, aspect
  ratio, entity presence).
- Export a small Core ML model; target high precision on "not useful" (avoid losing content)
  and high recall on "useful".
- Optional Foundation Models (iOS 26+) for summaries/reasons where available; not required.

**Stage C — optional VLM:**
- Local Python model for ambiguous layouts (receipts, tables, dense multilingual screens).

### 7.2 Content capture

- Convert useful screenshots into editable **knowledge cards**:
  - Cleaned OCR text, line selection, copy.
  - Key-value fields (prompt/translation for language study; merchant/total for receipts;
    tracking number for deliveries).
  - Links, emails, phones, addresses, dates, QR/barcode payloads.
  - Category, tags, source app, confidence, source thumbnail/crop.
- Optional crop thumbnail of the relevant region; no full-image copy by default.
- Export a card (or a multi-card selection) as Markdown or JSON through the system share
  sheet / Files. Export is user-initiated only; no automatic cloud upload.
- Smart crop (Phase 5) snaps to OCR bounding boxes. Editing happens before cleanup; after
  deletion, only the card text and thumbnail remain.

### 7.3 Organization

- Smart collections: Language & Study, Receipts & Codes, Articles & Quotes, Travel, Shopping,
  Needs Review.
- Tags, categories, date/source filters.
- Duplicate/near-duplicate grouping via pHash + feature prints.
- Semantic search (optional Phase 3): embeddings + hybrid ranking.

---

## 8. Deletion workflow

1. **Fast purge** for `not useful` screenshots: batch review, then delete.
2. **Verified purge** for `useful` screenshots: only after the asset state is `captured`
   and its card has been reviewed. The original can be deleted.
3. **Text review screen** before any useful screenshot is deleted: thumbnail + captured text
   + what will remain after deletion. Because there is no full image copy, this is mandatory.
4. **Batch delete** via `PHAssetChangeRequest.deleteAssets`; iOS shows its confirmation;
   assets go to Recently Deleted (typically 30 days).
5. **Audit log** of what was deleted, when, and how many cards were captured.
6. **Never delete automatically.** The score only sorts into keep / discard / review.
7. Settings: keep originals (default safer), delete after capture (opt-in), exclude
   favorites/albums.

---

## 9. Data model (SQLite / GRDB, sync-ready)

All tables use stable UUIDs and `created_at`/`updated_at`; add `sync_state` for CloudKit.

```sql
CREATE TABLE asset (
  id TEXT PRIMARY KEY,                 -- UUID
  local_identifier TEXT UNIQUE,        -- PHAsset.localIdentifier
  state TEXT NOT NULL,                 -- discovered | downloaded | ocr_pending | ocr_done |
                                       -- enriched | captured | delete_queued | deleted | failed
  created_at REAL, updated_at REAL,
  pixel_width INTEGER, pixel_height INTEGER,
  ocr_engine TEXT,                     -- vision | rapidocr | paddleocr | vlm
  ocr_languages TEXT,                  -- JSON array
  ocr_text TEXT,
  ocr_confidence REAL,
  summary TEXT,
  source_app TEXT,
  source_app_confidence REAL,
  tags_text TEXT,                      -- denormalized tags for FTS
  category TEXT,
  usefulness REAL,                     -- 0..1
  usefulness_reason TEXT,
  phash TEXT,                          -- duplicate detection
  feature_print BLOB,
  thumbnail_path TEXT,                 -- small JPEG, not the original
  is_favorite INTEGER DEFAULT 0,
  deleted_at REAL,
  sync_state TEXT DEFAULT 'local'
);

CREATE TABLE ocr_line (
  id TEXT PRIMARY KEY,
  asset_id TEXT REFERENCES asset(id) ON DELETE CASCADE,
  line_index INTEGER,
  text TEXT,
  bbox TEXT,                           -- normalized [x, y, w, h]
  confidence REAL,
  language TEXT
);

CREATE VIRTUAL TABLE ocr_line_fts USING fts5(
  text,
  content='ocr_line', content_rowid='rowid', tokenize='unicode61'
);

CREATE VIRTUAL TABLE asset_fts USING fts5(
  ocr_text, summary, source_app, tags_text,
  content='asset', content_rowid='rowid', tokenize='unicode61'
);

-- Substring/CJK index; also helps partial words and stylized OCR output.
CREATE VIRTUAL TABLE asset_fts_trigram USING fts5(
  ocr_text, source_app, tags_text,
  content='asset', content_rowid='rowid', tokenize='trigram'
);

CREATE TABLE card (
  id TEXT PRIMARY KEY,
  asset_id TEXT REFERENCES asset(id),
  kind TEXT,                           -- text | link | email | phone | code | qr |
                                       -- receipt | translation | image
  text TEXT,
  markdown TEXT,
  fields_json TEXT,
  crop_path TEXT,
  status TEXT,                         -- inbox | kept | archived
  created_at REAL, updated_at REAL,
  sync_state TEXT DEFAULT 'local'
);

CREATE TABLE tag (id TEXT PRIMARY KEY, name TEXT UNIQUE, color TEXT);
CREATE TABLE card_tag (card_id TEXT, tag_id TEXT, PRIMARY KEY (card_id, tag_id));
CREATE TABLE collection (id TEXT PRIMARY KEY, name TEXT, created_at REAL);
CREATE TABLE card_collection (
  card_id TEXT, collection_id TEXT, PRIMARY KEY (card_id, collection_id)
);

CREATE TABLE index_job (
  asset_id TEXT PRIMARY KEY, state TEXT, retry_count INTEGER,
  last_error TEXT, updated_at REAL
);

CREATE TABLE delete_log (
  asset_id TEXT, deleted_at REAL, captured_card_count INTEGER, result TEXT
);
```

Notes:
- `ocr_line` enables line-level search-hit highlighting; asset-level FTS handles ranking.
- `tags_text` is denormalized into `asset` for the FTS external-content tables; maintain the
  FTS indexes and triggers whenever OCR, tags, or source app changes.
- Word-level boxes are optional (`ocr_word` table) if highlighting needs word precision;
  line-level boxes are sufficient for MVP.
- No full screenshot copy. Thumbnails remain after deletion; text review is mandatory.
- If CloudKit is added, sync cards/tags/collections and text metadata; images stay in Photos
  or in an opt-in asset store.

---

## 10. Search design

- FTS5 `unicode61` for ranked word search + `trigram` for substrings/CJK/OCR noise.
- Prefix queries for as-you-type; normalize case/width/diacritics; preserve display text.
- Query both indexes, fuse results; weight source app/tags > summary > OCR text.
- Filters: date, category, source app, tag, collection, usefulness, has-link/QR,
  processed/unprocessed, original-present/deleted.
- Highlight matches at line level using `ocr_line.bbox`; word-level boxes optional.
- Search "duolingo" must return all known matches; use the 30-query suite as regression.
- Optional semantic search in Phase 3: `NLEmbedding`/CLIP + hybrid rank; not required for MVP.

---

## 11. Phases and timeline

Assumes one developer, full-time; part-time roughly doubles. Total ~3.5–4 months.

| Phase | Time | Deliverables | Exit criteria |
|---|---|---|---|
| **0. Python prototype** | 1 week | RapidOCR/PaddleOCR benchmark on 50–100 screenshots in five languages; Duolingo gate; Japanese Vision check; first usefulness rules; engine decision memo | "duolingo" recovered and searchable; OCR recall/latency documented; engine chosen |
| **1. MVP: ingestion + search** | 2–3 weeks | PhotoKit screenshots-only fetcher; asset state machine; iCloud download/progress; Vision multi-language OCR; GRDB FTS5; search UI with highlights | 1,000 screenshots indexed; search <30 ms; Duolingo query passes; failed assets visible/retryable |
| **2. Capture + filter** | 2–3 weeks | Entity extraction; rules filter; Core ML usefulness classifier; source-app heuristics + thumbnail classifier; keep/discard/review queue; knowledge cards; user-initiated Markdown/JSON card export via share sheet | Useful/not-useful triage is explainable; cards editable; source-app guesses correctable; an exported card opens correctly in Files |
| **3. Organize** | 2 weeks | Categories; tags; smart collections; duplicate grouping; date/source filters; optional semantic search | Library is navigable without the camera roll; duplicates found |
| **4. Safe delete** | 1–2 weeks | Text review screen; fast purge; verified purge; batch PhotoKit deletion; audit log | No useful screenshot deletable before capture review; Recently Deleted explained |
| **5. Editor** | 2–3 weeks | Smart crop to OCR boxes; annotate (PencilKit); redact/blur PII; highlight | Shareable, privacy-safe snippets |
| **6. Release** | 2–3 weeks | Performance profiling; TestFlight; App Store assets/privacy manifest; optional CloudKit sync | Crash-free, review-ready, sync optional |

**Parallelism:** Phase 0 must finish before Phase 1 engine choices are locked. Phases 2 and 3
can overlap once the data model is stable. CloudKit is optional at launch; the schema is
already sync-ready.

---

## 12. Guardrails

- **Nothing is deleted automatically.** The score only sorts into keep / discard / review.
- **Text review before deletion.** With text-only storage, the original cannot be re-read
  once it is gone.
- **iOS confirms every delete batch.** Deleted assets remain in Recently Deleted for a while.
- **No silent skips.** Every screenshot is accounted for in the state machine; failures are
  visible and retryable.
- **No full image copy by default.** Thumbnail + OCR + cards are the durable record; the user
  can opt into keeping originals.
- **Privacy default:** on-device processing; optional Python service is explicit opt-in and
  local-network by default. No analytics/tracking by default.
- **Sync-ready schema from day one:** UUIDs, timestamps, `sync_state`; CloudKit later.
- **Source-app guesses are labels, not facts.** Show confidence; user correction wins.

---

## 13. Testing and evaluation

- **Duolingo gate:** 20–30 screenshots; OCR recovers the word; query returns all of them.
- **OCR benchmark:** CER/WER per language; line coverage; confidence calibration; Vision vs
  RapidOCR vs PaddleOCR.
- **Search:** 30-query suite; recall@10, MRR, zero-result rate, latency; Apple Photos baseline.
- **Filter:** precision/recall/F1 per category; "not useful" precision prioritized to avoid
  losing content; calibration.
- **Source app:** top-1/top-3 accuracy on labeled thumbnails; confidence threshold; drift
  after app redesigns.
- **Ingestion:** 1k–10k assets; iCloud-offloaded assets; limited library access; offline
  retries; kill/resume; thermal/low-power behavior.
- **Deletion:** no asset deletable before capture review; batch confirmation; audit log;
  Recently Deleted explanation.
- **UI:** XCUITest for onboarding, search, review, capture, cleanup; device matrix.

---

## 14. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Vision misses stylized UI fonts | Core search/capture quality drops | Phase 0 benchmark; 2× upscale/contrast; custom words; RapidOCR/PaddleOCR fallback |
| Python backend becomes a required dependency | No offline use, privacy/cost, App Store friction | Keep backend optional; app works fully on-device |
| ONNX/RapidOCR integration is heavy | App size/complexity | Only add if Phase 0 proves Vision insufficient; otherwise optional re-index service |
| Source-app classifier drifts after redesigns | Wrong labels | Heuristics + aliases + confidence; periodic retraining with user corrections |
| No full image copy | Irrecoverable visual detail after deletion | Mandatory text review; thumbnails; "keep original" default; Recently Deleted |
| iCloud assets fail to download | Missing screenshots | Network progress, retries, failed-asset surface, offline queue |
| Deletion rejected in App Store review | Feature blocked | User-initiated, system-confirmed, audit log; fallback "mark for deletion" |
| Classifier needs labeled data | Delayed Phase 2 | Start with rules; active learning from review queue; ship improvements later |
| Large library performance | Crashes/battery drain | Concurrency caps, low QoS, thumbnails, pagination, resumable jobs |
| Duplicate OCR passes | Slow indexing | Script/language detection; cache first-pass result; run second pass only when needed |

---

## 15. What we took from each plan

| Topic | Claude plan | Gemini plan | Redrawn decision |
|---|---|---|---|
| Runtime | Fully on-device | Thin iOS + Python backend | On-device default; Python lab/optional service |
| OCR | Vision multi-pass; RapidOCR ONNX fallback | RapidOCR/PaddleOCR backend; Vision pre-pass | Vision production; RapidOCR/PaddleOCR Phase 0 benchmark + optional escalation |
| Source app | Core ML thumbnail classifier | Heuristics + VLM using UI cues | Heuristics + aliases first; Core ML second; VLM optional |
| Filter | Rules then Core ML | Rules then local LLM/VLM | Rules then Core ML; VLM optional |
| Storage | SQLite FTS5, no full image | SQLite FTS5 + FastAPI | Same on-device storage; Python service optional |
| Deletion | User review + PhotoKit confirmation | Fast purge + verified purge | Adopt both: fast purge for junk, verified purge for useful, text review mandatory |
| Sync | CloudKit later, sync-ready schema | Not detailed | Adopt sync-ready schema from day one |
| Phases | 0–6, ~3.5–4 months | 4 phases | 0–6 with explicit gates; ~3.5–4 months |
| First step | 50–100 screenshots, Phase 0 | Validate Python engine first | Same: Phase 0 Python lab before Swift UI |

---

## 16. Open decisions

1. **Deployment mode:** Mode A (personal + local Python service) vs Mode B (local-first app)
   vs both. Recommended: build Mode B; keep Mode A as an optional advanced mode.
2. **The five languages:** confirm exactly which five (default EN, ZH-Hans, JA, ES, FR).
3. **iOS minimum:** iOS 18 for reach; iOS 26 features gated. Recommended: iOS 18 minimum.
4. **Default deletion behavior:** keep originals until opt-in (recommended) vs delete-after-
   capture default.
5. **Source-app classifier scope:** manual tags/aliases only for v1 vs train top 10–20 apps
   in Phase 2. Recommended: aliases in v1, classifier in Phase 2 if Phase 0 data supports it.
6. **Editor scope:** crop/redact/highlight only vs full annotation suite. Recommended: keep
   Phase 5 minimal.

---

## 17. Immediate next actions

1. Confirm the open decisions above, especially Mode A vs B and the five languages.
2. Export 50–100 screenshots to `samples/`:
   - 20–30 Duolingo screenshots where the word is visible
   - at least 10 per language across the five languages
   - a mix of receipts, chats, articles, code, shopping, travel, memes, settings
3. Run Phase 0:
   - Vision vs RapidOCR vs PaddleOCR on the same set
   - "duolingo" recall, CER/WER, latency
   - Japanese Vision support check on the target device
   - first usefulness rules and duplicate detection
4. Produce the engine decision memo and go/no-go.
5. Only then start Phase 1 (PhotoKit ingestion + Vision OCR + FTS5 search).

If you would rather not share screenshots, I can write the Phase 0 script for you to run
locally; it outputs a report without uploading anything.

---

## 18. Reference implementations (from initial research)

| Project | What to borrow | License |
|---|---|---|
| [gyotaku](https://github.com/xevrion/gyotaku) | OCR → FTS5 → thumbnails → incremental desktop indexing; performance targets | GPL-3.0 (ideas only) |
| [Yank](https://github.com/koksalmehmet/yank) | SwiftUI + Vision OCR + searchable store + tags on iPhone | MIT |
| [Rewind](https://github.com/Boxxelf/Rewind) | PhotoKit screenshots + Vision + staged deletion UX | MIT |
| [RapidOCR](https://github.com/RapidAI/RapidOCR) | ONNX OCR engine for Phase 0 benchmark / fallback | Apache-2.0 |
| [PaddleOCR](https://github.com/PaddlePaddle/PaddleOCR) | High-accuracy OCR, layout/table extraction, PaddleOCR-VL | Apache-2.0 |
| [Docling](https://github.com/docling-project/docling) | Layout/table → Markdown | MIT |
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite + FTS5 on iOS | MIT |

---

## 19. Work log

### 2026-12-12 — parallel wave 1

- Local-only git on `main`; writers use one worktree each under `.worktrees/` (see
  `docs/team/PARALLEL.md`). Qoder Team object is still unpublished; direct supervised agent
  sessions are the working mechanism.
- Merged: Nova's search UX spec (`docs/specs/search-ux.md`); Sentinel's aggregate audit
  (`reports/governance/audit-2026-12-12.md`); sanitized gate logging; Echo's reproducible
  1,000-asset latency harness (`benchmarks/latency_1000/`, measured worst p95 14.3 ms against
  the 30 ms gate, synthetic data only) and the aggregate token-recall script (460/460 on the
  current Phase 0 index); Iris's search failure state, creation-date metadata, full
  token/prefix highlighting, vault backup exclusion, and removal of path/error text from
  `gate.json`.
- In flight: Phase 0 detailed artifacts moved to gitignored `.scratch/phase0` (Sentinel B1,
  merged); the Phase 0 engine memo curated to aggregate-only and named a tracked exception;
  remaining search-spec deltas integrated (50+ cap, partial-index footer, corrected
  zero-result copy, S1/S2 loading, accessibility IDs, `backupExcluded` gate field).
- Simulator gate re-PASSED on 2026-12-12 on merged `main`: 23/23 indexed, 0 failed, 939
  OCR lines, 23 hits, `backupExcluded: true` (first runtime proof of the backup fix), worst
  p95 0.24 ms. Evidence in `reports/phase1/simulator/` (aggregate-only, ignored).
- Next: Sentinel closure audit of B1/B2/W2/W3, then the capped 1,100-asset real-device run.
  Phase 1 exit still requires 1,000 screenshots indexed on device, the on-device Duolingo
  query, p95 < 30 ms, and visible/retryable failures.
- Governance: `.scratch/` is gitignored; `reports/` stays aggregate-only; the tracked
  exception is `reports/governance/`. Signing team ID remains in the local-only project file
  (W1) pending a decision.


### 2026-12-12 — device gate wave 2

- Device-gate evidence trap fixed (`9d287f0`): the script accepted a `gate.json` up to two
  minutes older than the launch, so the 1,100 run collected the previous 5-asset smoke's
  report while the real scan was still running. The script now remembers the pre-launch
  report's date, requires the collected report to be strictly newer, and tightens the clock
  tolerance to 15 s.
- Capped 1,100-asset device run completed (aggregate evidence archived in
  `reports/phase1/device/run-2026-12-12-1100/`): args/reset worked (1,100 attempted,
  0 pending in batch), but 552 indexed / 548 failed / 13,878 pending, 17,250 OCR lines,
  50 hits, `backupExcluded: true`, worst p95 3.49 ms. Failure cause unknown; error text stays
  in the on-device DB.
- Iris added DEBUG aggregate failure buckets (`6c85e38`) so the next gate reports counts per
  bucket (`photoKitNetwork`, `imageUnavailable`, `photoMissing`, `database`, `vision`,
  `cancelled`, `other`) with no error strings exported.
- Nova's spec ruling merged (`d4e879d`): system search-bar hint accepted as a Phase 1
  limitation; S0 copy, results identifier, and one-per-settle VoiceOver announcement merged
  from Iris (`80e90fc`). Vera re-ran the simulator gate on merged main: PASS, 23/23, 0 failed,
  939 lines, 23 hits, `backupExcluded: true`, worst p95 0.45 ms.
- S0 runtime screenshot blocked on this host (no XCUITest; accessibility input denied).
  Iris adding a DEBUG `-initial-tab` launch argument so Vera can capture the empty-query
  state without input tooling.
- Blocker: the physical iPhone was locked again at the next launch attempt; the diagnostic
  device run needs the phone unlocked and awake for its duration.


### 2026-12-13 — device gate wave 3: Phase 1 device gate PASS

- Root-caused the device failures from two local crash-log parses (aggregate only, temp
  copies deleted): both app crashes were `0x8BADF00D` scene-update watchdog terminations
  with the main thread blocked in PhotoKit's Core Data XPC (`AppModel.performScan()` →
  `Collection.map` → `PhotoLibrary.meta(for:)` over all 14,978 assets). Fix (`4838688`):
  `PhotoLibrary.scanMetas(limit:)` enumerates and maps metadata off-main and stops at
  `scanLimit`; `screenshotAssets()` removed. `swiftc -typecheck` clean.
- Added DEBUG error-surface instrumentation (Iris, `b5e4bdd`): `failDomains`, `failCodes`,
  `failCloud`, then `failProbe` {inCloud, local, unknown}, `fallbackAttempted`,
  `fallbackSucceeded`, `freeDiskGB`; aggregate-only, messages never exported.
- COUNT=300 run: 22 indexed / 278 failed, all `CloudPhotoLibraryErrorDomain:1005`.
- Added a one-shot `PHAssetResourceManager` original-resource fallback with ImageIO
  downsampling, off-main (`c4b33b7`, `8c8afeb`). Next run: 201/300, `fallbackAttempted` 99 /
  `fallbackSucceeded` 0, `freeDiskGB` 0 — the phone had under 1 GB free and iCloud-original
  fetches were refused.
- After freeing ~2 GB on the phone: COUNT=300 → **300/300 indexed, 0 failed, 12,053 lines,
  p95 2.1 ms** (archived `reports/phase1/device/run-2026-12-12-300-pass/`). Fallback not
  exercised (`fallbackAttempted` 0): failures were disk-space refusals, not app defects.
- Simulator regression on the fallback build: PASS, 23/23, 939 lines, 23 hits,
  `backupExcluded: true`, worst p95 0.14 ms.
- Full capped gate: **COUNT=1100 → PASS**, 1,100/1,100 indexed, 0 failed, 40,181 OCR lines,
  `searchHits` 50 for `duolingo`, `backupExcluded: true`, worst p95 6.54 ms, `freeDiskGB` 1.
  Evidence: `reports/phase1/device/run-2026-12-13-1100-pass/` (aggregate-only).
- `gate.json` is now 20 keys; `scripts/device_gate.sh` prints fail buckets/domains/codes,
  probe, fallback, and disk aggregates. Phase 1 exit criteria on device are met; Vera to
  re-issue the exit review.
