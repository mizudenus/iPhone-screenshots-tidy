from __future__ import annotations

import json
import sqlite3
import time
from pathlib import Path

from .models import OCRResult, Sample

SCHEMA = """
PRAGMA journal_mode=WAL;
PRAGMA foreign_keys=ON;

CREATE TABLE IF NOT EXISTS asset (
  id TEXT PRIMARY KEY,
  sha256 TEXT UNIQUE NOT NULL,
  path TEXT NOT NULL,
  relative_path TEXT NOT NULL,
  filename TEXT NOT NULL,
  group_name TEXT NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  created_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS run (
  asset_id TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
  engine TEXT NOT NULL,
  variant TEXT NOT NULL,
  text TEXT NOT NULL,
  line_count INTEGER NOT NULL,
  confidence REAL,
  latency_ms REAL NOT NULL,
  languages TEXT,
  error TEXT,
  created_at REAL NOT NULL,
  PRIMARY KEY (asset_id, engine, variant)
);

CREATE TABLE IF NOT EXISTS ocr_line (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  asset_id TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
  engine TEXT NOT NULL,
  variant TEXT NOT NULL,
  line_index INTEGER NOT NULL,
  text TEXT NOT NULL,
  bbox TEXT,
  confidence REAL,
  language TEXT
);

CREATE INDEX IF NOT EXISTS idx_ocr_line_lookup
  ON ocr_line(asset_id, engine, variant);
CREATE INDEX IF NOT EXISTS idx_ocr_line_engine
  ON ocr_line(engine, variant);

CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
  text,
  asset_id UNINDEXED,
  engine UNINDEXED,
  variant UNINDEXED,
  line_index UNINDEXED,
  confidence UNINDEXED,
  tokenize='unicode61 remove_diacritics 2'
);

CREATE VIRTUAL TABLE IF NOT EXISTS search_trigram USING fts5(
  text,
  asset_id UNINDEXED,
  engine UNINDEXED,
  variant UNINDEXED,
  line_index UNINDEXED,
  confidence UNINDEXED,
  tokenize='trigram'
);
"""


def connect(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    connection = sqlite3.connect(db_path)
    connection.row_factory = sqlite3.Row
    connection.executescript(SCHEMA)
    return connection


def upsert_asset(connection: sqlite3.Connection, sample: Sample) -> None:
    connection.execute(
        """
        INSERT INTO asset(id, sha256, path, relative_path, filename, group_name,
                          width, height, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
          path=excluded.path,
          relative_path=excluded.relative_path,
          filename=excluded.filename,
          group_name=excluded.group_name,
          width=excluded.width,
          height=excluded.height
        """,
        (
            sample.id,
            sample.sha256,
            str(sample.path),
            sample.relative_path,
            sample.filename,
            sample.group,
            sample.width,
            sample.height,
            time.time(),
        ),
    )


def has_successful_run(
    connection: sqlite3.Connection, asset_id: str, engine: str, variant: str
) -> bool:
    row = connection.execute(
        """
        SELECT 1 FROM run
        WHERE asset_id=? AND engine=? AND variant=? AND error IS NULL
        """,
        (asset_id, engine, variant),
    ).fetchone()
    return row is not None


def save_result(
    connection: sqlite3.Connection, sample: Sample, result: OCRResult
) -> None:
    with connection:
        connection.execute(
            "DELETE FROM run WHERE asset_id=? AND engine=? AND variant=?",
            (sample.id, result.engine, result.variant),
        )
        connection.execute(
            "DELETE FROM ocr_line WHERE asset_id=? AND engine=? AND variant=?",
            (sample.id, result.engine, result.variant),
        )
        connection.execute(
            "DELETE FROM search_fts WHERE asset_id=? AND engine=? AND variant=?",
            (sample.id, result.engine, result.variant),
        )
        connection.execute(
            "DELETE FROM search_trigram WHERE asset_id=? AND engine=? AND variant=?",
            (sample.id, result.engine, result.variant),
        )

        connection.execute(
            """
            INSERT INTO run(asset_id, engine, variant, text, line_count,
                            confidence, latency_ms, languages, error, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                sample.id,
                result.engine,
                result.variant,
                result.text,
                len(result.lines),
                result.average_confidence,
                result.latency_ms,
                result.languages,
                result.error,
                time.time(),
            ),
        )

        for index, line in enumerate(result.lines):
            bbox = json.dumps(line.bbox, separators=(",", ":")) if line.bbox else None
            connection.execute(
                """
                INSERT INTO ocr_line(asset_id, engine, variant, line_index,
                                     text, bbox, confidence, language)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sample.id,
                    result.engine,
                    result.variant,
                    index,
                    line.text,
                    bbox,
                    line.confidence,
                    line.language,
                ),
            )
            connection.execute(
                """
                INSERT INTO search_fts(text, asset_id, engine, variant,
                                       line_index, confidence)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                (
                    line.text,
                    sample.id,
                    result.engine,
                    result.variant,
                    index,
                    line.confidence,
                ),
            )
            if len(line.text) >= 3:
                connection.execute(
                    """
                    INSERT INTO search_trigram(text, asset_id, engine, variant,
                                               line_index, confidence)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """,
                    (
                        line.text,
                        sample.id,
                        result.engine,
                        result.variant,
                        index,
                        line.confidence,
                    ),
                )


def list_engine_variants(connection: sqlite3.Connection) -> list[tuple[str, str]]:
    rows = connection.execute(
        """
        SELECT DISTINCT engine, variant FROM run
        WHERE error IS NULL
        ORDER BY engine, variant
        """
    ).fetchall()
    return [(row["engine"], row["variant"]) for row in rows]


def fetch_runs(connection: sqlite3.Connection) -> list[sqlite3.Row]:
    return connection.execute(
        """
        SELECT r.*, a.filename, a.group_name, a.relative_path, a.width, a.height
        FROM run r JOIN asset a ON a.id = r.asset_id
        ORDER BY a.relative_path, r.engine, r.variant
        """
    ).fetchall()


def fetch_assets(connection: sqlite3.Connection) -> list[sqlite3.Row]:
    return connection.execute(
        "SELECT * FROM asset ORDER BY relative_path"
    ).fetchall()
