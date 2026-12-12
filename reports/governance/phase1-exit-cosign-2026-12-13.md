# Phase 1 exit privacy co-sign — 2026-12-13

- **Co-signer:** Sentinel, data-governance regulator
- **Baseline:** local `main` at `b11aa79`, merged into `agent/sentinel`
- **Verdict:** **CO-SIGNED** — Phase 1 privacy exit approved, with one recorded process note.
- **Method:** static review of the merged commits plus local aggregate-only scripts over the
  device and simulator evidence. No simulator or device run; no image, Photos database, or
  vault database opened.

## Scope reviewed

Commits: `4838688` (off-main capped enumeration), `b5e4bdd` (DEBUG aggregate failure counters),
`c4b33b7` and `8c8afeb` (one-shot original-resource fallback, off-main), `2c6dd50` (gate
aggregates), `b039b21` (merge), `b11aa79` (evidence documentation).

## Findings

1. **Permissions unchanged.** One privacy usage key (Photos) across two build configurations;
   zero add-usage strings; zero entitlement settings/files; zero background modes. Linked
   system SDKs remain three; third-party packages zero. ImageIO is a system imaging framework
   and grants no access.
2. **Network surface.** Zero direct client APIs (`URLSession`, sockets, WebSocket, HTTP).
   The only network-capable API is Apple's PhotoKit original-resource fetch, described below.
   Zero analytics, crash-reporting, or advertising SDKs.
3. **DEBUG diagnostics are aggregate-only and compiled out of Release.** Failure domains,
   domain:code keys, cloud flag, probe buckets, fallback counts, and a coarse whole-GB free-space
   integer contain no messages, filenames, paths, or identifiers. The gate report schema remains
   counts, enums, fixed query constants, and numbers.
4. **Error paths stay on-device.** PhotoKit and original-resource errors carry the underlying
   error for the local error column; gate evidence uses only domain, numeric code, and booleans.
   No localized description is serialized.
5. **No new collection.** The enumeration change returns the same metadata, capped at the scan
   limit and off-main. No new asset fields, no thumbnails, no file copies.
6. **Deletion safety untouched.** No Photos mutation API exists. The DEBUG index reset deletes
   only local OCR/FTS rows and resets local state; it never deletes a screenshot.
7. **Evidence audit.** Device gate JSON: counts 1,100 total / 1,100 indexed / 0 failed / 50 hits,
   backup exclusion true, all diagnostic counters zero, zero pattern hits for UUID, long hex,
   absolute path, image/database extension, email, or serial-like token. Sanitized device log:
   24 lines, zero identifier/path/filename/email/device-name hits, generic device-class label
   only. Simulator evidence: 23/23, same schema, zero pattern hits.

## PHAssetResourceManager justification

The fallback uses Apple's PhotoKit resource manager to request the original bytes of the
already-selected asset when the fast image path fails. `isNetworkAccessAllowed = true` permits
an **inbound** iCloud Photos download of an offloaded original. It cannot target an arbitrary
endpoint, cannot upload, adds no third-party dependency, and requires no new permission beyond
the existing Photos read access. Bytes are held in memory, downsampled with ImageIO, OCR'd
on-device, and discarded; only OCR text persists in the local index, which is excluded from
backup. The fallback runs once, only after a failed fetch, during a user-initiated scan — not in
the background and not silently.

This matches the documented allowance for PhotoKit iCloud fetch to load offloaded originals for
OCR. **Ruling: acceptable; no code change required.**

**Process note:** this network-capable surface postdates the prior governance audit and was
merged before review. That slip is recorded, not repeated: any future change to network APIs,
permissions, Photos writes, telemetry, or data export requires pre-merge Sentinel review.
This co-sign does not retroactively cover other unreviewed data-flow changes.

## Residual risks (non-blocking)

- The original bytes are buffered in memory before downsampling; a very large original can raise
  peak memory. Engineering risk only, no privacy effect.
- The coarse free-space integer and failure domain/code counters are device-environment metrics;
  they are aggregate-only and carry no user content.
- Prior residuals W1 (signing ID in tracked project settings) and W4 (absolute local paths in
  tracked docs) remain open and are outside this Phase 1 privacy co-sign.

## Co-sign statement

**CO-SIGNED** for the Phase 1 privacy exit as of 2026-12-13, based on code at `b11aa79` and the
aggregate evidence reviewed above. Any change to permissions, network APIs, Photos mutation,
telemetry, data export, or the evidence schema voids this co-sign and requires re-review.

— Sentinel
