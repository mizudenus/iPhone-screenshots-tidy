# Benchmarks

Local, aggregate-only benchmarks for Screenshot Vault. No screenshots, user data,
OCR text, filenames, or device identifiers are read or printed by these tools.

| Path | Purpose |
|---|---|
| `latency_1000/` | Reproducible 1,000-asset / 40,000-line synthetic search-latency harness built on the production `VaultDatabase.swift`. Gate: worst p95 < 30 ms. See its README for build/run commands. |
| `cleanup_latency/` | Phase 4 R1 C0 cleanup harness: 14,979-asset synthetic vault, measures the real first-page pair `VaultDatabase.cleanupCounts()` + `cleanupPage(filter: .all, after: nil, limit: Cleanup.pageSize)` p50/p95/p99 plus a plan-derived oracle (counts, filter sets, page order, keyset walk). The `realistic` profile is the gate (Atlas 2026-12-14, pre-device: p50 ≤ 250 ms, p95 ≤ 500 ms); the `dense` profile is **diagnostic, not a gate**. Needs the R1 data layer (`717c6a8`). |
| `recall_tokens.py` | Phase 0 content-token recall stress test (up to 5 longest tokens per asset per engine/variant against the existing index). Prints recall counts only. |
| `usefulness/` | Phase 2 keep/review/discard rules v1, entity extraction (url/email/phone/date/amount), and an aggregate-only evaluation against local hand labels. See its README for thresholds, measured metrics, and the iOS-parity table. |

```sh
# Recall (after a Phase 0 run has produced reports/phase0/phase0.sqlite):
.venv/bin/python benchmarks/recall_tokens.py

# Usefulness rules + entity evaluation (labels live in gitignored .scratch/):
.venv/bin/python -m benchmarks.usefulness.evaluate
```
