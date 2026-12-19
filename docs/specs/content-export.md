# Combined screenshot-content export

Owner: Nova (dormant — this file was recorded by Atlas on 2026-12-15 from product-owner
direction and the shipped code; Nova's copy/UX review is pending final sign-off) ·
Status: **implemented** in the 2026-12-15 UX wave · Date: 2026-12-15

Scope: exporting the **contents** of 1–50 selected screenshots — their stored OCR text and
their saved cards — into **one combined Markdown file** through the system share sheet,
so the user can keep the text before deleting screenshots for storage. This is separate from
X0 (one card → one file) and X1 (N cards → N files), which are unchanged.

## 1. Why

Screenshots are taken for the text inside them (books, apps, prompts, receipts). The app
already extracts that text into its index and into editable cards. The product owner asked
for a Review-time path: select one or many screenshots → export their contents → then decide
whether to delete the originals (reviewed deletion, C-DEL-1…7, unchanged).

## 2. Entry points

| Where | Control | Identifier | Behavior |
|---|---|---|---|
| Review select mode | Middle button of the select bar: **Export N…** (live count, disabled at 0) | `cleanup.bottombar.export` | Opens the sheet for the ordered selection (1–50) |
| Screenshot detail (Library, Search, saved-card banner) | Toolbar **Export text** (`square.and.arrow.up`), disabled when the screenshot has no OCR lines and no cards | `detail.exportText` | Opens the sheet for that one screenshot |

The Review bar is **Keep · Export N… · Review N…**. Keep is the back-out; Review N… opens
the existing T1/T2 cleanup flow. Select All/Deselect All live in the Review toolbar in select
mode (`cleanup.toolbar.selectAll`). Nothing about deletion changes: Export never deletes,
never marks for deletion, and never touches PhotoKit.

## 3. Output — one combined Markdown file

Filename: `screenshot-vault-contents-YYYY-MM-DD.md` (export date, local timezone). The
screenshots' dates, OCR text, card titles, app labels, and asset identifiers never contribute
to the filename.

Structure:

```markdown
# Screenshot text export

- Screenshots: N
- Exported: 15 Dec 2026

---

## 1. 13 Dec 2026
- Source app: Duolingo (likely)          [optional; omitted for band none/empty]
- OCR lines: 12
- Saved cards: 1

### Text

<OCR lines in stored top-to-bottom order, Markdown-escaped via CardExport rules>

### Saved cards

#### <card title or kind label>

- Kind: Note
- Created: 2026-12-13  ·  Updated: 2026-12-13

<card body (paragraph breaks kept, escaped via CardExport rules)>

**Fields**

- **Field label:** value

---

Exported with Screenshot Vault on this iPhone. Exported by you on 15 Dec 2026.
```

Rules:

- Items are in the order supplied (Review selection order; keyset order in the Review grid).
- An item header date is `No date` when the screenshot has no creation date.
- Source-app confidence uses the closed vocabulary `likely` / `maybe` / `set by you`; band
  `none` or an empty label omits the line.
- A screenshot with no OCR lines renders `No text was recognized in this screenshot.` under
  `### Text`; no saved cards renders `No saved cards.` under `### Saved cards`.
- Card fields use the X0/X1 allowlist (`CardExport.serializedFields`), fixed order, blank
  values dropped. Day-precision dates; no numeric confidence; no timestamps beyond day
  precision in the body.
- Escaping reuses `CardExport.escapedValue` / `escapedBody`; paragraph breaks in OCR text and
  card bodies are preserved.
- Nothing from the vault beyond the allowlist is read: `ContentExportItem` has no asset ID,
  filename, path, score, or decision.

## 4. Limits and errors

- 1–50 screenshots per file (`ContentExport.maxBatchCount = 50`). A batch is rejected before
  any file is built when: zero items (`noItems`), more than 50 (`tooManyItems`), or no item
  has any content (`emptyContent`).
- Selection is still the Review 50-cap; the detail entry is always 1 item.
- Empty selection cannot open the sheet; detail Export text is disabled for a zero-content
  screenshot.

## 5. File handling and privacy (mirrors C-EXPORT-3)

- Files are written only when the user taps **Share…**; the sheet builds the document in
  memory first and shows filename, byte size, screenshot count, OCR-line count, saved-card
  count, included rows, and a six-line preview.
- Directory: `tmp/ContentExport/` created with `.completeFileProtection` on iOS and marked
  excluded from backup; the file is written atomically with `.completeFileProtection` and
  marked excluded from backup. (The non-iOS harness build omits the protection attributes,
  as with `CardExportFile`.)
- Any write failure shows `Couldn't prepare the file. Nothing was shared.` with Try Again and
  opens no share sheet.
- The single temp file is removed when the share sheet dismisses, when the export sheet
  disappears, and by a prefix sweep (`screenshot-vault-contents-`) on sheet disappear and at
  launch (`ScreenshotVaultApp.init`), so an interrupted share leaves nothing behind.
- The system share sheet is the only egress. No account, server, upload, analytics, or
  network API. No schema, permission, entitlement, background mode, or gate-key change.

## 6. Accessibility and identifiers

| Identifier | Element |
|---|---|
| `content.export.sheet` | Root of the export sheet |
| `content.export.privacy` | Privacy line |
| `content.export.summary` | File / Size / Screenshots / OCR lines / Saved cards |
| `content.export.rows` | Included screenshots list (date + line/card counts, no filename) |
| `content.export.preview` | First-lines preview (preview body hidden from VoiceOver; combined label) |
| `content.export.failure` / `content.export.retry` | Load/prepare failure panel + Try Again |
| `content.export.primary` | **Share…** (44 pt; disabled until the document is ready) |
| `content.export.footer` | "No account, no server, no automatic upload. Choose where the file goes in the next step." |
| `content.export.close` | **Close** |
| `cleanup.bottombar.export` | **Export N…** in the Review select bar (hint: exports text and saved cards as one file; nothing is deleted) |

Title: **Export text** for one screenshot, **Export N screenshots** for more. VoiceOver
speech/focus and the real share handoff are human tasks (NOT INSPECTABLE by bots).

## 7. Verification

- Harness (`ios/Harness/run.sh`): filename, headers, escaping, source lines, cards and fields,
  empty copy, preview cap, 1/50 allowed, 0/51/empty rejected, write/rewrite/remove/stale-sweep
  and nested-filename safety for `ContentExportFile` — 1251/1251 on the working tree.
- Typecheck against the iPhoneOS 27.2 SDK: 0 errors.
- Simulator gate: **PASS** — indexing/search/gate contract unchanged (23/23 indexed, 0 failed,
  939 lines, 23 hits, exactly 20 keys, `backupExcluded: true`, worst p95 1.124 ms); the
  screenshot shows the Library search results inside the 3-tab shell.
- NOT INSPECTABLE by bots: every tap path (select → Export N… → Share… → share sheet), the
  real Files round-trip, VoiceOver speech/focus, Dynamic Type rendering at runtime.

## 8. Addendum (2026-12-15): entry points from Library search selection

Library search results now render as a card grid with a Select mode; **Export content**
in the select bar opens this same sheet for the 1–50 selected IDs, and **Manual check**
keeps **Export text** in its toolbar. Identifiers unchanged. Working-tree evidence:
harness 1308/1308, typecheck 0 errors (iPhoneSimulator27.2 SDK), sim gate PASS (23/23,
939 lines, 23 hits, 20 keys, worst p95 0.592 ms); export sheet preview screen verified
with a synthetic sample. Real share handoff / Files round-trip / airplane-mode identity
remain NOT INSPECTABLE by bots. See `docs/specs/search-ux.md` §16.

## 9. Addendum (2026-12-15, later): export options half-sheet

`ContentExportSheet` is now a medium/large half-sheet titled **Export content** with
subtitle "N screenshot(s) selected · OCR text and saved cards included", **What to
export** tiles (Text & cards selected; Images and Both disabled, "Not in this build"),
**Format** tiles (Markdown .md selected; PDF and ZIP disabled, "Not in this build"),
**Where it goes** (System share sheet), the existing summary/rows/preview, and primary
**Export N items** which writes the protected Markdown temp file and opens the share
sheet. Image/PDF/ZIP export is not implemented pending a privacy review. Identifiers
unchanged plus `content.export.subtitle`, `content.export.what`, `content.export.format`,
`content.export.destination`, `content.export.optionsNote`. Harness 1322/0; preview
verified; share handoff NOT INSPECTABLE by bots. See `docs/specs/search-ux.md` §17.

## 10. Plain-text-only export (2026-12-15)

Product-owner refinement: the combined export now contains only the recognized text
from each selected screenshot. `ContentExport.plainText` emits each screenshot's
non-blank OCR lines in stored order, joins screenshots with one blank line, skips
screenshots with no text, and adds a trailing newline; no headings, dates, source app,
counts, saved cards, or Markdown escaping are added. File extension is now `.txt`
(`screenshot-vault-contents-YYYY-MM-DD.txt`); the sheet shows What to export = Text,
Format = Plain text (.txt), drops the Saved cards summary row and "· N cards" caption,
and preview note reads "contains only the recognized text". `ContentExportItem.hasContent`
now requires OCR text only. X0 escaping/allowlist still untouched for card exports; no
identifier, filename, or path enters the output. Evidence: harness 1322/1322 (rewritten
text-only fixture checks: exact output, blank-line block separation, no metadata/cards,
preview cap, 50 allowed/51 rejected, empty rejected), typecheck 0 errors
(iPhoneSimulator27.2 SDK), sim gate PASS (23/23, 0 failed, 939 lines, 23 hits, 20 keys,
`backupExcluded` true); `previews/search-export.png` shows Text / Plain text tiles.
Share handoff remains NOT INSPECTABLE by bots. Nothing committed.
