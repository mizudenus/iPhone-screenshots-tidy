# Benchmarks

Local, aggregate-only benchmarks for Screenshot Vault. No screenshots, user data,
OCR text, filenames, or device identifiers are read or printed by these tools.

| Path | Purpose |
|---|---|
| `latency_1000/` | Reproducible 1,000-asset / 40,000-line synthetic search-latency harness built on the production `VaultDatabase.swift`. Gate: worst p95 < 30 ms. See its README for build/run commands. |
| `recall_tokens.py` | Phase 0 content-token recall stress test (up to 5 longest tokens per asset per engine/variant against the existing index). Prints recall counts only. |

```sh
# Recall (after a Phase 0 run has produced reports/phase0/phase0.sqlite):
.venv/bin/python benchmarks/recall_tokens.py
```
