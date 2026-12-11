#!/usr/bin/env python3
"""Content-token recall stress test for the Phase 0 index.

Reproduces the ad-hoc "115/115 content-token recall" check described in
reports/phase0/ENGINE_DECISION.md. For each engine/variant, it samples up to five
distinct content tokens per asset (longest alphabetic and CJK tokens from that
asset's own OCR text), queries the matching index, and checks that the source asset
is returned.

Output is aggregate only: sampled token counts, hits, and recall percentage.
Tokens, OCR text, filenames, and rows are never printed. The index is opened
read-only.

Usage (from the repository root):
    .venv/bin/python benchmarks/recall_tokens.py [--db reports/phase0/phase0.sqlite]
"""

from __future__ import annotations

import argparse
import re
import sqlite3
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from phase0.db import list_engine_variants  # noqa: E402
from phase0.search import search  # noqa: E402

TOKENS_PER_ASSET = 5
TOKEN_RE = re.compile(r"[A-Za-z][A-Za-z0-9]{2,}|[\u4e00-\u9fff]{2,}")


def sample_tokens(text: str) -> list[str]:
    """Longest distinct alphabetic/CJK tokens, longest first; no text is emitted."""
    seen: dict[str, str] = {}
    for match in TOKEN_RE.finditer(text or ""):
        token = match.group(0)
        key = token.casefold()
        if key not in seen or len(token) > len(seen[key]):
            seen[key] = token
    ordered = sorted(seen.values(), key=lambda token: (-len(token), token.casefold()))
    return ordered[:TOKENS_PER_ASSET]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--db",
        type=Path,
        default=REPO_ROOT / "reports" / "phase0" / "phase0.sqlite",
        help="Phase 0 SQLite index (read-only)",
    )
    args = parser.parse_args(argv)

    db_path = args.db.expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2

    connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    connection.row_factory = sqlite3.Row
    try:
        variants = list_engine_variants(connection)
        if not variants:
            print("no indexed engine/variant rows found", file=sys.stderr)
            return 2

        total_sampled = 0
        total_hits = 0
        for engine, variant in variants:
            rows = connection.execute(
                """
                SELECT asset_id, text FROM run
                WHERE engine = ? AND variant = ? AND error IS NULL
                ORDER BY asset_id
                """,
                (engine, variant),
            ).fetchall()

            sampled = 0
            hits = 0
            for asset_id, text in rows:
                for token in sample_tokens(text):
                    sampled += 1
                    hit_ids = {
                        hit.asset_id
                        for hit in search(
                            connection, token, engine=engine, variant=variant
                        )
                    }
                    if asset_id in hit_ids:
                        hits += 1

            total_sampled += sampled
            total_hits += hits
            pct = (100.0 * hits / sampled) if sampled else 0.0
            print(f"{engine}/{variant}: sampled={sampled} recall={hits}/{sampled} ({pct:.1f}%)")

        pct = (100.0 * total_hits / total_sampled) if total_sampled else 0.0
        print(f"overall: recall={total_hits}/{total_sampled} ({pct:.1f}%)")
        return 0 if total_sampled and total_hits == total_sampled else 1
    finally:
        connection.close()


if __name__ == "__main__":
    raise SystemExit(main())
