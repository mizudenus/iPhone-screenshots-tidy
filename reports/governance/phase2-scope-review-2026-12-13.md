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

---

## Addendum — Stage B1 data layer (2026-12-13)

- **Baseline:** `agent/sentinel` at `fe0436e` (Stage B1 merge; `main` merged first).
- **Verdict:** **APPROVED WITH CONDITIONS** for the data layer. Stage C UI work may start,
  but correction UI/card/export acceptance is gated by the conditions below.
- **Method:** static source audit plus the synthetic data-layer harness. No device run, no
  user database or screenshot opened. Harness: `ios/Harness/run.sh` exit 0, 116 checks
  passed, 0 failed; fixtures are synthetic and the temporary database is deleted.

### Ruling 1 — `card.asset_id` as the internal PhotoKit identifier

**ACCEPTABLE WITH CONDITIONS.** This is a local-only key in the same backup-excluded vault
database, and the app already stores PhotoKit local identifiers for the `asset` table. Cards
must outlive the screenshot, so a plain text reference without a cascading foreign key is the
right shape. It is not a display identifier and must never become one. No alternative opaque
UUID-plus-mapping table is required; that would add a second local identifier store without
removing the need for the PhotoKit reference.

Binding conditions:

- **C-CARD-1 — Internal only.** `card.asset_id` / `CaptureCard.assetID` must never appear in
  UI text, accessibility labels, file names, error messages, logs, crash reports, analytics,
  gate evidence, tracked reports, `fields_json`, or export output. Do not use it as a `View.id`,
  `Identifiable` identifier, or `String(describing:)` target. The display identity is the card
  UUID and the source date.
- **C-CARD-2 — Export allowlist.** The Markdown/JSON writer must build from explicit card
  fields, source date, and snapshotted source-app label. It must never encode `CaptureCard` or
  query the asset by `assetID`. CF-16 must include an assertion that the exported bytes do not
  contain the source asset identifier.
- **C-CARD-3 — Stale cards degrade safely.** After Phase 4 deletes a screenshot, a card must
  still open and export from its snapshot. A missing asset may remove the thumbnail, but must
  not produce an error containing the identifier, a filename, or a path.
- **C-CARD-4 — No sync, no backup, no card indexing.** The card table, including `asset_id`,
  stays in the excluded vault and is not synced, backed up, FTS-indexed, or added to gate
  evidence. Card search remains a Phase 3 decision.
- **C-CARD-5 — Correct the comments.** `ios/ScreenshotVault/Data/Card.swift:63-65` and the
  `card` schema comment at `ios/ScreenshotVault/Data/VaultDatabase.swift:985-988` claim no
  PhotoKit identifiers are stored, but `asset_id` is one. Reword to "the PhotoKit identifier
  is stored internally only" so future code does not rely on a false invariant.

### Ruling 2 — per-asset correction now, per-app propagation before Stage C

**CONFIRMED WITH AMENDMENT.** Per-asset `source_override` is accepted as the Stage B1
data-layer primitive. It wins over the heuristic (`SourceAppLabel.effective` checks override
first), and the harness proves it survives `markIndexed`, `resetForRetry`, and relaunch. A
full per-app policy is not required before UI code starts, but it is required before the
correction UI is accepted.

Binding amendments:

- **C-SRC-5 — Add the per-app table before correction UI acceptance.** Add a small on-device
  table keyed by the normalized heuristic app label (not arbitrary free text), with the
  user-confirmed label and timestamp. It stays in the backup-excluded vault, never appears in
  gate evidence/export/logs, and no installed-app list leaves the device. Empty/`unknown`
  guesses cannot seed a rule.
- **Precedence:** per-app user-confirmed label over per-asset override over heuristic. The
  per-asset override remains the fallback when no per-app rule matches. A saved card must
  snapshot the effective label at capture, so a later per-app change never rewrites the card;
  the UI must show provenance ("set by you for this app" vs "set by you for this screenshot")
  and offer **Update source app** rather than silently changing a saved card.
- **Debug reset:** if the DEBUG whole-vault reset is kept, it must clear the per-app rules too
  for deterministic gate runs. It must remain unreachable from Release and from any user UI.

### Ruling 3 — additional Stage C conditions

These are binding on the review queue, capture sheet, card screen, and share-sheet export, in
addition to C-EXPORT-1…7 and C-SRC-1…4:

- **C-UI-1 — Decisions are labels only.** Keep/review/discard never deletes, archives, hides,
  moves, or mutates a PhotoKit asset. No trash/swipe-to-delete affordance. The review queue
  may show aggregate counts; no per-asset content in gate evidence.
- **C-UI-2 — No score theater or text leakage.** `usefulness_score` is never shown as a
  number or percentage; only the band and one closed-vocabulary reason. Reasons never
  interpolate OCR text, entities, or filenames, and never enter gate evidence/logs.
- **C-UI-3 — Capture is user-authored.** The capture sheet writes only the `CardKind`
  allowlist; unknown fields are rejected; no auto-save, auto-capture, or background capture.
  Fields/body stay on-device until the user opens the share sheet.
- **C-UI-4 — No image bytes in cards.** The card screen may request the existing thumbnail on
  demand; no image/thumbnail is stored in `card`, `fields_json`, exports, or reports. Deleting
  a card touches only that card row.
- **C-UI-5 — Source snapshot on the card.** Before export is accepted, the card must persist
  the source-app label/band/corrected state at capture time (and keep the source date). Export
  reads that snapshot, not the live asset row, so `asset_id` is not needed at export time.
- **C-UI-6 — Evidence hygiene.** Do not add `source_override`, `asset_decision`,
  `usefulness_score`, `usefulness_reason`, card fields, or `asset_id` to gate JSON or tracked
  reports. Any Stage C gate screenshot showing card/queue UI must use synthetic fixtures.
- **C-UI-7 — No new access.** Stage C adds no permission, entitlement, background mode,
  network API, analytics, or third-party SDK. The share sheet remains the only egress; C-EXPORT
  conditions continue to apply. Any change to these surfaces voids this review.

### Evidence checked

- Schema: `asset_decision` and `card` tables at `VaultDatabase.swift:977-1002`; `card.asset_id`
  is intentionally not a foreign key; `asset_decision.asset_id` cascades. Production vault
  path remains `VaultDatabase()` at `AppModel.swift:177`; same backup-excluded directory.
- Correction persistence: `source_override` columns at `VaultDatabase.swift:1030-1031`;
  `markIndexed` does not touch them (`:147-149`); `resetForRetry` clears only the heuristic
  (`:324-333`); `sourceLabel` checks override first (`:427-440`).
- Decisions: `asset_decision` label table and `decisionCounts` aggregate at `:977-981` and
  `:499-519`; no PhotoKit mutation.
- Usefulness: pure scorer at `UsefulnessScorer.swift`; closed reason vocabulary and no OCR
  text in reasons; `AppModel.swift:623-658` runs it over stored lines only.
- No new permissions/network: one distinct Photos usage key (two build-configuration
  occurrences), zero add-usage, zero entitlements, zero background modes, zero
  Network/CloudKit/AdSupport frameworks; new files import `Foundation` only.
- No UI/gate read path: Swift search finds no `CaptureCard`/`ReviewDecision`/card API use in
  `Features/` or `RootView.swift`; in the app target, the only `print` is the fixed GATE_JSON
  line.
- Harness: synthetic fixtures, temporary DB under the system temp directory, cleanup deferred;
  output only pass/fail counts and closed-vocabulary reasons/scores.

### Residual risks

- Per-app propagation is not implemented; C-SRC-5 gates the correction UI.
- Cards do not yet snapshot the source-app label; C-UI-5 gates export acceptance.
- The data-layer harness does not exercise a real index or device gate; C-UI-6 requires the
  post-B1 evidence run.
- W1/W4 remain open from prior audits.

— Sentinel

---

## Addendum — Stage C1 UI, capture, cards (2026-12-13)

- **Baseline:** `agent/sentinel` at `9c584ff` (merge of Stage C1 `16cbf56`; diff
  `60c9482..9c584ff`).
- **Verdict:** **APPROVED WITH CONDITIONS**. C1 has no privacy blocker, no new egress, and no
  exposed PhotoKit identifier. The conditions are documentation/copy hygiene, one pre-existing
  error-surface fix, and a reset regression guard.
- **Method:** static diff/source audit plus the synthetic data-layer harness. No simulator or
  device gate, and no vault database, Photos database, or image opened. `ios/Harness/run.sh`
  exit 0: **158 checks passed, 0 failed**.

### Rulings

**C-SRC — PASS.**

- Rule keys are normalized heuristic categories only. `SourceAppLabel.ruleKey(forGuess:)` trims,
  lowercases, and rejects blank, `unknown`, and non-category values
  (`ios/ScreenshotVault/Data/SourceAppLabel.swift:102-109`). `setAppRule` rejects invalid keys
  before writing (`ios/ScreenshotVault/Data/VaultDatabase.swift:462-486`). The table is
  `source_app_rule(guess TEXT PRIMARY KEY, label TEXT, updated_at REAL)`
  (`:1250-1254`).
- Precedence is identical in `sourceLabel` (`:428-446`), `reviewRows` (`:600-638`),
  `reviewRow` (`:641-671`), `createCard` (`:690-744`), and `updateCardSourceApp`
  (`:764-804`): per-app confirmed label > per-asset override > heuristic. The harness exercises
  all three and the per-app-over-override case.
- Snapshots store only label, band, corrected, and scope. `CardSourceApp` has no confidence
  field (`SourceAppLabel.swift:120-143`); `card` has no confidence column
  (`VaultDatabase.swift:1228-1242`).
- Corrections survive re-index/retry. `markIndexed` does not write `source_override`
  (`VaultDatabase.swift:150-211`); `resetForRetry` clears only heuristic/score fields
  (`:324-343`); decisions and per-app rules live in separate tables. Harness covers relaunch,
  re-index, and retry persistence.
- No evidence export: `source_app_rule`, `source_override`, `source_confidence`, and card
  fields have zero references in `RootView.swift` or the feature views.
- No installed-app enumeration or free-form device read. `SourceAppChooser` uses a static local
  suggestion list plus user-typed text; nothing is queried or transmitted
  (`ios/ScreenshotVault/Features/SourceAppBadge.swift:230-280`).

**C-CARD — PASS.**

- `card.asset_id` remains internal: schema comment `VaultDatabase.swift:1223-1227`,
  `CaptureCard` comment `ios/ScreenshotVault/Data/Card.swift:63-81`. No UI text,
  accessibility string, View id, log, error, `fields_json`, or export use. `assetID`
  occurrences in the feature files are internal plumbing only (thumbnail request, DB lookup,
  navigation input); `ReviewItemView.swift:148` uses the card UUID (`savedCard.id`) as the
  display identity, which C-CARD-1 permits.
- Cards snapshot the card text and effective source label at capture
  (`VaultDatabase.swift:690-744`). `updateCard` updates title/body/fields only and does not
  touch the source snapshot (`:807-831`). The only snapshot rewrite is the explicit
  `updateCardSourceApp` (`:764-804`), reached only from the user menu action
  (`ios/ScreenshotVault/Features/CardScreenView.swift:38-49,325-332`).
- Delete-card copy and behavior touch only the card: “Delete this card? The screenshot stays in
  Photos.” (`CardScreenView.swift:246`); SQL is `DELETE FROM card WHERE id = ?`
  (`VaultDatabase.swift:834-840`).

**C-EXPORT — PASS.**

- No share, export, pasteboard, document-picker, or file-writer code exists in C1. The only
  `.write(to:)` in the app target is the pre-existing DEBUG `gate.json` evidence writer
  (`ios/ScreenshotVault/App/RootView.swift:126`); it writes aggregate gate fields only.
- The gate key set is unchanged by C1: 19 unconditional keys plus optional `backupExcluded`
  equals **20 when present**; no card, rule, override, score, label, or asset field is present.
  The `RootView` C1 diff adds only the Review tab.
- No card file writer exists, so temporary-file protection and cleanup cannot regress in C1.
  X0 remains Stage C2 and must satisfy C-EXPORT-1 through C-EXPORT-7 before any egress control
  is enabled.

**Privacy surfaces — PASS, with one pre-existing exception (C-UI-9).**

- New C1 error and failure copy is fixed text, not interpolated:
  `ReviewView.swift:322`, `ReviewItemView.swift:262-264`, `CardScreenView.swift:29-31,118`,
  `CaptureSheet.swift:347`, `SourceAppBadge.swift:203,212,222`.
- No C1 logging. The only `print` remains the fixed GATE_JSON line
  (`RootView.swift:127`).
- Dynamic accessibility labels derive only from display date, closed-vocabulary reason, band,
  and source-app label; no OCR text, entity value, filename, asset ID, or card ID appears in an
  accessibility identifier. Relevant checks: `ReviewView.swift:502`,
  `CardScreenView.swift:143,166`, `CaptureSheet.swift:331`, `SourceAppBadge.swift:22,195`,
  `AssetDetailView.swift:312`.
- Review identifiers are benign: `ReviewRow.id` is the internal asset key used for row identity
  and navigation, never announced; accessibility identifiers are fixed (`review.row`,
  `review.*`), not per-asset strings.
- OCR text is rendered only in the user-facing OCR preview and card editors, as designed; it is
  not logged, used in identifiers, or added to gate evidence.
- **Exception:** `AssetDetailView.swift:125` still renders stored `asset.error` raw. This is
  pre-existing, not introduced by C1, but it is not fixed copy and could carry an
  identifier-bearing localized error. See C-UI-9.

### Reset-semantics ruling

**ACCEPTABLE under C-ENTITY-2, with C-RESET-1.** The explicit DEBUG `-reset-index` path deletes
`asset_decision`, `source_app_rule`, `asset_entity`, FTS rows, and OCR lines, and clears
`source_guess`, `source_confidence`, `source_override`, and usefulness fields
(`VaultDatabase.swift:353-384`). It keeps `card` rows, including their snapshots. The call site
is inside `#if DEBUG` and requires the `-reset-index` argument (`AppModel.swift:611-623`).
Normal re-index and retry do not clear corrections: `markIndexed` preserves `source_override`,
`resetForRetry` preserves it, and per-app rules/decisions are separate tables. Therefore an
explicit reset is a deliberate test wipe, not the normal re-index path prohibited by
C-ENTITY-2.

### New conditions

- **C-CARD-6 — Correct the `createCard` comment.** `VaultDatabase.swift:687` still says no
  local identifier is stored, but `asset_id` stores the PhotoKit identifier. Reword to match
  `Card.swift:63-81` and the schema comment: the PhotoKit identifier is stored internally only
  in `asset_id`, and is never surfaced, announced, logged, or exported. No runtime change.
- **C-UI-8 — Treat share/export copy as forward-looking only.** `CardScreenView.swift:123`
  (“until you share it”) and `CaptureSheet.swift:84` (“until you export them”) mention egress
  that does not exist. This is copy only, not a path. Do not add a share button, pasteboard
  writer, or file writer until X0 is reviewed under C-EXPORT-1 through C-EXPORT-7; if Product
  wants no implied capability, reword both strings to “Stays on this iPhone.”
- **C-UI-9 — Fixed error copy in asset detail.** `AssetDetailView.swift:125` renders
  `asset.error` raw. Replace it with fixed copy or a closed mapping before Phase 2 exit; never
  add `asset.error` to gate evidence, logs, reports, or export. Pre-existing, not a C1 blocker.
- **C-RESET-1 — Keep the explicit reset a wipe, never an automatic step.** `resetIndex` must
  remain reachable only from the `#if DEBUG` `-reset-index` path
  (`AppModel.swift:611-623`), never from user UI or Release. Normal re-index/retry
  (`VaultDatabase.swift:150-211,324-343`) must continue to preserve per-asset overrides,
  per-app rules, and decisions; cards and their snapshots stay. Add a regression assertion if
  reset semantics change.

### Observations (non-blocking)

- `CardScreenView.swift:123` and `CaptureSheet.swift:84` are the only share/export references;
  neither is a path. There is no `UIActivityViewController`, `ShareLink`, `UIPasteboard`,
  document picker, or card file writer in C1.
- The pre-existing `textSelection(.enabled)` on OCR text at `AssetDetailView.swift:173` is a
  user-initiated local copy affordance, not a card export path. It is not changed by C1.
- “Use the guess” clears the per-app rule for the heuristic category as well as the per-asset
  override. The provenance line says “Set by you for this app,” but the action’s scope should
  stay explicit so a user does not unintentionally drop a category-wide correction.

— Sentinel

---

# C2 addendum — single-card export X0 (rungs `0e4b68d`, `34e6990`, `5a2722b`, `e945580`, `f710a6c`)

Reviewed `git diff e05b2f0..0e4b68d` (8 files), the follow-up copy/escaping delta
`0e4b68d..34e6990` (3 files), the C-EXPORT-8 fix delta `34e6990..5a2722b` (1 file), the
comment-only delta `5a2722b..e945580` (1 file), the launch-sweep delta `e945580..f710a6c`
(2 files), the current `CardExport`/`CardExportSheet`/`CardScreenView`/`RootView` sources, the
C1 condition-fix range `98b91f8..e05b2f0`, and local synthetic harness runs. No simulator or
device gate was run; Vera gates independently.

**VERDICT: APPROVED — all C2 conditions discharged at `5a2722b`; documentation closed at
`e945580`; C-EXPORT-3 completed at `f710a6c`.** The `0e4b68d` and `34e6990` rungs were approved
with conditions C-EXPORT-8 and C-EXPORT-9; both are closed below.

## C-EXPORT-1 … C-EXPORT-7

**C-EXPORT-1 (one card, one file, one activity item) — PASS.** `CardExportContent` carries no
asset identifier by construction (`Data/CardExport.swift:31-68`). The sheet builds one document
for the selected format and the share controller receives exactly `[url]`
(`Features/CardExportSheet.swift:239`). No multi-card selector, loop, or batch entry point
exists in the diff; the only export trigger is the per-card Share toolbar item
(`Features/CardScreenView.swift:60-70`).

**C-EXPORT-2 (nothing written before Share; previews from memory) — PASS.** Both documents are
built as strings in memory; byte count and the three preview lines derive from that string
(`Data/CardExport.swift:79-98`). `share()` is the only caller of the file writer
(`Features/CardExportSheet.swift:150-168`). The DEBUG `-export-preview` path only sets
`showExport = true` (`Features/CardScreenView.swift:344-352`), so opening the sheet writes
nothing. Iris’s runtime check (zero export files and no export directory after both previews)
matches the code.

**C-EXPORT-3 (protection, backup exclusion, cleanup, stale sweep) — PASS.** The directory and
file are created with complete data protection; the write is atomic with
`.completeFileProtection`, and both directory and file are marked backup-excluded
(`Features/CardExportSheet.swift:258-286`). Cleanup runs from the activity completion handler
(covers success, cancel, and error), the activity sheet’s `onDismiss`, and the export sheet’s
`onDisappear`; a prefix-keyed stale sweep runs before every write and on disappear
(`Features/CardExportSheet.swift:84-90,241-248,294-309`). A process kill during an interrupted
share can leave one protected, backup-excluded file inside the app sandbox; at `f710a6c` the
app sweeps it from the temporary export directory on every launch before any UI
(`App/ScreenshotVaultApp.swift:7-11`), and `removeStaleFiles` no longer creates that directory
when absent. It deletes only prefix-matching files. The earlier “swept on next export”
acceptance is moot: interrupted-share cleanup is now fully met. No file can leave the sandbox
without a user-completed share, and no raw content is copied elsewhere.

**C-EXPORT-4 (allowlists and minimal fields) — PASS.** Markdown emits only the §10.1 lines;
JSON emits only the §10.2 keys (`Data/CardExport.swift:159-214,217-273`). There is no asset ID,
PhotoKit identifier, filename, path, OCR line ID, bounding box, score, or raw database key:
fields are filtered to `kind.allowedFields` in fixed `CardFields.order`, blanks are dropped, and
unknown keys cannot pass (`Data/CardExport.swift:283-299`). A corrected source label serializes
as confidence `none` with `corrected: true` (`Data/CardExport.swift:250-260`); the Markdown
source line uses the closed words `likely`/`maybe`/`set by you` and is omitted when unusable
(`Data/CardExport.swift:178-184,343-354`). Empty cards disable Share (`Data/CardExport.swift:
118-124`; `Features/CardExportSheet.swift:50-56`). Value escaping covers inline Markdown
specials and a leading block marker; body escaping covers heading, quote, code-fence,
thematic-break, and setext-underline markers while preserving paragraph breaks (as tightened
at `34e6990`; see C-EXPORT-9).

**C-EXPORT-5 (share sheet is the only egress; no silent network) — PASS.** The only egress is
`UIActivityViewController` with one local file URL (`Features/CardExportSheet.swift:230-255`).
A repository-wide static scan of the app and harness found no `URLSession`, `URLRequest`,
socket/WebSocket, `UIPasteboard`, analytics, telemetry, crash-reporting, or third-party SDK
use. The project file delta adds only the two new source files; no framework, entitlement,
background mode, or ATS change. The Info.plist photo usage string and the single read-capable
PhotoKit request are unchanged, with no `performChanges` and no add-usage string
(`Ingestion/PhotoLibrary.swift:43`). Export output is produced entirely from local strings and
timestamps, so airplane mode cannot change the bytes. The production app remains on-device by
default.

**C-EXPORT-6 (privacy copy) — PASS.** The sheet states “Export is your choice. This card stays
on this iPhone until you share it.” and “No account, no server, no automatic upload. Choose
where the file goes in the next step.” (`Features/CardExportSheet.swift:29-33,64-69`). Both are
accurate for this implementation.

**C-EXPORT-7 (test output synthetic only) — PASS.** `ios/Harness/run.sh` exited 0 with
229/229 checks. The harness uses a temp database, synthetic values, and no PhotoKit, Vision,
SwiftUI, network, or real vault path. The DEBUG gate key set is unchanged by C2: 19
unconditional keys plus optional `backupExcluded`, 20 when present
(`App/RootView.swift:148-170`); no C2 field was added and no card content is written to
`gate.json`.

## DEBUG `-card-preview` / `-export-preview` ruling

**ACCEPTABLE under C-UI-3; C-EXPORT-8 discharged at `5a2722b`.** The state, modifier, and
function are entirely inside `#if DEBUG` (`App/RootView.swift:6-10,33-41,44-84`), require an
explicit launch argument, use synthetic card text, perform no network access, and do not mutate
Photos. The route does create a persistent synthetic card in the DEBUG vault, which is
acceptable for evidence builds and must never exist in Release.

The original gap was selection: if a card already existed for the first asset, the route opened
that card (`App/RootView.swift:66-69` at `0e4b68d`), so a captured evidence screenshot could
contain a user card. At `5a2722b` the route reuses only a card whose title is exactly
`Synthetic export card`, and otherwise creates its own (`App/RootView.swift:68-71`). It no
longer opens an arbitrary user card. A theoretical collision remains only for a DEBUG-vault card
deliberately titled with that exact marker; accepted because the route is DEBUG-only,
argument-gated, and absent from Release.

## C1 conditions at `e05b2f0` / current tip

The C2 diff does not touch the C1 condition files, so current code equals `e05b2f0` for them.

- **C-UI-9 — PASS.** `AssetDetailView` no longer renders `asset.error`; the failure card shows
  fixed copy (“This screenshot couldn't be indexed. Retry to try again.”) and Retry
  (`Features/AssetDetailView.swift:119-136`; removal confirmed in `98b91f8..e05b2f0`).
- **C-UI-8 — PASS, discharged.** Share/export now exists, so “Stays on this iPhone until you
  share it.” and “Cards stay on this iPhone until you export them.” are truthful
  (`Features/CardScreenView.swift:178`; `Features/CaptureSheet.swift:84`). Per-category
  correction scope is also stated before the choice and in the saved note
  (`Features/SourceAppBadge.swift:103-116,142-150,194-218`), and the card prose no longer
  implies a per-app scope (`Features/CardScreenView.swift:223-231`).
- **C-CARD-6 — PASS.** The `createCard` comment now states that the PhotoKit identifier lives
  only in the internal `asset_id` column and is never in UI, accessibility, logs, errors,
  `fields_json`, or export (`Data/VaultDatabase.swift:685-691`).
- **C-RESET-1 — PASS.** The reset call site remains inside `#if DEBUG` and requires
  `-reset-index` (`App/AppModel.swift:614-623`); the reset keeps card rows and their snapshots
  (`Data/VaultDatabase.swift:353-384`). No user-facing or Release reset path was added.

## Post-review delta — `34e6990` (Nova C2 copy rulings)

The delta `0e4b68d..34e6990` touches three files only: `Data/CardExport.swift`,
`Features/CardExportSheet.swift`, and `Harness/main.swift`. No data-layer, permission,
networking, gate-evidence, filename, file-protection, cleanup, or share-egress code changed.

- **Byte caption — PASS.** `CardExportDocument.byteCountText` returns `1 byte` or `N bytes`
  (`Data/CardExport.swift:86-90`) and the sheet consumes it (`Features/CardExportSheet.swift:
  152`). Display-only; the exported string and file bytes are unchanged.
- **Body structural escaping — PASS.** `escapedBody` now also escapes a uniform run of at least
  three `-`, `*`, or `_` (thematic break) and a line consisting only of `=`
  (setext underline), inserting the backslash before the first non-space character
  (`Data/CardExport.swift:329-351`). Paragraph breaks and ordinary inline text are preserved;
  list items remain as typed per Nova’s ruling. No raw value, identifier, or new field is added
  to the export.
- **Tests — PASS.** Local `ios/Harness/run.sh` at the merged rung: 233/233 checks, 0 failed,
  including four new synthetic pins for thematic/setext escaping, list-item pass-through, and
  byte pluralization. No raw values are printed by the harness.
- **Egress/static recheck — PASS.** The delta adds no `URLSession`, socket, pasteboard,
  analytics, or SDK reference; project settings, permissions, JSON schema ID, filename
  construction, and the DEBUG gate key set are unchanged.
- C-UI-9 and C-UI-8 remain keyed to `e05b2f0` as stated below; the delta does not modify those
  files.

**Verdict at `34e6990`: APPROVED WITH CONDITIONS. C-EXPORT-8 was the only mandatory condition
before further evidence capture; C-EXPORT-9 was documentation-only. Both are closed at
`5a2722b` below.**

## New conditions

- **C-EXPORT-8 — Restrict the DEBUG evidence route to the synthetic card.** In
  `App/RootView.swift:66-69`, do not open an arbitrary existing card. Prefer the card whose
  synthetic marker matches the fixture, or create/use a dedicated synthetic asset; otherwise
  return without presenting. Keep the entire route inside `#if DEBUG`, and add an archive
  check that the Release binary contains neither `-export-preview` nor the synthetic title.
  No production behavior change. **CLOSED at `5a2722b`; Release absence verified (0 route
  strings in an unsigned Release binary).**
- **C-EXPORT-9 — Narrowed to a documentation correction; block coverage satisfied at
  `34e6990`.** `escapedBody` now covers headings, quotes, code fences, uniform thematic breaks,
  and setext underlines (`Data/CardExport.swift:329-351`), with harness pins. List-item
  pass-through (`- item`, `1. item`) is accepted under Nova’s ruling: it preserves authored
  text and adds no PII or false structure. **CLOSED at `34e6990` as resolved by design; the
  documentation nit was fixed at `e945580`.** Spaced thematic breaks (`- - -`) are accepted as
  rendering-only.

## Condition closure — `5a2722b` / `e945580` / `f710a6c`

The `34e6990..5a2722b` delta changes one file (`App/RootView.swift`, +3/−1). It replaces the
arbitrary “first card for the first asset” selection with a reuse only when the card title is
exactly `Synthetic export card`; otherwise the route creates its own synthetic card
(`App/RootView.swift:68-71`). The function remains entirely inside `#if DEBUG`, still requires
the explicit `-card-preview`/`-export-preview` argument, still performs no PhotoKit mutation,
and still writes no export file before Share. The export allowlist, JSON schema ID, filename,
file protection, backup exclusion, cleanup, share-sheet egress, and gate evidence path are
untouched.

The `5a2722b..e945580` delta is comment-only: one file (`Data/CardExport.swift`, 3 lines
changed). The `inlineSpecials` comment now states that `.`, `-`, `+`, `!`, and `?` are not
escaped and that a leading `#` or `>` is neutralised (`Data/CardExport.swift:301-304`), matching
the code.

The `e945580..f710a6c` delta changes two files (`App/ScreenshotVaultApp.swift`,
`Features/CardExportSheet.swift`, +13/−6). `ScreenshotVaultApp.init()` calls the stale sweep once
per launch (`App/ScreenshotVaultApp.swift:7-11`), and `removeStaleFiles` now inspects the
temporary export directory directly and returns when it is absent instead of creating it
(`Features/CardExportSheet.swift:294-309`). The sweep still deletes only files whose names carry
the fixed export prefix; it cannot touch another sandbox file. This is cleanup-only and changes
no export content, allowlist, filename, protection, backup exclusion, share egress, permission,
or gate evidence.

Local `ios/Harness/run.sh` at the merged rung: **233/233 checks, 0 failed**. A static egress
scan again found no network, socket, pasteboard, analytics, or SDK reference. Iris reports
`iphoneos` typecheck with 0 errors; this office did not independently re-run that typecheck.
As the Release-absence check for C-EXPORT-8, an unsigned Release build at the merged rung
succeeded, and the app binary contained **0** occurrences of `-export-preview` and **0** of
`Synthetic export card`. Residual observations, both non-blocking and DEBUG/rendering-only: a
DEBUG-vault card deliberately titled with the exact synthetic marker would still be reused;
spaced thematic breaks remain unescaped.

**C-EXPORT-8 CLOSED. C-EXPORT-9 CLOSED. C-EXPORT-3 FULLY MET at `f710a6c`. C2 APPROVED at
`f710a6c`.**

## Observations (non-blocking)

- Stale sweep intentionally keys on the fixed filename prefix; a user-renamed copy outside the
  export directory is never touched, and no other sandbox file matches the prefix.
- JSON is emitted with sorted keys; key order is deterministic, and `withoutEscapingSlashes`
  has no privacy effect.
- The pre-existing `gate.json` DEBUG writer remains aggregate-only and is not reached by the
  export path.

— Sentinel
