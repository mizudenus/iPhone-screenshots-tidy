# Phase 3 scope review — multi-card export (X1) and local semantic search

Reviewer: Sentinel · Date: 2026-12-13 · Baseline spec: `docs/specs/phase3.md` at `6cc6571`
(merged main), with Phase 2 signed at `f710a6c` and the C2 ruling in
`reports/governance/phase2-scope-review-2026-12-13.md`.

**VERDICT: APPROVED WITH CONDITIONS.** Workstream A (X1) is approved with C-EXPORT-17…20.
Workstream B (semantic search) is approved in scope with C-SEM-6…10. Iris’s one-time
entity/usefulness re-derivation is **flagged for review before integration** under
C-REDERIVE-1…6. No production code was changed by this review; no simulator or device gate was
run.

**Amendment 2026-12-13:** C-REDERIVE-5a approved — a 512 MB write-only free-space floor for the
one-time re-derivation only; the 2 GB PhotoKit/scan floor and all other conditions are
unchanged.

## Evidence base

- `docs/specs/phase3.md:23-93` specifies X1; `:95-177` specifies semantic search; `:179-199`
  states non-goals and open questions.
- Existing C2 serializer is an explicit allowlist with no asset ID
  (`ios/ScreenshotVault/Data/CardExport.swift:31-68`), in-memory documents, one protected temp
  file, and share-sheet-only egress. X1 must reuse this serializer, not a parallel formatter.
- Current vault storage is the app-support SQLite database, with its directory marked
  backup-excluded (`ios/ScreenshotVault/Data/VaultDatabase.swift:28-39,64-70`). Entity values
  live in `asset_entity` with an asset cascade (`:1231-1241`); usefulness is stored as score +
  closed reason on `asset` (`:1314-1316`). No semantic-search, embedding, or vector code exists
  in the app or harness today (repository grep, aggregate).
- Echo’s calibration memo `benchmarks/usefulness/CALIBRATION-2026-12-13.md` is aggregate-only:
  a local pattern scan found 321 lines, 0 email-shaped matches, 0 absolute-path matches, 0 URLs,
  and 0 runs of seven or more digits. No PII was found in that memo by those checks.
- This review intentionally contains no entity values, card text, filenames, OCR text, or
  identifiers.

## 1. Multi-card export (X1) — APPROVED WITH CONDITIONS

### Answer to question (1): does one user-initiated share action carrying N URLs satisfy “no transfer the user did not explicitly start”?

**Yes, with the conditions below.** One `UIActivityViewController` presentation carrying N local
file URLs is still one user-initiated action: the user explicitly selects each card, sees the
file count and total size, taps **Share…**, and then chooses the destination in the OS sheet.
Nothing is transferred before that tap; the app does not upload, preselect, remember, or infer a
destination, and does not use a network API. N files do not create N actions or an implicit
export-all. The rule is satisfied only while all of the following remain true:

- Selection is explicit, capped at 50, with no Select All, Export All, background, or timed
  export (`docs/specs/phase3.md:29-31,68-69`).
- Every file is built in memory and written to protected sandbox temp storage only after the
  Share tap; a preparation failure opens no share sheet (`:53-61,74-75`).
- The OS share sheet is the only egress. No zip/archive, folder bundle, pasteboard writer,
  analytics, network call, or third-party SDK (`:37-43,181-185`).
- The user sees the count and format before tapping, and no success/delivery claim is made
  after dismissal (`:58-60,77-79`).
- Airplane mode produces identical files and no network error state (`:92-93`).

C-EXPORT-10…16 are accepted as written. The additions below close the remaining ambiguity.

### Additional conditions

- **C-EXPORT-17 — Preflight, cap, and serializer reuse.** Before any file is built, the review
  sheet must show the exact selected count, format, and total byte size, and the action must be
  labelled with the count (e.g. “Share N files…”). Enforce 1–50 at selection and again before
  preparation; reject >50 without writing. Snapshot the selection before building; if selection
  changes, discard the batch and rebuild. Reuse the reviewed `CardExport` serializer and
  §10.1/§10.2 allowlists exactly; no new keys, manifest, index, or preview file.
- **C-EXPORT-18 — Batch temp set integrity and content-free names.** Prepare exactly N documents
  and write exactly N files, one per selected card. Names follow
  `screenshot-vault-card-YYYY-MM-DD-NN.<ext>` with fixed-width `NN` assigned in the snapshotted
  selection order; no title, card kind, app label, UUID, asset ID, PhotoKit identifier, or path
  segment. Single-card naming stays unchanged. No zip, folder bundle, or mixed format. Use one
  dedicated temp location under the existing export directory; no per-card directories and no
  additional user-visible artifacts.
- **C-EXPORT-19 — Batch lifecycle and egress.** Apply `FileProtectionType.complete` (or
  stronger) and backup exclusion to every prepared file and its directory. On success, cancel,
  error, or launch, delete the whole batch; the launch sweep must handle partial batches and
  delete only fixed-prefix files inside the export temp directory. Present exactly one share
  sheet with N URLs. Do not preselect, remember, or infer a destination; do not add a
  pasteboard/network/analytics path; do not claim delivery or “saved.” Failure copy is fixed and
  count-only: “Couldn’t prepare N files. Nothing was shared.”
- **C-EXPORT-20 — Batch evidence.** Evidence may contain the batch count, content-free
  filenames, parsed key names, byte sizes, and redaction booleans. It must not contain card
  titles, bodies, field values, OCR text, entity values, asset/card identifiers, file URLs or
  paths, destination names, or share-activity names. No per-card content rows in reports or
  `gate.json`; aggregate counts only. Selection and export history are not persisted.

## 2. Optional local semantic search — APPROVED WITH CONDITIONS

### Answer to question (2): must we runtime-verify that loading an OS `NLEmbedding` model performs no network access, and is that a network surface requiring review?

**Yes, both.** `NLEmbedding`/`NLContextualEmbedding` are OS frameworks, but model loading and
language-asset availability are outside the app’s source. Until proven offline, treat the load
path as a network-capable surface and review it like one.

- **Static gate:** use only OS-shipped model APIs. No `NLModel(contentsOf:)`, remote model URL,
  downloaded weights, third-party embedding SDK, `URLSession`, socket, or custom download code.
  No new entitlement, background mode, or permission.
- **Runtime gate:** on a device, load the model and embed synthetic strings with networking
  disabled, and capture a network trace (e.g. Instruments) showing no non-local connection.
  Assert the same vectors/results offline as online and no network-error/timeout state. If the
  model is unavailable offline but available online, that is a network dependency: **block** that
  language/model path rather than shipping it.
- **Language gate:** verify per-language availability on iOS 18 without assuming zh-Hans/ja-JP.
  Unsupported languages show no semantic section and must never fall back to an English model.
  If the OS would fetch a language asset on demand, disable that language or choose a local
  model; do not allow silent download.

### Answer to question (3): must vectors inherit vault file protection and backup exclusion, and is Float16/Int8 quantization acceptable?

**Yes to inheritance; quantization is acceptable under conditions.** Vectors are derived from
OCR text and remain sensitive derived data.

- Store vectors in the existing vault database, which is inside the backup-excluded directory
  (`VaultDatabase.swift:28-39`), or in a separate local file with at least
  `FileProtectionType.complete` and backup exclusion. Never `UserDefaults`, an unprotected
  cache, a log, a report, or `gate.json`. If a separate file is used, WAL/SHM/journal siblings
  need the same treatment.
- Cascade-delete vectors with the asset; delete the entire vector index when the toggle is
  turned off; re-embed on OCR rewrite or model change; leave no orphan rows and no separate
  history.
- Float16 is the default. Int8 is acceptable only if Echo’s recall/latency evaluation still
  passes, no raw OCR text can be reconstructed from the stored vectors, and the model identifier,
  dimension, quantization, and version are recorded so the index can be rebuilt. Quantization
  does not reduce the confidentiality rules: vectors, query embeddings, and model inputs are
  never exported, logged, or included in evidence. Enforce the ≤20 MB budget including metadata.

### Additional conditions

- **C-SEM-1…5 accepted as written** (`docs/specs/phase3.md:152-162`): OS model only; no egress
  or evidence; vault parity and cascade; ranking only; honest unsupported-language fallback.
- **C-SEM-6 — Network-surface proof before integration.** Implement only after the static and
  runtime offline checks above pass. Record model identifier, per-language availability,
  dimension, and offline result equality in aggregate evidence. No model/download code in the
  app; no new permission, entitlement, or background mode. If the host cannot produce a
  network trace, mark the check NOT INSPECTABLE and do not ship semantic search.
- **C-SEM-7 — Vector storage parity and lifecycle.** Same protection/backup exclusion as the
  vault; no separate unprotected index; cascade with asset; toggle-off deletes; re-embed on OCR
  rewrite/model change; no orphan rows; no vector export, UI display, accessibility announcement,
  log, or gate field. The vault code currently sets backup exclusion but does not set an explicit
  per-file protection attribute (`VaultDatabase.swift:28-39`); the implementation must record the
  vault’s actual protection class and must not store vectors at a weaker class. A separate vector
  file uses `.complete` or stronger and the same backup exclusion, including WAL/SHM siblings.
- **C-SEM-8 — Query and vector confidentiality.** Query text and query embeddings are transient
  in memory; no search history, no query logging, no vector values in diagnostics. Evidence is
  limited to counts, dimension, storage size, latency, and availability booleans.
- **C-SEM-9 — Quantization acceptance.** Float16 default; Int8 only with passing retrieval
  evaluation, no text reconstruction, recorded model/quantization version, and the same
  confidentiality/lifecycle rules. The 20 MB budget is a hard ceiling, not a target to exceed.
- **C-SEM-10 — Ranking and scope guard.** Exact FTS order/content stay unchanged; semantic-only
  results are appended in a separate capped section and never displace or hide exact hits.
  Semantic scores never feed usefulness, source-app labels, review decisions, deletion, capture,
  or any triage. No image/pixel embedding, CLIP, visual search, or OCR re-run.
- Opt-in remains default off; no vector build before explicit consent; toggle off restores
  Phase 2 behavior exactly.

## 3. On-device entity/usefulness re-derivation — REVIEW REQUIRED BEFORE INTEGRATION

**Flag: yes, review the pass before it is integrated.** Rewriting stored entity rows and
usefulness scores touches derived PII and review ordering even though it adds no permission,
network API, or evidence field. The following are pre-conditions; submit the diff plus
aggregate evidence for review.

- **C-REDERIVE-1 — Local-only, stored data only.** Read stored OCR lines and derived rows; do
  not read Photos or images, do not re-run Vision/OCR, and use no network, permission,
  entitlement, background mode, or new framework. No export/share path.
- **C-REDERIVE-2 — Scope containment.** Rewrite only `asset_entity` and the usefulness
  score/reason fields. Preserve OCR text, FTS rows, asset identity, cards, review decisions,
  source overrides, and per-app source rules. No deletion, no PhotoKit mutation, no card change.
- **C-REDERIVE-3 — Transactional and idempotent.** Use one transaction per asset (or a bounded
  batch) with rollback on failure; replace entities atomically; never duplicate rows. Record a
  rules/schema version in `meta` and make the pass safe to resume or re-run. Do not mix old and
  new rules within one asset.
- **C-REDERIVE-4 — No new PII surfaces.** No entity values, OCR snippets, filenames, asset IDs,
  or per-asset rows in logs, reports, `gate.json`, errors, or debug output. Evidence is aggregate
  counts only: assets considered, entity rows rewritten, scores updated, failures. No database
  copy is retained in reports.
- **C-REDERIVE-5 — Safe execution.** Run off the main actor with progress/counts, check free
  space first, avoid concurrent scan/search mutation, and preserve a resumable state if
  interrupted. Do not block FTS or capture while the pass runs.
- **C-REDERIVE-6 — Change control.** Any new table, column, file, framework, permission, or
  evidence field returns to Sentinel for review before integration. The one-time pass must not
  become a recurring automatic rewrite without a version/justification.

### Amendment 2026-12-13 — C-REDERIVE-5a (write-only free-space floor)

C-REDERIVE-5's "check free space first" is amended for this one-time pass only. The
re-derivation pauses while free space on the vault volume is below **512 MB**, read in bytes
from the same `volumeAvailableCapacityForImportantUsage` source as `freeDiskGB` (not the
whole-GB integer), and re-checked before every batch. The 2 GB floor in
`AppModel.minimumFreeDiskGB` is unchanged and continues to govern PhotoKit fetches, scanning,
and every image-original read; the lower floor may never justify a fetch or an index run.

Reason (aggregate): the pass writes only bounded `UPDATE`/entity-row rewrites (at most 50 assets
per `BEGIN IMMEDIATE`, no new files, no images, WAL growth of a few MB). A device reporting 1 GB
paused before its first batch, so the one-time pass never completed. A write failure is
non-destructive: the batch rolls back, the run counts it, and the cursor/retry state resumes.

Conditions:

- Pause and resume, never abort or lower the floor further; write no done marker or cursor while
  paused.
- Keep the scan/search pause and all other C-REDERIVE-5 behavior unchanged.
- No new gate key, permission, entitlement, table, column, file, framework, or evidence field;
  one pass-specific constant/predicate is within C-REDERIVE-6.
- The DEBUG `-disk-free-gb` override may serve UI/sim tests only, never device completion
  evidence. `0` must pause; `1` (1 GB) is above this floor and may run.
- On `SQLITE_FULL` or another write error: roll back the batch, count it, keep resumable state;
  no deletion, cache purge, or threshold change.
- Post-change device evidence must show the done marker, 0 NULL scores, aggregate entity rates,
  the unchanged 20-key gate, `backupExcluded` true, and no p95 regression. A kill/relaunch
  resume check is required when achievable; otherwise record NOT INSPECTABLE with the reason.

This amendment does not relax C-REDERIVE-1…4 or C-REDERIVE-6.

**Gate-wrapper note (aggregate, no app change):** a wrapper that asserts
`indexed + failed >= COUNT` must not supply a COUNT larger than the app's reported total. The
20-key app gate is authoritative; a COUNT above the library size is a wrapper configuration
error, not an app failure. Archive both runs and label the mismatched one.

## 4. Summary and next owner

- **X1:** approved with C-EXPORT-17…20; the one-share/N-URL model satisfies the explicit-transfer
  rule while the listed preflight, naming, lifecycle, and evidence conditions hold.
- **Semantic search:** approved in scope with C-SEM-6…10; no implementation until the OS model’s
  offline behavior is proven and vector storage parity is testable.
- **Entity/usefulness re-derivation:** not approved for integration yet; review required under
  C-REDERIVE-1…6.
- No PII, entity values, card content, OCR text, filenames, or identifiers are included in this
  review.

**Next owner:** Atlas — route C-EXPORT-17…20 to Nova/Iris, C-SEM-6…10 to Echo/Iris, and the
re-derivation diff to Sentinel before merge.

— Sentinel
