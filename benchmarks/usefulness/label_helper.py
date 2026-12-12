#!/usr/bin/env python3
"""Local-only helper for hand-labelling usefulness samples.

Two jobs:

1. Print a **layout fingerprint** per asset using opaque ids (``A01``…), so a
   reviewer can assign keep / discard / review without reading OCR text or
   filenames. Only aggregate geometry (line counts, band occupancy, gaps,
   indents, line heights, coverage) is printed.
2. Record those assignments into ``.scratch/usefulness/labels.json`` via
   ``--assign A03=keep``. The mapping from opaque id to asset id stays local;
   labels are never printed and must never be tracked.

The fingerprint is *layout-only* on purpose: the rules module under test scores
text-side signals, so adjudicating labels from geometry keeps the two evidence
families reasonably independent. Line count and coverage overlap; that is
disclosed in README.md.

Usage (from the repository root):
    .venv/bin/python -m benchmarks.usefulness.label_helper \
        --db .scratch/phase0/phase0.sqlite

    .venv/bin/python -m benchmarks.usefulness.label_helper \
        --db .scratch/phase0/phase0.sqlite --assign A01=keep A02=discard

Optional ``--export-map <path>`` writes the opaque-id -> repo-relative-path map
for a local human pass. Keep that file inside ``.scratch/``; never print it.

Privacy: OCR text and filenames are never printed. The database is opened
read-only.
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import statistics
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

CLASSES = ("keep", "discard", "review")


def default_db_path() -> Path:
    candidates = [
        REPO_ROOT / ".scratch" / "phase0" / "phase0.sqlite",
        REPO_ROOT / "reports" / "phase0" / "phase0.sqlite",
    ]
    if REPO_ROOT.parent.name == ".worktrees":
        shared = REPO_ROOT.parents[1] / ".scratch" / "phase0" / "phase0.sqlite"
        candidates.insert(0, shared)
    for path in candidates:
        if path.exists():
            return path
    return candidates[0]


def default_labels_path() -> Path:
    local = REPO_ROOT / ".scratch" / "usefulness" / "labels.json"
    if not local.exists() and REPO_ROOT.parent.name == ".worktrees":
        shared = REPO_ROOT.parents[1] / ".scratch" / "usefulness" / "labels.json"
        if shared.exists():
            return shared
    return local


def opaque_ids(connection: sqlite3.Connection) -> list[tuple[str, str]]:
    rows = connection.execute("SELECT id FROM asset ORDER BY id").fetchall()
    return [(f"A{index + 1:02d}", row[0]) for index, row in enumerate(rows)]


def _load_lines(
    connection: sqlite3.Connection, asset_id: str, engine: str, variant: str
) -> list[tuple[str, list[float] | None]]:
    rows = connection.execute(
        """
        SELECT text, bbox FROM ocr_line
        WHERE asset_id=? AND engine=? AND variant=?
        ORDER BY line_index
        """,
        (asset_id, engine, variant),
    ).fetchall()
    lines: list[tuple[str, list[float] | None]] = []
    for text, bbox in rows:
        box = json.loads(bbox) if bbox else None
        lines.append((text, box))
    return lines


def fingerprint(lines: list[tuple[str, list[float] | None]]) -> dict[str, float]:
    content = [(text, box) for text, box in lines if text and text.strip()]
    n = len(content)
    boxes = [(text, box) for text, box in content if box and len(box) == 4]
    centres = [box[1] + box[3] / 2.0 for _, box in boxes]
    heights = [box[3] for _, box in boxes]
    widths = [box[2] for _, box in boxes]
    lefts = [box[0] for _, box in boxes]
    centres_sorted = sorted(centres)
    gap = max(
        (b - a for a, b in zip(centres_sorted, centres_sorted[1:])),
        default=0.0,
    )
    coverage = sum(box[2] * box[3] for _, box in boxes)
    top = sum(1 for c in centres if c < 0.12)
    bottom = sum(1 for c in centres if c > 0.86)
    mid = sum(1 for c in centres if 0.2 <= c <= 0.8)
    indents = len({round(x / 0.05) for x in lefts})
    return {
        "n": float(n),
        "cov": round(coverage * 100, 1),
        "top": float(top),
        "bot": float(bottom),
        "mid": float(mid),
        "lo": round(min(centres, default=0.0) * 100, 1),
        "hi": round(max(centres, default=0.0) * 100, 1),
        "gap": round(gap * 100, 1),
        "ind": float(indents),
        "hmed": round((statistics.median(heights) if heights else 0.0) * 1000, 1),
        "hmax": round((max(heights, default=0.0)) * 1000, 1),
        "maxw": round(max(widths, default=0.0) * 100, 1),
    }


def _print_table(rows: list[tuple[str, dict[str, float]]]) -> None:
    header = (
        f"{'id':<5}{'n':>4}{'cov%':>7}{'top':>5}{'bot':>5}{'mid':>5}"
        f"{'lo':>6}{'hi':>6}{'gap':>6}{'ind':>5}{'hmed':>7}{'hmax':>7}{'maxw':>7}"
    )
    print(header)
    for opaque, fp in rows:
        print(
            f"{opaque:<5}{fp['n']:>4.0f}{fp['cov']:>7.1f}{fp['top']:>5.0f}"
            f"{fp['bot']:>5.0f}{fp['mid']:>5.0f}{fp['lo']:>6.1f}{fp['hi']:>6.1f}"
            f"{fp['gap']:>6.1f}{fp['ind']:>5.0f}{fp['hmed']:>7.1f}"
            f"{fp['hmax']:>7.1f}{fp['maxw']:>7.1f}"
        )
    print(f"\nrows={len(rows)}  (layout-only fingerprint; no OCR text, no filenames)")


def _require_scratch(path: Path) -> None:
    resolved = path.expanduser().resolve()
    if resolved.is_relative_to(REPO_ROOT) and ".scratch" not in resolved.parts:
        raise SystemExit(
            "refusing to write labels/inputs outside a .scratch/ directory "
            "(labels must never be tracked)"
        )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", type=Path, default=default_db_path())
    parser.add_argument("--engine", default="vision")
    parser.add_argument("--variant", default="raw")
    parser.add_argument("--labels", type=Path, default=default_labels_path())
    parser.add_argument(
        "--assign",
        nargs="*",
        default=[],
        metavar="Axx=keep",
        help="apply label assignments by opaque id, then write the labels file",
    )
    parser.add_argument(
        "--export-map",
        type=Path,
        default=None,
        help="write opaque-id -> repo-relative-path map (local, gitignored)",
    )
    args = parser.parse_args(argv)

    db_path = args.db.expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2
    if args.export_map:
        _require_scratch(args.export_map)

    connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        mapping = opaque_ids(connection)
        if not mapping:
            print("no assets in index", file=sys.stderr)
            return 2

        if args.assign:
            _require_scratch(args.labels)
            labels: dict[str, str] = {}
            if args.labels.exists():
                labels = json.loads(args.labels.read_text(encoding="utf-8"))
            by_opaque = {opaque: asset_id for opaque, asset_id in mapping}
            for item in args.assign:
                opaque, _, value = item.partition("=")
                if opaque not in by_opaque:
                    print(f"unknown opaque id: {opaque}", file=sys.stderr)
                    return 2
                if value not in CLASSES:
                    print(f"invalid class for {opaque}: {value}", file=sys.stderr)
                    return 2
                labels[by_opaque[opaque]] = value
            args.labels.parent.mkdir(parents=True, exist_ok=True)
            args.labels.write_text(
                json.dumps(labels, indent=2, sort_keys=True) + "\n", encoding="utf-8"
            )
            counts = {name: sum(1 for v in labels.values() if v == name) for name in CLASSES}
            print(
                f"labels written: total={len(labels)} "
                f"keep={counts['keep']} discard={counts['discard']} review={counts['review']}"
            )
            return 0

        rows: list[tuple[str, dict[str, float]]] = []
        exported: dict[str, str] = {}
        for opaque, asset_id in mapping:
            lines = _load_lines(connection, asset_id, args.engine, args.variant)
            rows.append((opaque, fingerprint(lines)))
            if args.export_map:
                exported[opaque] = connection.execute(
                    "SELECT relative_path FROM asset WHERE id=?", (asset_id,)
                ).fetchone()[0]
        _print_table(rows)
        if args.export_map:
            args.export_map.parent.mkdir(parents=True, exist_ok=True)
            args.export_map.write_text(
                json.dumps(exported, indent=2, sort_keys=True) + "\n", encoding="utf-8"
            )
            print(f"map written: entries={len(exported)} (path withheld)")
        return 0
    finally:
        connection.close()


if __name__ == "__main__":
    raise SystemExit(main())
