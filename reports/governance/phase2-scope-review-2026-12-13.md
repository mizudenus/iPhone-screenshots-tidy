# Phase 2 scope review — 2026-12-13

- **Reviewer:** Sentinel, independent data-governance regulator
- **Baseline:** `agent/sentinel` at `ce37054` (merge of Phase 2 Stage A; `main` merged first)
- **Overall verdict:** **APPROVED WITH CONDITIONS** — Stage A has no privacy blocker. The
  export UI may be built, but must not be accepted until the export conditions below are met.
- **Method:** static source audit of the Stage A diff and the Phase 2 spec; source inspection
  of the benchmark harness only. No simulator or device run, no image, Photos database, or
  vault database opened, and no benchmark executed against a real index. Aggregate-only.

## Verdicts

| # | Item | Ruling |
|---|---|---|
| 1 | New entity PII surface (`asset_entity`) | **APPROVED WITH CONDITIONS** |
| 2 | Export surface per `docs/specs/capture-filter.md` §10 | **APPROVED WITH CONDITIONS** |
| 3 | Source-app guesses | **APPROVED WITH CONDITIONS** |
| 4 | `AGENTS.md` / `DEV_PLAN.md` Phase 2 privacy framing | **APPROVED WITH CONDITIONS** — corrections required from Atlas |

## 1. Entity PII surface — APPROVED WITH CONDITIONS

### Evidence checked

- **Backup exclusion is unchanged and covers the new table.** The production vault directory
  is marked `isExcludedFromBackup = true` in `ios/ScreenshotVault/Data/VaultDatabase.swift:35`;
  `backupExcluded` reports it at `:65-70`. `asset_entity` is created in the same database at
  `:625-635`, so it inherits the directory exclusion. The only production construction is
  `VaultDatabase()` at `ios/ScreenshotVault/App/AppModel.swift:177`; the explicit-URL
  initializer is used by tests.
- **Deletion is wired.** `PRAGMA foreign_keys = ON` at `:54`; `asset_entity.asset_id` and
  `line_id` both use `ON DELETE CASCADE` at `:627` and `:630`. Re-index deletes the asset's
  entities at `:155` before inserting replacements at `:160-173`; `saveOCR` calls
  `deleteIndexedLines` at `:240`, which deletes entities at `:679-703`; `resetForRetry` at
  `:311-324` and `resetIndex` at `:334-349` clear them. No entity row survives its asset or
  OCR line.
- **No read or export path exists yet.** A repo-wide Swift search for `asset_entity` returns
  only the write/delete code in `VaultDatabase.swift` and the extraction write in
  `AppModel.swift:625-639`. `RootView.swift` gate output has zero entity references; its key
  set remains counts, enums, fixed query, latency, failure buckets/domains/codes, fallback
  counters, probe buckets, free space, and backup exclusion. `ScanView.swift` has zero entity
  references (the Stage A addition is the disk-space warning only). No feature view displays
  entity values.
- **Extraction is local and image-free.** `EntityExtractor.swift` uses `NSDataDetector` plus
  two anchored regexes and runs over stored OCR lines, not images; `AppModel.swift:623-633`
  invokes it in a detached task over saved line text. `SourceAppHeuristic.swift` is pure text
  logic. Neither opens the network or a model file.
- **No new permission, entitlement, background mode, network API, or SDK.** The Stage A iOS
  diff adds two Swift files and changes only app logic/project references; no project setting,
  framework, or package is added. Project counts remain: one distinct
  Photos usage key (two build-configuration occurrences), zero add-usage strings, zero
  entitlement settings, zero background modes, zero Network/CloudKit/AdSupport frameworks.
  New imports are `Foundation` only.
- **DEBUG test hooks are compiled out of Release.** `-fail-inject` is declared and used under
  `#if DEBUG` (`AppModel.swift:53-59`, `:554-564`, `:662-675`); the `-disk-free-gb` override is
  also under `#if DEBUG` (`:205-211`). The low-disk guard only blocks a scan and warns; it
  deletes nothing.
- **Benchmark harness is read-only and aggregate-only.** `evaluate.py:379` and
  `label_helper.py:180` open SQLite with `mode=ro`; `evaluate.py:67-72` and
  `label_helper.py:143-149` refuse any in-repo write outside `.scratch/`; labels default under
  `.scratch/` and `.scratch/` is ignored by `.gitignore:12`. Imports are standard library plus
  local modules; `urllib.parse` is parsing only, not network. Report/stdout fields are counts,
  rates, scores, and closed-vocabulary reason strings. `--export-map` writes an opaque-id to
  repo-relative-path map, but only inside `.scratch/` and with a "path withheld" console line.

### Conditions

- **C-ENTITY-1 — No silent read path.** Until the card UI lands, no code may read
  `asset_entity` except the future card preview/share. Entity values must never enter
  `gate.json`, logs, crash reports, analytics, screenshots, or tracked reports. Add a source
  grep/CI guard when the first read API is added.
- **C-ENTITY-2 — Correction overrides the heuristic.** A user source-app correction must be
  stored separately from the heuristic guess, survive re-index and retry, and win over the
  heuristic. `markIndexed` currently always rewrites `source_guess`; it must not overwrite a
  user-confirmed label.
- **C-ENTITY-3 — Post-Stage A evidence.** Before Phase 2 acceptance, run a simulator/device
  gate on Stage A and confirm `backupExcluded: true`, an unchanged gate key set, and no entity
  values in the report. Any gate screenshot showing card UI must use synthetic fixture data,
  never user entity values.
- **C-ENTITY-4 — Benchmarks stay local.** Keep labels, reports, and `--export-map` output under
  `.scratch/`; never force-add or paste them. An out-of-repo `--out` is a user-chosen local
  file, not a transfer, but must not be committed.

## 2. Export spec §10 — APPROVED WITH CONDITIONS

The spec direction is correct: export is a user action on one card; the app writes one
temporary file and hands exactly one file to the system share sheet; the user chooses the
destination; there is no upload, no background export, no destination log, and no multi-card
export in Phase 2 (`docs/specs/capture-filter.md:323-339`, `:536-543`, `:585-595`). Export
contents omit asset IDs, PhotoKit identifiers, filenames, paths, OCR line IDs, bounding boxes,
scores, and card UUIDs (`:386-389`). The spec is approved as written, subject to these binding
implementation conditions:

- **C-EXPORT-1 — One card, one file, one item.** The share sheet receives exactly one file
  URL. No multi-card selection, no additional text/image items, no "export all", and Share is
  disabled for an empty card.
- **C-EXPORT-2 — No write before Share.** Preview and byte-size are computed in memory; no
  file is written until the user taps **Share…**. No destination is preselected, remembered,
  or inferred; no export runs in the background or on a timer.
- **C-EXPORT-3 — Temporary file protection and cleanup.** Write the temp file with explicit
  `FileProtectionType.complete` (or stronger), exclude it from backup, and delete it on
  success, cancel, error, and next launch after an interrupted share. No stale
  `screenshot-vault-card-*` file may remain.
- **C-EXPORT-4 — Allowlist construction.** Build the Markdown/JSON from an explicit allowlist
  of card fields. Never encode a database row, `VaultAsset`, or the whole card model. JSON must
  use `schema: screenshot-vault.card/v1`; source confidence is the enum
  `likely | maybe | none`, never a raw score.
- **C-EXPORT-5 — Share sheet is the only egress.** No `URLSession`, socket, WebSocket,
  telemetry, crash-reporting SDK, analytics event, or destination/history log in the export
  path. Export must produce identical files in airplane mode. Do not write destination or
  last-used app to `UserDefaults`, Keychain, or the vault.
- **C-EXPORT-6 — User-visible privacy copy.** The X0 copy must match §10: no account, no
  server, no automatic upload, user chooses the destination. Do not promise encryption,
  backup, or cloud behavior.
- **C-EXPORT-7 — Tests must not expose values.** CF-14 through CF-17 must be verified by
  parsing keys, sizes, and redaction booleans, not by printing card content. Any captured
  export file is deleted after the check.

## 3. Source-app guesses — APPROVED WITH CONDITIONS

`SourceAppHeuristic.swift` is keyword/phrase scoring over stored OCR text, with structural
signals (line length, currency glyph, fixed category order). It has no network, no model file,
no image access, no third-party SDK, and deterministic output. Confidence is bounded to
0–0.95; scores below 2 return `unknown` with 0 or 0.3. This matches the Phase 2 Stage A scope.

Conditions:

- **C-SRC-1 — Keep it keyword-only.** No classifier, Core ML model, VLM, or SDK may be added
  to Phase 2 Stage A. Any future classifier requires a separate Sentinel review covering
  on-device execution, image handling, and no transfer.
- **C-SRC-2 — Bands, not raw scores.** The UI must map confidence to the spec bands
  (≥0.80 likely, 0.50–0.79 maybe, <0.50 none) and must never display the numeric confidence.
  VoiceOver must read the confidence word.
- **C-SRC-3 — Correction wins.** Store a user-confirmed label per app on-device; it must
  override future guesses and survive relaunch, re-index, and retry. Export `corrected: true`
  and no raw score. Free-text app names stay on-device; no app-name list leaves the device.
- **C-SRC-4 — No evidence export.** `source_guess` and `source_confidence` may remain in the
  backup-excluded vault, but must not be added to gate evidence or tracked reports.

## 4. `AGENTS.md` / `DEV_PLAN.md` privacy framing — APPROVED WITH CONDITIONS

Reported to Atlas; Sentinel did not edit Atlas-owned paths.

- **D1 — `DEV_PLAN.md:282`:** "a card (or a multi-card selection)" conflicts with Phase 2
  one-card export and with `docs/specs/capture-filter.md:36` and `:539`. Change to one card in
  Phase 2; multi-card is Phase 3.
- **D2 — `DEV_PLAN.md:434` and `:438`:** the Phase 2 row lists a Core ML usefulness classifier
  and a thumbnail classifier, and the release row lists optional CloudKit sync. Stage A ships
  rules plus a keyword-only source-app heuristic. Mark classifiers as future/optional and
  requiring separate privacy review; do not describe CloudKit as Phase 2. CloudKit is a
  network surface and is not approved by this review.
- **D3 — `DEV_PLAN.md:280-281`:** "source thumbnail/crop" and optional crop thumbnails are
  image data. They are outside this spec's no-image card/export boundary and need a separate
  review before storage.
- **D4 — `DEV_PLAN.md:456`:** "optional Python service … local-network" still sends
  screenshots or OCR off the phone. That is not approved by this review; any such service
  requires a masked/aggregate design and explicit opt-in, not merely "local-network".
- **D5 — `docs/specs/capture-filter.md:37`:** "the classifier is Iris/Echo's build" implies a
  classifier in this scope. Reword to keyword-only in Phase 2, with any classifier deferred
  and separately reviewed.
- **D6 — `AGENTS.md:41`:** says Phase 2 may start after the follow-ups, but Stage A is already
  merged at `ce37054`. Update the status line. Add an explicit rule at `AGENTS.md:117-120`:
  entity values (link/email/phone/date/amount) are PII; they never enter gate evidence, logs,
  screenshots, or reports, and only a user-initiated card share may export them. Align
  "no uploads" with "the user-initiated share sheet is the only egress."

## Residual items

- **W1** (signing identity in tracked project settings) and **W4** (7 absolute local paths in
  3 tracked docs) remain open from prior audits; both are outside this Phase 2 scope.
- **R1** (benchmark `--out` guard) is now covered: `_require_scratch` rejects in-repo paths
  outside `.scratch/` in both benchmark tools. No open action.
- No post-Stage A runtime gate artifact was available. This review is static; C-ENTITY-3
  supplies the missing evidence gate.

## Sign-off

**APPROVED WITH CONDITIONS** for Phase 2 Stage A. The entity table, keyword-only source-app
guess, DEBUG injection, and low-disk guard add no new permission, network surface, analytics,
or SDK. Export UI implementation may proceed only under C-EXPORT-1 through C-EXPORT-7. Any
change to permissions, network APIs, Photos mutation, telemetry, export, or entity read paths
voids this review and requires re-review.

— Sentinel
