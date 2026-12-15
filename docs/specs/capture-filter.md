# Capture and review UX — Phase 2 specification

Owner: Nova · Status: draft for Iris (implementation) and Vera (acceptance) · Date: 2026-12-13
Scope: capture cards, the review/triage queue, the source-app badge, and user-initiated card
export. Deletion and cleanup are Phase 4 and are specified elsewhere; nothing in this
document may offer them.

## 1. Purpose

Phase 1 proved retrieval: find a screenshot by the text inside it. Phase 2 must prove the
second half of the product promise: turn a useful screenshot into editable content the user
wants to keep, explain why a screenshot looks useful, and let the user decide what leaves the
device. The capture card is the durable artifact. The screenshot remains the source.

Three claims this phase must make visibly true:

1. Every triage decision has a one-line, plain-language reason the user can read.
2. Every captured card is editable, and corrections to a source-app guess stick.
3. Export happens only when the user opens the share sheet, and the app stays on-device.

## 2. Non-goals and phase boundaries

- **No deletion of any screenshot.** No trash affordance, no swipe-to-delete, no
  "clean up", no PhotoKit change request. The review queue's third action is a **label**, and
  the UI must say so. Deletion is Phase 4 and requires a text review first.
- **No automatic action.** Usefulness changes sort order and default grouping only. The app
  never moves, archives, captures, or deletes a screenshot on its own.
- **No full-image copies.** Cards may reference an existing small thumbnail; the original
  stays in Photos.
- **No uploads, accounts, analytics, or telemetry.** Export is a local file plus the system
  share sheet the user chooses to open.
- **No new permissions.** Cards are written to the existing local vault. Export uses the
  share sheet; no photo-library write access is added.
- **No card search in Phase 2.** Search continues to cover OCR text only. Cards become
  searchable when organizing lands (Phase 3); see §16.
- **No multi-card export, tags, collections, or card categories.** Those are Phase 3.
- **No source-app classifier in Phase 2.** Phase 2 ships deterministic usefulness rules and
  the keyword-only source-app heuristic; the UI contract for the badge and correction flow is
  fixed here. Any Core ML classifier is deferred and out of scope; introducing one requires a
  separate Sentinel privacy review first.

## 3. Grounding — what exists today

Read from `ios/ScreenshotVault` at base `6ae01c0` (source inspection, not a runtime claim):

- Three tabs, tags `0` Library, `1` Search, `2` Scan (`App/RootView.swift`). The DEBUG
  `-initial-tab` and `-gate` paths depend on these tags.
- Asset detail (`Features/AssetDetailView.swift`) = preview card, metadata, failure card,
  OCR text card with per-line confidence. Its navigation title is currently a filename.
- Data model (`Data/Models.swift`, `Data/VaultDatabase.swift`) has `asset`, `ocr_line`,
  `search_fts`, `search_trigram` only. No card table, no triage decision, no usefulness or
  source-app fields.
- No share, export, or file-writing code exists. No card UI exists.
- The library already renders small thumbnails from the local store; that store is the only
  image source a card may reference.

DEV_PLAN already sketches `card` and `asset.usefulness` / `usefulness_reason` /
`source_app` / `source_app_confidence` (§9) and the keep / review / discard triage (§7.1).
This spec fixes the user-facing contract for those columns; Iris owns schema details.

## 4. Screen map

Phase 2 adds four surfaces. Each has one navigation level; there are no modal chains.

| # | Surface | Entry | Primary content |
|---|---|---|---|
| C0 | Asset detail + capture entry | Library / Search / Review row | Existing detail, plus cards section and Capture |
| C1 | Capture sheet | C0 Capture, R1 Capture | Kind picker, prefilled editable card, Save |
| C2 | Card screen | C0 cards section, C1 save banner | Editable card, source reference, Share |
| R0 | Review queue | New Review tab | Segmented list of scored screenshots with reasons |
| R1 | Review item | R0 row | Screenshot context, Full reason, Keep / Review / Not useful, Undo |
| X0 | Export sheet | C2 Share | Format picker, preview, system share sheet |

R0 gets a fourth tab, **Review**, placed third (Library, Search, Review, Scan) with tag `3`.
Scan keeps tag `2`, so the DEBUG tab-selection contract does not shift. Four tabs fit the
iPhone tab bar; no "More" tab is needed.

**Amendment (2026-12-15, product-owner direction; Atlas recorded it while Nova is dormant):**
the shell is three tabs — Library (0) · Review (1) · Cards (2). Search lives in Library;
Scan is a sheet from the Library status pill; Capture is offered on the detail screen
(toolbar and section both labeled **Save as card**) and the **Open Scan** action opens the
Scan sheet. The three-tab tags (0/1/2) supersede the Phase 2 tab numbering above for the
current build. Capture/card model and X0 export behavior are unchanged.

## 5. Capture card model

A card is a small, typed, editable record derived from one screenshot. Card text is a
snapshot taken at capture time: re-indexing the screenshot later never rewrites a saved card.

### 5.1 Types and fields

Phase 2 ships five kinds. The `kind` column stores these literals; the DEV_PLAN list gains
`note` and `quote` and defers `email`, `phone`, `code`, `qr`, `image`.

| Kind (UI label) | Required | Optional | Suggested when |
|---|---|---|---|
| **Note** (`note`) | Body | Title | Default when nothing else matches |
| **Quote** (`quote`) | Quote text | Attribution, Note | Quoted sentence or attributed line detected |
| **Link** (`link`) | URL | Title, Note | URL entity detected |
| **Receipt or order** (`receipt`) | At least one of Merchant, Total, Order/tracking number | Date, Note | Amount, merchant, or tracking entity detected |
| **Translation** (`translation`) | Source text, Translation | Source language, Target language | Two languages or a prompt/answer pair detected |

Shared fields on every card:

- `id` (UUID), `kind`, `body`, `fields` (typed key-value), `createdAt`, `updatedAt`.
- `source`: source asset id (internal, never exported or displayed), source date (screenshot
  creation date, shown to the day), optional thumbnail reference reusing the existing
  thumbnail store.
- `state`: **saved** (Phase 2 default). `archived` is reserved for Phase 3 and is never set
  by Phase 2 UI. "Draft" exists only inside the unsaved editor, not in storage.
- Source-app attribution is read from the asset's badge at the moment of capture and copied
  into the card as a label with its confidence and corrected status. Later reclassification
  of the asset does not silently change saved cards; the card screen may show
  **Update source app** when the asset's current label differs (§8).

### 5.2 Editability rules

- Every field is editable at any time from C2, including after save. Body uses a plain
  multiline text editor; fields use single-line text fields (no rich text, no images).
- On save, trim leading/trailing whitespace, collapse runs of blank lines to one, and keep
  the user's line breaks inside the body.
- Empty optional fields are not stored and are not exported. Empty required fields block
  save (§9.4).
- Editing updates `updatedAt`; `createdAt` and `source` never change.
- Cards can be deleted from C2 only, behind a confirmation that says
  **Delete this card? The screenshot stays in Photos.** Deleting a card never touches an
  asset. This is the only delete affordance in Phase 2 and it is labeled as a card action.

### 5.3 What is not a card

- No OCR mirror: a card is not a dump of every line. Prefill selects useful lines (§9.2) and
  the user edits down. The full OCR remains on the asset detail.
- No coordinates, confidence numbers, filenames, or local identifiers inside the card or in
  any export.

## 6. Review queue (R0/R1)

### 6.1 Header and segments

- Navigation title: **Review**.
- Header line: **Sorted by how useful it looks. Nothing is deleted or moved automatically.**
- Segmented control: **Needs review** (default) / **All screenshots**. "Needs review" means
  no user decision has been made yet; it is not the same as the middle band.
- Count caption under the header: **N to review · M total** (counts only).

### 6.2 Row anatomy

Thumbnail (56×78 pt), then a vertical stack: line 1 = date (`3 Dec 2026`) plus source-app
badge when present; line 2 = the one-line reason; trailing = band label with a dot
(**Likely useful**, **Needs a look**, **Not useful**). The band label is text, never color
alone. Tapping the row opens R1; there are no swipe actions.

### 6.3 Decisions

R1 shows the screenshot thumbnail, the asset's OCR preview (existing text card), and a
three-way control. Internal values are `keep`, `review`, `discard`; user-facing labels are
fixed:

| Action | Value | Copy shown after tapping |
|---|---|---|
| **Keep** | `keep` | Kept |
| **Review** | `review` | To review |
| **Not useful** | `discard` | Marked not useful |

Rules:

- The word "Delete" and the word "Discard" never appear in this UI. `discard` is an internal
  value only; the visible label is **Not useful** with sub-copy **Only a label. Nothing is
  deleted.**
- A decision is reversible: the control keeps the current selection highlighted, and every
  change shows a 5-second toast **Kept · Undo** / **To review · Undo** /
  **Marked not useful · Undo**. Undo restores the previous value. After the toast expires the
  change persists across relaunch.
- After a decision in the "Needs review" segment, the row animates out. In the "All
  screenshots" segment it stays in place with its label updated.
- Each decision change may also offer a primary **Capture card** button, which opens C1 with
  this asset. Capture never changes the decision implicitly.
- Reviewing is always re-openable; there is no lock and no "confirmed" state.

### 6.4 Batch actions

- **Select** enters multi-select with 44 pt checkmarks; the bottom bar shows **Keep**,
  **Review**, **Not useful**, and **Cancel**.
- Tapping a batch action shows an inline confirmation: **Mark 12 as not useful? This only
  changes their label. Nothing is deleted.** Confirm label repeats the count. Same pattern
  for Keep and Review.
- One undo toast covers the whole batch: **12 marked not useful · Undo**.
- Batch actions never open a capture sheet; capture stays per-screenshot in Phase 2.
- Selection clears on tab change, segment change, or after a decision.

### 6.5 Sorting and grouping

- **Suggested** (default, both segments): band descending (`likely useful` → `needs a look`
  → `not useful`), then usefulness score descending, then creation date descending.
- A secondary sort control offers **Newest** and **Oldest** by screenshot date. No filter by
  source app, tag, or date range in Phase 2 (Phase 3).
- Ordering never changes data. There is no "auto-keep" and no bulk-apply button.

### 6.6 States

| State | When | Content |
|---|---|---|
| R0-empty-queue | Every indexed screenshot has a decision | **Nothing to review.** Body: **Decisions are saved on this iPhone. You can revisit any screenshot under All screenshots.** Action: **Show all screenshots** |
| R0-nothing-scored | Indexed assets exist but triage has not run | **Working out what's useful — on this iPhone.** Progress with counts only; no skeleton grid; rows appear as they are scored |
| R0-no-screenshots | No indexed assets | **No screenshots to review yet.** Body: **Scan screenshots first; usefulness is scored after indexing.** Action: **Open Scan** (switches tab) |
| R0-loading | Scoring first run | Inline `ProgressView` + **Scoring N of M** |
| R0-failed | Triage read/write error | **Review is unavailable.** Body: **The on-device vault couldn't be read. Your screenshots and decisions are unchanged.** Action: **Try Again**. No error string, no filename |
| R1-loading | Opening one item | Thumbnail placeholder + existing preview spinner; controls disabled |
| R1-failed | Single item read error | **Couldn't open this screenshot.** Action: **Try Again**, **Back** |

R0 always ends with the footer **Nothing here deletes a screenshot by itself. Cleanup lets you
choose, with review first.** plus **Usefulness is scored on this iPhone. Nothing is uploaded.**

## 7. Usefulness triage presentation

- Bands are labels only: **Likely useful**, **Needs a look**, **Not useful**. Echo's rules
  v1 own the cut points (currently likely ≥ 0.75, not useful ≤ 0.35, needs a look between);
  the UI renders the scorer's verdict verbatim and must not re-threshold. Numeric examples
  here are illustrative. Echo owns the rule set and thresholds; this spec fixes the three
  labels and their order.
- **No numeric score is shown to users** in Phase 2. A percentage implies precision the
  rules do not have and invites "why 63%". The band plus reason is the explanation.
- **Why line**: one sentence, ≤ 72 characters, sentence case, trailing period, from a fixed
  catalogue so QA can assert copy. Suggested catalogue (final strings agreed with Echo):
  - **Has a link you can open later.**
  - **Contains an order or tracking number.**
  - **Looks like a receipt with an amount.**
  - **Dense text that may be worth keeping.**
  - **Language-study content.**
  - **Short text; a person should decide.**
  - **Mostly empty screen.**
  - **Duplicate of another screenshot.**
  - **One-time code that may have expired.**
  - **No readable text.**
  - **Not scored yet.**
- R1 includes a **Why this?** disclosure: expands to **Scored with rules on this iPhone.**
  followed by the reasons in plain language, and **Your choices override the score.** It
  never shows rule weights, filenames, OCR paths, or a model name.
- The score's only effect is ordering and the default segment. It cannot delete, archive,
  capture, or hide content.
- Source-app confidence, usefulness, and user decisions are three separate things. A
  corrected source app does not change the usefulness band, and a user decision does not
  change the score. The UI shows them in different places.

## 8. Source-app badge and correction

Reuses the Phase 1 chip slot and the rules in `docs/specs/search-ux.md` §9, extended for
cards and the review queue.

- ≥ 0.80: **Likely {App}**, neutral tint. 0.50–0.79: **Maybe {App}**, dashed border,
  secondary tint. < 0.50: no chip, and the row keeps its layout height.
- A corrected value displays as a plain label **{App}** with a small person-check symbol and
  is announced as **Source app: {App}, set by you.** It carries no "Likely/Maybe" because it
  is no longer a guess, and no other copy implies verification.
- Tapping any badge opens the correction sheet: title **Source app**, body **This guess was
  made on this iPhone. You can change it.** Actions:
  - **Yes, that's right** (confirms the guess; stores it as a user-confirmed label)
  - **Choose app…** (short curated on-device list plus **Other…**; free text allowed. The
    app never enumerates installed apps)
  - **Use the guess** (only on a corrected value; reverts to the automatic label)
  - **Not now**
- Corrections are stored per heuristic category, not per screenshot, and the sheet says so
  with the actions, not only after saving: **Your choice applies to all {Category}
  screenshots, not just this one.** {Category} uses the display names Duolingo, Receipts,
  Messages, Settings, Articles — never internal keys and never the chosen app name. Corrected
  cards keep the label they were captured with until the user taps **Update source app** on
  C2.
- No app-name list leaves the device; no classifier output is logged.
- VoiceOver: "Source app guess: {App}, likely. Double-tap to change." / corrected: "Source
  app: {App}, set by you. Double-tap to change."

## 9. Capture flow

### 9.1 Entry points

1. **C0 toolbar**: trailing **Capture** button, `note.text.badge.plus`, identifier
   `detail.captureButton`, enabled once a thumbnail is available (indexed or not).
2. **C0 cards section** (below the OCR card): when cards exist, section header **Captured
   cards** with a **New card** button.
3. **R1**: **Capture card** button, primary, opens C1 for that asset.

Search results stay read-only: no capture button on Search rows or detail reached from Search
in Phase 2 (matches the Search spec's read-only boundary).

### 9.2 Capture sheet (C1)

- Presented as a sheet (medium/large detents), title **New card**, **Cancel** leading,
  **Save** trailing.
- Kind picker: five capsule chips in the order Note, Quote, Link, Receipt or order,
  Translation. Default = the suggested kind from the stored OCR text (deterministic
  keywords); stored entities inform field chips and never force a kind by themselves. The
  suggestion is never silent: a caption reads **Suggested from this screenshot. You can
  change it.**
  Switching kind preserves text already typed into fields that exist in both kinds (body,
  title, note) and if a required value would be lost, a one-line confirmation appears.
- Body: text editor prefilled from OCR lines the engine marks as content (default: lines
  with confidence ≥ 0.5, joined in reading order, capped at 2,000 characters). Caption:
  **Editable. The screenshot stays in Photos.**
- Fields: required and optional fields for the chosen kind, empty unless extracted with
  confidence. Extraction never invents a value; a low-confidence value is offered as a
  suggestion chip the user taps to accept.
- Source strip: small thumbnail + **From screenshot · 3 Dec 2026**. No filename.
- Footnote: **Cards stay on this iPhone until you export them.**
- Keyboard: body focused on open; Save remains reachable above the keyboard.
- If the asset is not indexed: body is empty, a note reads **No text was read from this
  screenshot. You can type the card yourself.**, and capture still works.

### 9.3 Save and confirmation

- Save inserts the card and dismisses the sheet. On C0 the card appears in **Captured
  cards** and a banner reads **Card saved. The screenshot is still in Photos.** with a
  **View card** action and a 5-second dismissal. No undo of a save; editing or deleting the
  card is the correction path.
- Haptics: success notification only; respect Reduce Motion for the insert animation.

### 9.4 Validation and failure

- Required fields empty: inline error under the field (**Add a URL to save this link.**,
  **Add some text to save this note.**) and Save disabled. Announced once via VoiceOver.
- URL with no scheme: **https://** is prepended; anything not http/https is rejected with
  **Enter a web address beginning with https://.**
- Save write failure: sheet stays open, banner **Couldn't save this card. Nothing was lost.**
  with **Try Again**. No card is partially written; no asset state changes.
- Disk-space guard (Iris's low-disk preflight): if free space is below the guard, Save is
  disabled with **Storage is nearly full. Free space to save cards.**

### 9.5 C2 — Card screen

- Title: card title or kind label; edit is inline (no separate edit mode).
- Sections: fields, body, source strip (thumbnail, date, source-app label), timestamps
  (**Created** / **Updated**, abbreviated date), footer **Stays on this iPhone until you
  share it.**
- Toolbar: **Share** (`square.and.arrow.up`, identifier `card.share`); a menu holds
  **Update source app** (when the asset label differs) and **Delete card** (§5.2).
- No link to Photos and no "delete original" control. If a user needs the original, they open
  it from the Library.

## 10. Export (X0)

Export is a user action on one card. The app writes a real file to a temporary directory and
hands exactly one file to `UIActivityViewController`/`ShareLink`; the user picks the
destination (Files, AirDrop, another app). The app never uploads, never selects a
destination, and never exports in the background.

- Entry: C2 **Share** → export sheet. Two format rows, **Markdown** (default) and **JSON**,
  each with a three-line preview and byte-size caption. Filename:
  `screenshot-vault-card-YYYY-MM-DD.md` / `.json` (date of export; no card text in the name).
- Primary action **Share…** opens the system share sheet with the chosen file only.
- Copy above the rows: **Export is your choice. This card stays on this iPhone until you
  share it.**
- Footer: **No account, no server, no automatic upload. Choose where the file goes in the
  next step.**
- Failure: **Couldn't prepare the file.** + **Try Again**; no share sheet opens.
- Empty card cannot be shared: Share disabled with **Add something to the card first.**
- Multi-card export is Phase 3; the UI must not promise "export all".

### 10.1 Markdown contents

```markdown
# {title or kind label}

- Captured from a screenshot on 3 Dec 2026
- Source app: {App} (likely | maybe | set by you)   ← omitted when no guess
- Kind: {kind label}
- Created: 2026-12-03  ·  Updated: 2026-12-13

{body}

## Fields
- **Merchant:** {value}
- **Total:** {value}

---
Captured with Screenshot Vault on this iPhone. Exported by you on 13 Dec 2026.
```

Rules: omit empty fields and the source-app line when absent; keep the user's paragraph
breaks; escape Markdown-significant characters in values but never in the body's plain
paragraphs beyond what breaks rendering; UTF-8.

### 10.2 JSON contents

```json
{
  "schema": "screenshot-vault.card/v1",
  "kind": "receipt",
  "title": "Order confirmation",
  "body": "…",
  "fields": { "merchant": "…", "total": "…", "currency": "…", "tracking": "…" },
  "source": {
    "capturedFrom": "screenshot",
    "capturedDate": "2026-12-03",
    "sourceApp": { "label": "Example", "confidence": "likely", "corrected": false }
  },
  "createdAt": "2026-12-03T18:20:00Z",
  "updatedAt": "2026-12-13T09:02:00Z",
  "exportedAt": "2026-12-13T09:05:00Z"
}
```

Rules: stable keys per kind; `fields` contains only non-empty values; `confidence` ∈
`likely | maybe | none`, with `corrected: true` when the user set the label; timestamps ISO
8601 UTC; source date to day precision. Never include asset ids, PhotoKit local identifiers,
filenames, file paths, OCR line ids, bounding boxes, or a score.

### 10.3 Privacy of export

- The share sheet is the only egress. Export works in airplane mode and produces identical
  files.
- The exported file is written with data protection and removed from the temporary directory
  after the share sheet closes; the app keeps no export history or log of destinations.

## 11. Wireframes — MODEL, not shipped

These are layout models, not app screenshots, and do not describe verified behavior. A
simulator screenshot from current `ios/` code is required before any of this counts as
implemented.

```
R0 Review                              [Select]
Sorted by how useful it looks. Nothing is deleted.
[ Needs review ]  [ All screenshots ]
┌──────┐  3 Dec 2026      Likely Example  ● Likely useful
│thumb │  Has a link you can open later.
└──────┘
┌──────┐  2 Dec 2026                        ● Needs a look
│thumb │  Short text; a person should decide.
└──────┘
┌──────┐  1 Dec 2026                          ● Not useful
│thumb │  Mostly empty screen.
└──────┘
Nothing here deletes a screenshot by itself.
Cleanup lets you choose, with review first.
     Library        Search        Review        Scan
```

```
C1 New card                    [Cancel]      [Save]
Kind:  (Note) (Quote) (Link) (Receipt) (Translation)
Suggested from this screenshot. You can change it.
┌──────────────────────────────────────────┐
│ editable text prefilled from OCR         │
│ …                                        │
└──────────────────────────────────────────┘
Editable. The screenshot stays in Photos.
URL  [ https://…                          ]
┌ thumb ┐  From screenshot · 3 Dec 2026
Cards stay on this iPhone until you export them.
```

## 12. Accessibility

Dynamic Type:

- All text uses semantic styles; no fixed sizes inside cards, rows, or fields.
- The candidate kind picker is a horizontal chip row at default sizes; at AX3 and above it
  becomes a vertical, fully labeled list so no chip is truncated.
- The three-way decision control becomes three stacked full-width buttons at AX3 and above;
  labels never truncate.
- The one-line reason wraps to two lines at default and up to three at AX5 without clipping
  the date or band; row height is intrinsic.
- The source strip and **Why this?** disclosure must remain reachable without horizontal
  scrolling; field values scroll within the sheet, not off-screen.
- Body/fields use a text editor that grows; the Save button is never covered by the keyboard
  (safe-area inset).

VoiceOver:

- R0 row is one element: "{date}. {reason} {Band}. {likely useful|needs a look|not useful}.
  {Source app guess: App, likely.} Double-tap to open."
- R1 decisions announce state, not just action: "Keep, selected, button."
- C1 kind chips: "Note, selected, button." The suggested-kind caption is read once after the
  title.
- C2 source strip: "Captured from a screenshot on 3 December 2026."
- After save, post an announcement **Card saved. The screenshot is still in Photos.**
- The band is always text; color is never the only signal.
- The `Why this?` disclosure announces as **Why this?, button, collapsed/expanded**.
- Export format rows read format, size, and the privacy line; the share sheet owns its own
  accessibility.
- Focus order R0: header → segments → rows → footer. C1: title → kind picker → body →
  fields → Save. C2: fields → body → source → Share.

Stable identifiers for QA:

| Identifier | Element |
|---|---|
| `detail.captureButton` | C0 toolbar Capture |
| `detail.cardsSection` | C0 Captured cards section |
| `detail.cardsEmpty` | C0 empty cards caption |
| `capture.sheet` | C1 container |
| `capture.kindPicker` | kind chip row/list |
| `capture.kind.<kind>` | each kind (`note`, `quote`, `link`, `receipt`, `translation`) |
| `capture.body` | body editor |
| `capture.field.<name>` | each field (e.g. `capture.field.url`) |
| `capture.save` / `capture.cancel` | actions |
| `capture.suggestedKind` | suggestion caption |
| `capture.state.error` | save/prefill error |
| `capture.saved.banner` | save confirmation banner |
| `card.screen` | C2 container |
| `card.body`, `card.field.<name>` | editable content |
| `card.sourceStrip` | source reference |
| `card.share` | Share entry |
| `card.delete` | Delete card (menu) |
| `card.delete.confirm` | confirmation dialog |
| `review.list` | R0 list |
| `review.segment.review` / `review.segment.all` | segments |
| `review.row` | each row |
| `review.row.reason` | the one-line reason |
| `review.row.band` | band label |
| `review.decision.<keep\|review\|discard>` | three-way control |
| `review.batch` / `review.batch.confirm` | batch bar and dialog |
| `review.state.empty` / `review.state.loading` / `review.state.error` | R0 states |
| `review.why` | Why this? disclosure |
| `review.undo` | undo toast action |
| `sourceapp.badge` | badge |
| `sourceapp.sheet` | correction sheet |
| `sourceapp.confirm` / `sourceapp.choose` / `sourceapp.useGuess` / `sourceapp.notNow` | actions |
| `export.sheet` | X0 container |
| `export.format.markdown` / `export.format.json` | format rows |
| `export.share` | Share… button |
| `export.privacyNote` | privacy copy |

## 13. Implementation deltas from today's code

Read from `ios/ScreenshotVault` at `6ae01c0`; Iris owns all of these.

1. **No card model.** Add a `card` table from DEV_PLAN §9 with the §5 fields; store `kind`
   strings from §5.1 and `fields_json`. No image blob; optional thumbnail reference only.
2. **No triage field.** Add a user decision (`keep|review|discard`, nullable) and the
   usefulness fields to `asset` (or a sibling table). Do not overload `AssetState`; deletion
   states belong to Phase 4.
3. **Detail title is a filename.** Replace with the kind/date form so no capture surface
   exposes filenames; keep the URL-free, log-free behavior.
4. **Three tabs only.** Add Review as the third tab with tag `3`; keep Scan tag `2` and the
   `-initial-tab`/`-gate` behavior (gate still selects Search tag `1`).
5. **No export code.** Add a local file writer plus ShareLink; no network APIs, no new
   entitlements.
6. **Thumbnails.** Reuse the existing thumbnail store for the card source strip; never copy
   the original image.
7. **No identifiers on detail.** Add the `detail.*`, `capture.*`, `card.*`, `review.*`,
   `sourceapp.*`, `export.*` identifiers above; do not expose filenames in labels.
8. **Reuse privacy copy** from Scan, not a new voice: one on-device sentence per surface.

## 14. Boundaries (must not regress)

1. **No screenshot deletion anywhere in capture, review, or export.** No PhotoKit change
   requests; Vera verifies zero deletion calls.
2. **No automatic triage action.** Score changes order only; no auto-capture, auto-archive,
   auto-hide.
3. **"Not useful" is a label.** No "Delete" or "Discard" strings in the visible review UI.
4. **Source-app guesses never assert.** Confidence word required unless the user corrected
   it; correction is always available and always wins.
5. **Cards are editable** after save; no read-only card state in Phase 2.
6. **Export is user-initiated, one file, one card, no destination preselected, no history.**
7. **No filenames, local identifiers, paths, or coordinates** in cards, exports, or
   accessibility labels.
8. **No uploads, analytics, accounts, or new permissions.**
9. **No promised Phase 3/4 feature** (tags, collections, multi-export, cleanup).

## 15. Acceptance criteria (QA-testable)

Run against a simulator library with the 23 known samples plus ordinary screenshots; report
aggregate counts only, no screenshot content.

- **CF-1 Entry points:** Capture is present on asset detail and on a review item; it is
  absent from the Search tab and from Search-originated detail; the button is disabled only
  before a thumbnail loads.
- **CF-2 Kinds:** Each of the five kinds can be created; the suggested kind follows the
  §9.2 deterministic signal (URL, receipt text, language mix, quote cue; stored entities not
  required); switching kind keeps typed shared text and never silently drops a
  required value (confirmation appears instead).
- **CF-3 Editability:** Body is prefilled from OCR, every field is editable before save, and
  a saved card reopens with all values editable; saving a change updates Updated and leaves
  Created unchanged.
- **CF-4 Validation:** Empty required fields block Save with the exact inline copy; a
  scheme-less URL gains `https://`; a non-http(s) value is rejected; no partial card row is
  written on failure.
- **CF-5 Save confirmation:** The banner with **Card saved. The screenshot is still in
  Photos.** appears with View card, and the card persists after relaunch and is visible in
  Captured cards.
- **CF-6 Source reference and confidence:** The card shows the screenshot date and
  thumbnail; no filename, local identifier, or path appears in C0/C1/C2 or their VoiceOver
  labels. The existing per-line OCR percentage remains only on the C0 detail OCR list. C1,
  C2, review, and export never show OCR confidence: no aggregate value, no percentage, no
  confidence/accuracy/quality label, and no VoiceOver mention. Internal prefill thresholds
  are never surfaced. Source-app confidence is separate and appears only as Likely/Maybe/no
  chip (CF-12).
- **CF-7 Triage ordering:** Suggested order is band desc, score desc, then date desc; Newest
  and Oldest work; scrolling, tab switches, and relaunch do not alter decisions.
- **CF-8 Explainability:** Every scored row shows exactly one reason from the fixed
  catalogue; the band label is text; Why this? expands to the plain-language explanation and
  **Your choices override the score.**
- **CF-9 No score theater:** No percentage, decimal score, or rule weight is visible in
  Phase 2 UI; the band is the only score display.
- **CF-10 Decisions:** Keep/Review/Not useful update the label and persist; the 5-second undo
  restores the prior value; the batch dialog repeats the count and states nothing is deleted;
  no visible "Delete" or "Discard" string exists in the review UI.
- **CF-11 No deletion:** A source audit of the capture/review/export paths shows zero
  `performChanges`/`deleteAssets` calls and no trash/swipe-delete affordance; deleting a card
  is confirmed with copy that the screenshot stays in Photos.
- **CF-12 Source-app confidence:** High shows **Likely {App}**, medium **Maybe {App}**, low
  shows no chip; the chip is a label, not a fact; VoiceOver reads the confidence word.
- **CF-13 Correction wins:** Yes/Choose app persists as a plain label with the "set by you"
  announcement across relaunch; new guesses for that app use the correction; Use the guess
  restores the automatic label.
- **CF-14 Export correctness (Markdown):** Saving to Files via the share sheet yields a
  `.md` file whose headings, field bullets, body, capture date, and footer render correctly
  in Files preview.
- **CF-15 Export correctness (JSON):** The `.json` file parses with a standard JSON parser,
  carries `schema: screenshot-vault.card/v1`, correct `kind`, non-empty `fields` only, and
  ISO 8601 timestamps.
- **CF-16 Export redaction:** Exported files contain no filename, PhotoKit identifier, file
  path, OCR line id, bounding box, usefulness score, or card UUID.
- **CF-17 Export is user-initiated:** No file is written until Share… is tapped; the share
  sheet opens with exactly one file; export succeeds in airplane mode; no destination is
  preselected or remembered.
- **CF-18 Privacy copy:** C1, C2, X0, and the R0 footer show the exact on-device sentences in
  §9.2, §9.5, §10, and §6.6; no sentence promises encryption, backup, or cloud.
- **CF-19 Empty states:** C0 cards empty, R0 empty queue, R0 nothing scored, and R0 no
  screenshots each show their copy and action; Share is disabled for an empty card.
- **CF-20 Failure states:** Prefill failure, save failure, review read failure, and export
  failure each show their message, keep user input, and offer retry; no error string or
  filename is rendered.
- **CF-21 VoiceOver:** The R0 row, R1 decision states, source-app badge and corrected form,
  suggested-kind caption, and save announcement read as specified; thumbnails are skipped.
- **CF-22 Dynamic Type AX3/AX5:** Reason lines, band labels, decision buttons, and field
  values are not truncated; kind picker and decision control switch to the vertical layout;
  Save and Share remain reachable with the keyboard shown.
- **CF-23 Search unaffected:** After creating and editing cards, the Phase 1 gate query still
  returns the same hit count and the p95 latency gate still passes; Phase 2 writes do not
  touch `search_fts`/`search_trigram` rows.
- **CF-24 Persistence and privacy:** Cards, decisions, and source-app corrections survive
  relaunch with no account and no network; no analytics event or destination log exists.

## 16. Evidence status and open questions

Evidence status (2026-12-13):
- This is a spec. No card, review, or export screen exists; no simulator screenshot of these
  surfaces has been produced. Section 11 is a model only.
- The source facts in §3 come from reading `ios/ScreenshotVault` at `6ae01c0`; runtime
  behavior of new surfaces is unverified.
- The Phase 1 gate evidence (`reports/phase1/`) covers search only and does not validate any
  claim in this document.

Open questions:
1. Final usefulness thresholds and reason strings — Echo owns the rules; Nova approves the
   catalogue copy. Recommendation: freeze both before Iris ships R0.
2. Card search: should card text join the FTS index in Phase 2? Recommendation: no; Phase 3
   with organizing, so search semantics stay stable and the gate stays comparable.
3. Correction scope: stored per app is specified; is a per-asset override also needed?
   Recommendation: no in Phase 2; per-app keeps the rule simple and the copy honest.
4. Multi-card export: deferred; confirm Phase 3 owns card selection and a zip/bundle format.
5. Localization: all copy here is English; pluralization and CJK layout at AX5 need a pass
   before release.

Next owner: Iris for C0–C2, R0–R1, X0 and the deltas in §13; then Vera for CF-1…CF-24 with
an annotated simulator screenshot set and an export round-trip through Files. Sentinel reviews
the export surface and the absence of new network/permission use. Echo reviews thresholds and
the reason catalogue.

## 17. Model disclosure

Every layout, chip, band, and file sample in this document is a design model, not shipped
code. Until a simulator screenshot and an exported file from current `ios/` code are
attached, no part of this spec may be cited as evidence that capture, review, or export looks
or behaves as described.
