# Phase 0 — screenshot OCR + FTS5 gate

Local-only benchmark for the screenshot knowledge base. It OCRs a folder of real
screenshots, stores line text and boxes in SQLite, indexes each line with FTS5, and
produces a report that answers the go/no-go question:

> Does `duolingo` return every screenshot where the word is visible?

Nothing is uploaded, copied into the database, or deleted. The database stores OCR text,
normalized boxes, and paths back to your images.

## Setup

Run from the repository root (`/Users/deechiang/qwen-dev`):

```bash
python3 -m venv .venv
.venv/bin/pip install -r phase0/requirements.txt
.venv/bin/python -m phase0 languages
```

`languages` prints the Vision languages supported by this Mac, including whether Japanese
and Simplified Chinese are available. RapidOCR is installed by the requirements. PaddleOCR
is optional and large:

```bash
.venv/bin/pip install -r phase0/requirements-optional.txt
```

## Put screenshots here

```text
samples/
  duolingo/     20–30 real Duolingo screenshots where "Duolingo" is visible
  zh/           Chinese screenshots
  ja/           Japanese screenshots
  es/           Spanish screenshots
  fr/           French screenshots
  misc/         receipts, chats, articles, code, shopping, settings, memes
```

Every image inside `samples/duolingo/` is treated as an expected match. The harness
deduplicates identical files by SHA-256 and reports duplicates instead of indexing them
twice. PNG, JPEG, HEIC/HEIF, TIFF, BMP, and WebP are supported.

## Run

```bash
# Index raw images with Vision and RapidOCR, plus a 2x sharpened variant:
.venv/bin/python -m phase0 run \
  --samples samples \
  --engines vision,rapidocr \
  --preprocess
```

Other useful commands:

```bash
# Faster first pass, raw only:
.venv/bin/python -m phase0 run --engines vision --samples samples

# Vision language behaviour:
#   merge (default) runs Latin, Chinese, and Japanese passes and de-duplicates
#   their lines for maximum recall; "best" keeps only the highest-scoring pass.
.venv/bin/python -m phase0 run --engines vision --vision-mode best

# Query the index:
.venv/bin/python -m phase0 search \
  --db .scratch/phase0/phase0.sqlite \
  --query duolingo

# Regenerate reports without rerunning OCR:
.venv/bin/python -m phase0 report --samples samples
```

Defaults: `samples/` at the repository root, detailed output in `.scratch/phase0/`, and
the query suite in `phase0/queries.json`. Re-running skips successful OCR runs; use
`--force` to redo them. `--limit 5` is useful for a quick smoke test. `--out` still
accepts an explicit path, but detailed artifacts must not be written under `reports/`.

## Outputs

All generated files below land in the detailed output directory (`.scratch/phase0/` by
default). They contain OCR text, filenames, or paths and are **not** aggregate evidence.

| File | Contents |
|---|---|
| `.scratch/phase0/report.html` | Human-readable gate, per-engine summary, query results, OCR text, failures |
| `.scratch/phase0/report.json` | Same data for automation |
| `.scratch/phase0/runs.csv` | One row per screenshot/engine/variant, including OCR text |
| `.scratch/phase0/queries.csv` | One row per query/engine/variant with hits and recall |
| `.scratch/phase0/phase0.sqlite` | `asset`, `run`, `ocr_line`, `search_fts`, `search_trigram` |

The HTML report links thumbnails to the original local files by `file://` URI. It does not
embed copies.

`reports/phase0/` is reserved for aggregate-only deliverables such as the engine decision
memo: counts, recall percentages, and latency. Never copy the database, per-sample CSV,
or the HTML/JSON reports there — they carry OCR text, filenames, and absolute paths.

## Reading the gate

- `PASS` — every expected Duolingo screenshot has the word in OCR and is returned by FTS.
- `FAIL_OCR` — one or more expected screenshots do not contain `duolingo` in OCR output.
  Try the `2x` variant, check the Vision language passes, then look at RapidOCR/PaddleOCR.
- `FAIL_INDEX` — OCR contains the word but search does not return the asset. This is a
  tokenizer/indexing bug and must be fixed before building UI.
- `NOT RUN` — no images in `samples/duolingo/` or no OCR runs yet.

The query suite also records zero-result queries, latency, and which index matched
(`fts`, `trigram`, or `like`). That is the evidence for the Phase 0 engine decision memo.

## Tests

```bash
.venv/bin/python -m unittest discover -s phase0/tests -v
```

These tests cover word/prefix search, trigram substrings, CJK queries, the LIKE fallback,
engine filtering, and both gate outcomes. They do not require Vision or RapidOCR.

## Scope

This is a benchmark, not the production schema. The iOS app will use PhotoKit, Vision,
GRDB/FTS5, and the app-specific asset state machine. This harness exists to choose the OCR
engine and prove that text search works on the real library before SwiftUI work starts.
