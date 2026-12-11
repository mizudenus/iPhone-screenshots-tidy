from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path

from .db import fetch_assets, list_engine_variants
from .models import SearchHit

DEFAULT_QUERIES = [
    {"query": "duolingo", "expected_group": "duolingo"},
    {"query": "streak"},
    {"query": "receipt"},
    {"query": "total"},
    {"query": "知识库"},
    {"query": "18 min"},
    {"query": "order"},
    {"query": "XP"},
]

def load_queries(path: Path | None) -> list[dict]:
    if path is None:
        return list(DEFAULT_QUERIES)
    if not path.exists():
        raise FileNotFoundError(f"queries file not found: {path}")
    raw = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(raw, list):
        raise ValueError("queries file must contain a JSON list")
    queries = []
    for item in raw:
        if isinstance(item, str):
            queries.append({"query": item})
        elif isinstance(item, dict) and item.get("query"):
            queries.append(item)
        else:
            raise ValueError(f"invalid query entry: {item!r}")
    return queries


def search(
    connection: sqlite3.Connection,
    query: str,
    engine: str | None = None,
    variant: str | None = None,
) -> list[SearchHit]:
    needle = query.strip()
    if not needle:
        return []

    variants = list_engine_variants(connection)
    if engine:
        variants = [item for item in variants if item[0] == engine]
    if variant:
        variants = [item for item in variants if item[1] == variant]

    hits: list[SearchHit] = []
    for engine_name, variant_name in variants:
        hits.extend(_search_variant(connection, needle, engine_name, variant_name))
    hits.sort(key=lambda hit: (hit.score, hit.filename.lower()))
    return hits


def search_with_timing(
    connection: sqlite3.Connection,
    query: str,
    engine: str | None = None,
    variant: str | None = None,
) -> tuple[list[SearchHit], float]:
    started = time.perf_counter()
    hits = search(connection, query, engine, variant)
    return hits, (time.perf_counter() - started) * 1000


def _search_variant(
    connection: sqlite3.Connection,
    query: str,
    engine: str,
    variant: str,
) -> list[SearchHit]:
    rows: dict[tuple[str, int], dict] = {}

    for row in _fts_rows(connection, "search_fts", query, engine, variant, prefix=True):
        key = (row["asset_id"], row["line_index"])
        rows[key] = {
            "asset_id": row["asset_id"],
            "line_index": row["line_index"],
            "rank": float(row["rank"]),
            "snippet": row["snip"],
            "index": {"fts"},
        }

    if len(query) >= 3:
        for row in _fts_rows(
            connection, "search_trigram", query, engine, variant, prefix=False
        ):
            key = (row["asset_id"], row["line_index"])
            existing = rows.get(key)
            if existing:
                existing["index"].add("trigram")
                existing["rank"] = min(existing["rank"], float(row["rank"]))
            else:
                rows[key] = {
                    "asset_id": row["asset_id"],
                    "line_index": row["line_index"],
                    "rank": float(row["rank"]),
                    "snippet": row["snip"],
                    "index": {"trigram"},
                }

    if not rows:
        for row in _like_rows(connection, query, engine, variant):
            rows[(row["asset_id"], row["line_index"])] = {
                "asset_id": row["asset_id"],
                "line_index": row["line_index"],
                "rank": 0.0,
                "snippet": _highlight(row["text"], query),
                "index": {"like"},
            }

    if not rows:
        return []

    grouped: dict[str, dict] = {}
    for row in rows.values():
        entry = grouped.setdefault(
            row["asset_id"],
            {
                "score": row["rank"],
                "snippet": row["snippet"],
                "line_indexes": set(),
                "indexes": set(),
            },
        )
        entry["score"] = min(entry["score"], row["rank"])
        entry["line_indexes"].add(row["line_index"])
        entry["indexes"].update(row["index"])
        if "<mark>" in (row["snippet"] or "") and "<mark>" not in (
            entry["snippet"] or ""
        ):
            entry["snippet"] = row["snippet"]

    assets = _asset_map(connection, list(grouped))
    hits = []
    for asset_id, entry in grouped.items():
        asset = assets.get(asset_id)
        if asset is None:
            continue
        hits.append(
            SearchHit(
                asset_id=asset_id,
                filename=asset["filename"],
                group=asset["group_name"],
                engine=engine,
                variant=variant,
                score=entry["score"],
                snippet=entry["snippet"] or "",
                matched_lines=sorted(entry["line_indexes"]),
                index_used="+".join(sorted(entry["indexes"])),
            )
        )
    return hits


def _fts_rows(
    connection: sqlite3.Connection,
    table: str,
    query: str,
    engine: str,
    variant: str,
    prefix: bool,
) -> list[sqlite3.Row]:
    if table not in {"search_fts", "search_trigram"}:
        raise ValueError(table)
    match = _fts_match(query, prefix)
    if not match:
        return []
    try:
        return connection.execute(
            f"""
            SELECT asset_id, line_index,
                   bm25({table}) AS rank,
                   snippet({table}, 0, '<mark>', '</mark>', '…', 16) AS snip
            FROM {table}
            WHERE {table} MATCH ? AND engine=? AND variant=?
            ORDER BY rank
            LIMIT 400
            """,
            (match, engine, variant),
        ).fetchall()
    except sqlite3.OperationalError:
        return []


def _like_rows(
    connection: sqlite3.Connection, query: str, engine: str, variant: str
) -> list[sqlite3.Row]:
    escaped = (
        query.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    )
    return connection.execute(
        """
        SELECT asset_id, line_index, text
        FROM ocr_line
        WHERE engine=? AND variant=? AND text LIKE ? ESCAPE '\\'
        ORDER BY line_index
        LIMIT 400
        """,
        (engine, variant, f"%{escaped}%"),
    ).fetchall()


def _fts_match(query: str, prefix: bool) -> str:
    cleaned = query.strip().replace('"', '""')
    if not cleaned:
        return ""
    phrase = f'"{cleaned}"'
    if prefix and " " not in cleaned:
        phrase += "*"
    return phrase


def _highlight(text: str, query: str) -> str:
    index = text.casefold().find(query.casefold())
    if index < 0:
        return text
    end = index + len(query)
    return f"{text[:index]}<mark>{text[index:end]}</mark>{text[end:]}"


def _asset_map(
    connection: sqlite3.Connection, asset_ids: list[str]
) -> dict[str, sqlite3.Row]:
    if not asset_ids:
        return {}
    placeholders = ",".join("?" for _ in asset_ids)
    rows = connection.execute(
        f"SELECT id, filename, group_name, relative_path FROM asset WHERE id IN ({placeholders})",
        asset_ids,
    ).fetchall()
    return {row["id"]: row for row in rows}


def duolingo_gate(
    connection: sqlite3.Connection, term: str = "duolingo"
) -> dict:
    assets = fetch_assets(connection)
    grouped = [asset for asset in assets if asset["group_name"].lower() == term]
    expected = grouped or [
        asset for asset in assets if term in asset["filename"].lower()
    ]
    expected_ids = {asset["id"] for asset in expected}

    variants = []
    for engine, variant in list_engine_variants(connection):
        rows = connection.execute(
            "SELECT asset_id, text, error FROM run WHERE engine=? AND variant=?",
            (engine, variant),
        ).fetchall()
        by_asset = {row["asset_id"]: row for row in rows}
        ocr_hit_ids = {
            asset_id
            for asset_id in expected_ids
            if asset_id in by_asset
            and by_asset[asset_id]["error"] is None
            and term in (by_asset[asset_id]["text"] or "").casefold()
        }
        hits = search(connection, term, engine=engine, variant=variant)
        retrieved_ids = {hit.asset_id for hit in hits}
        missing_ocr = [
            asset["relative_path"]
            for asset in expected
            if asset["id"] not in ocr_hit_ids
        ]
        missing_index = [
            asset["relative_path"]
            for asset in expected
            if asset["id"] in ocr_hit_ids and asset["id"] not in retrieved_ids
        ]
        if not expected:
            status = "NOT_AVAILABLE"
        elif missing_ocr:
            status = "FAIL_OCR"
        elif missing_index:
            status = "FAIL_INDEX"
        else:
            status = "PASS"
        variants.append(
            {
                "engine": engine,
                "variant": variant,
                "expected": len(expected),
                "ocr_contains": len(ocr_hit_ids),
                "fts_retrieved": len(expected_ids & retrieved_ids),
                "status": status,
                "missing_ocr": missing_ocr,
                "missing_index": missing_index,
                "retrieved": [
                    asset["relative_path"]
                    for asset in expected
                    if asset["id"] in retrieved_ids
                ],
            }
        )

    return {
        "term": term,
        "expected_source": (
            f"group '{term}'" if grouped else f"filename contains '{term}'"
        ),
        "expected_count": len(expected),
        "variants": variants,
    }
