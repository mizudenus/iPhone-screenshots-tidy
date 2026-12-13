#!/usr/bin/env python3
"""Calibrate usefulness rules v1 against a real, full-library OCR index.

Read-only, local-only. Reads a snapshot of the app's vault SQLite database
(staged under a local, gitignored scratch directory), recomputes the v1
features for every asset with the Python reference, and emits aggregate-only
evidence:

* per-feature score distributions;
* keep / review / discard band counts at the v1 thresholds;
* parity between the Python reference and the scores the Swift port already
  wrote to ``asset.usefulness_score`` (validates the iOS mirror);
* cross-tabs of band against layout-only structural bins and against
  independent entity presence;
* a threshold sweep with the miscalibration costs it implies;
* rank separation (AUC) of the score against structural proxies, clearly
  labelled as proxies -- the corpus has no human labels.

Privacy contract: the DB and its OCR text are PII. This tool never prints or
returns text, filenames, asset ids, or entity values. Only counts, rates,
score statistics, and closed-vocabulary reason strings leave it. Output is
refused outside a ``.scratch`` directory.

Usage (from the repository root):

    .venv/bin/python -m benchmarks.usefulness.calibrate \
        --db .scratch/calibration/vault.sqlite \
        --out .scratch/calibration/calibration.json

Exit status: 0 completed, 2 missing input or bad schema.
"""

from __future__ import annotations

import argparse
import json
import re
import sqlite3
import statistics
import sys
import time
from dataclasses import dataclass
from pathlib import Path

from . import usefulness

REPO_ROOT = Path(__file__).resolve().parents[2]
CLASSES = ("keep", "review", "discard")

# Structural proxy definitions, disclosed in the report. They are layout-only
# heuristics, not human labels, and must never be reported as ground truth.
THIN_MAX_LINES = 3          # content lines <= this and coverage < 1% -> "thin"
THIN_MAX_COVERAGE = 0.01
SUBSTANTIVE_MIN_LINES = 8   # content lines >= this and coverage >= 3.5% -> "substantive"
SUBSTANTIVE_MIN_COVERAGE = usefulness.LOW_COVERAGE

LINE_BINS = ((0, 0), (1, 3), (4, 7), (8, 14), (15, 29), (30, 10**9))
LINE_BIN_LABELS = ("0", "1-3", "4-7", "8-14", "15-29", "30+")
COVERAGE_BINS = ((0.0, 0.0), (0.0, 0.01), (0.01, 0.035), (0.035, 0.10), (0.10, 0.20), (0.20, 1.01))
COVERAGE_BIN_LABELS = ("0", "<1%", "1-3.5%", "3.5-10%", "10-20%", ">=20%")


@dataclass(frozen=True)
class Line:
    text: str
    bbox: tuple[float, float, float, float] | None


def _require_scratch(path: Path, what: str) -> None:
    resolved = path.expanduser().resolve()
    if resolved.is_relative_to(REPO_ROOT) and ".scratch" not in resolved.parts:
        raise SystemExit(
            f"refusing to write {what} outside a .scratch/ directory"
        )


def _percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]


def describe(values: list[float]) -> dict[str, float]:
    if not values:
        return {"n": 0}
    return {
        "n": len(values),
        "mean": round(statistics.mean(values), 4),
        "p10": round(_percentile(values, 0.10), 4),
        "p25": round(_percentile(values, 0.25), 4),
        "p50": round(_percentile(values, 0.50), 4),
        "p75": round(_percentile(values, 0.75), 4),
        "p90": round(_percentile(values, 0.90), 4),
        "p99": round(_percentile(values, 0.99), 4),
        "max": round(max(values), 4),
    }


def auc(pos: list[float], neg: list[float]) -> float:
    """Mann-Whitney AUC with average ranks for ties (higher score = positive)."""
    if not pos or not neg:
        return 0.0
    combined = sorted([(value, 1) for value in pos] + [(value, 0) for value in neg])
    ranks: list[float] = [0.0] * len(combined)
    index = 0
    while index < len(combined):
        end = index
        while end + 1 < len(combined) and combined[end + 1][0] == combined[index][0]:
            end += 1
        average = (index + end) / 2.0 + 1.0
        for position in range(index, end + 1):
            ranks[position] = average
        index = end + 1
    positive_rank_sum = sum(
        rank for rank, (_, label) in zip(ranks, combined) if label == 1
    )
    count_pos = len(pos)
    count_neg = len(neg)
    return (positive_rank_sum - count_pos * (count_pos + 1) / 2.0) / (
        count_pos * count_neg
    )


def _bin_index(value: float, bins: tuple[tuple[float, float], ...]) -> int:
    for index, (low, high) in enumerate(bins):
        if low <= value < high or (index == len(bins) - 1 and value <= high):
            return index
    return len(bins) - 1


def load_assets(connection: sqlite3.Connection) -> list[tuple[str, float | None]]:
    rows = connection.execute(
        "SELECT id, usefulness_score FROM asset ORDER BY id"
    ).fetchall()
    return [(row[0], row[1]) for row in rows]


def load_lines(connection: sqlite3.Connection, asset_id: str) -> list[Line]:
    rows = connection.execute(
        """
        SELECT text, x, y, width, height FROM ocr_line
        WHERE asset_id=? ORDER BY line_index, id
        """,
        (asset_id,),
    ).fetchall()
    lines: list[Line] = []
    for text, x, y, width, height in rows:
        box = None
        if None not in (x, y, width, height):
            box = (float(x), float(y), float(width), float(height))
        lines.append(Line(text=text or "", bbox=box))
    return lines


def entity_assets(connection: sqlite3.Connection) -> set[str]:
    return {row[0] for row in connection.execute("SELECT DISTINCT asset_id FROM asset_entity")}


def verdict_at(score: float, keep: float, discard: float) -> str:
    if score >= keep:
        return "keep"
    if score <= discard:
        return "discard"
    return "review"


_NUMERIC_CALENDAR = re.compile(r"\d{1,4}[-/.]\d{1,2}[-/.]\d{1,4}")
_MONTH_DAY = re.compile(
    r"(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+\d{1,2}(?:,?\s+\d{2,4})?",
    re.IGNORECASE,
)
_ALPHA_ONLY = re.compile(r"[A-Za-z .]+")
_AMPM = re.compile(r"\d{1,2}\s*[APap][Mm]")


def classify_value(kind: str, value: str) -> str:
    """Bucket a stored entity value by *shape* only.

    The bucket label is a closed vocabulary; the value itself is never emitted.
    Used to show what the app's extractor actually matched (for example, a
    ``date`` row whose text carries a colon is a time, not a calendar date).
    """

    text = (value or "").strip()
    if kind == "date":
        if _NUMERIC_CALENDAR.fullmatch(text) or _MONTH_DAY.fullmatch(text):
            return "calendar_date"
        if ":" in text:
            return "time_of_day_or_datetime"
        if _AMPM.fullmatch(text):
            return "clock_with_ampm"
        if _ALPHA_ONLY.fullmatch(text):
            return "relative_or_weekday"
        return "other"
    if kind == "amount":
        if any(symbol in text for symbol in "$€£¥₹"):
            return "currency_symbol"
        return "currency_code" if any(ch.isalpha() for ch in text) else "bare_number"
    if kind in ("url", "link"):
        lowered = text.lower()
        if lowered.startswith(("http://", "https://")):
            return "scheme"
        return "www" if lowered.startswith("www.") else "bare_domain"
    if kind == "phone":
        return "with_plus" if text.startswith("+") else "plain"
    return kind


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--limit", type=int, default=0, help="cap assets (0 = all)")
    args = parser.parse_args(argv)

    db_path = args.db.expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2

    connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        columns = {
            row[1] for row in connection.execute("PRAGMA table_info(ocr_line)")
        }
        if not {"text", "x", "y", "width", "height"} <= columns:
            print("unexpected ocr_line schema; refusing to guess", file=sys.stderr)
            return 2

        assets = load_assets(connection)
        if args.limit:
            assets = assets[: args.limit]
        entity_ids = entity_assets(connection)
        total_lines = connection.execute("SELECT COUNT(*) FROM ocr_line").fetchone()[0]

        scores: list[float] = []
        stored: list[tuple[float, float]] = []
        stored_index: list[int] = []
        verdicts: list[str] = []
        signals: list[dict[str, float]] = []
        reasons: list[tuple[str, ...]] = []
        has_entity: list[bool] = []
        kind_flags: list[set[str]] = []
        runtimes: list[float] = []

        for asset_id, stored_score in assets:
            lines = load_lines(connection, asset_id)
            started = time.perf_counter()
            assessment = usefulness.assess(lines)
            runtimes.append((time.perf_counter() - started) * 1000.0)
            scores.append(assessment.score)
            verdicts.append(assessment.verdict)
            signals.append(dict(assessment.signals))
            reasons.append(assessment.reasons)
            has_entity.append(asset_id in entity_ids)
            kind_flags.append({kind for kind, count in assessment.entity_counts.items() if count})
            if stored_score is not None:
                stored.append((assessment.score, float(stored_score)))
                stored_index.append(len(scores) - 1)

        if not scores:
            print("no assets", file=sys.stderr)
            return 2

        # Per-kind asset counts from the Python reference, to set against the
        # asset_entity rows the Swift port wrote.
        python_assets_by_kind = {
            kind: sum(1 for flags in kind_flags if kind in flags)
            for kind in ("url", "email", "phone", "date", "amount")
        }

        # Is the score arithmetic 1:1 with the Swift port, with entity detection
        # the only difference? Rebuild each stored score by swapping Python's
        # entity component for the one implied by the app's asset_entity rows.
        db_kinds = {
            row[0]: row[1]
            for row in connection.execute(
                "SELECT asset_id, COUNT(DISTINCT kind) FROM asset_entity GROUP BY asset_id"
            )
        }
        per_kind = usefulness.WEIGHT_ENTITIES / 3.0
        ids_in_order = [asset_id for asset_id, _ in assets]
        explained = 0
        for position, (mine, theirs) in zip(stored_index, stored):
            python_kinds = len(kind_flags[position])
            rebuilt = (
                mine
                - per_kind * min(3.0, float(python_kinds))
                + per_kind * min(3.0, float(db_kinds.get(ids_in_order[position], 0)))
            )
            if abs(rebuilt - theirs) <= 0.0006:
                explained += 1
        parity_components = {
            "score_arithmetic_matches_stored": round(explained / len(stored), 4) if stored else 0.0,
            "python_assets_by_kind": python_assets_by_kind,
            "db_assets_by_kind": {
                row[0]: row[1]
                for row in connection.execute(
                    "SELECT kind, COUNT(DISTINCT asset_id) FROM asset_entity GROUP BY kind"
                )
            },
            "note": (
                "score_arithmetic_matches_stored rebuilds each stored score from the "
                "Python features with only the entity component swapped for the "
                "app's asset_entity kinds. A share near 1.0 means the two scorers "
                "agree exactly and the visible gap is entity detection alone."
            ),
        }

        stored_band_counts = {name: 0 for name in CLASSES}
        for position in stored_index:
            stored_band_counts[verdicts[position]] += 1
        stored_bands = {
            "assets": len(stored),
            "counts": stored_band_counts,
            "rates": {
                name: round(stored_band_counts[name] / len(stored), 4) for name in CLASSES
            } if stored else {},
        }

        feature_keys = (
            "line_count", "avg_line_length", "coverage", "coverage_estimated",
            "repetition_ratio", "dominant_line_share", "status_share",
            "keyboard_share", "settings_share", "chrome_share", "entity_types",
        )
        distributions = {
            key: describe([row[key] for row in signals]) for key in feature_keys
        }

        band_counts = {name: verdicts.count(name) for name in CLASSES}
        band_rates = {name: round(band_counts[name] / len(scores), 4) for name in CLASSES}

        # Parity with the Swift port's stored scores (same rules, same lines).
        deltas = [abs(mine - theirs) for mine, theirs in stored]
        signed = [mine - theirs for mine, theirs in stored]
        exact = sum(1 for delta in deltas if delta <= 0.0005)
        parity = {
            "assets_stored": len(stored),
            "assets_unstored": len(scores) - len(stored),
            "mean_abs_delta": round(statistics.mean(deltas), 6) if deltas else 0.0,
            "mean_signed_delta_python_minus_swift": round(statistics.mean(signed), 6)
            if signed else 0.0,
            "p95_abs_delta": round(_percentile(deltas, 0.95), 6) if deltas else 0.0,
            "max_abs_delta": round(max(deltas), 6) if deltas else 0.0,
            "exact_share": round(exact / len(deltas), 4) if deltas else 0.0,
            "verdict_agreement": round(
                sum(
                    1 for (mine, theirs) in stored
                    if verdict_at(mine, usefulness.KEEP_THRESHOLD, usefulness.DISCARD_THRESHOLD)
                    == verdict_at(theirs, usefulness.KEEP_THRESHOLD, usefulness.DISCARD_THRESHOLD)
                ) / len(stored), 4
            ) if stored else 0.0,
        }

        # Structural proxies (layout-only, disclosed as proxies).
        thin = [
            index for index, row in enumerate(signals)
            if row["line_count"] <= THIN_MAX_LINES and row["coverage"] < THIN_MAX_COVERAGE
        ]
        substantive = [
            index for index, row in enumerate(signals)
            if row["line_count"] >= SUBSTANTIVE_MIN_LINES
            and row["coverage"] >= SUBSTANTIVE_MIN_COVERAGE
        ]
        middle = [
            index for index in range(len(scores))
            if index not in set(thin) and index not in set(substantive)
        ]

        def shares(indices: list[int]) -> dict[str, int]:
            counts = {name: 0 for name in CLASSES}
            for index in indices:
                counts[verdicts[index]] += 1
            return counts

        crosstab = {
            "line_count_bins": {},
            "coverage_bins": {},
            "entity_present": {
                "yes": shares([index for index, flag in enumerate(has_entity) if flag]),
                "no": shares([index for index, flag in enumerate(has_entity) if not flag]),
                "assets_yes": sum(1 for flag in has_entity if flag),
                "assets_no": sum(1 for flag in has_entity if not flag),
            },
        }
        for label, low_high in zip(LINE_BIN_LABELS, LINE_BINS):
            indices = [
                index for index, row in enumerate(signals)
                if _bin_index(row["line_count"], LINE_BINS) == LINE_BIN_LABELS.index(label)
            ]
            crosstab["line_count_bins"][label] = shares(indices)
        for label in COVERAGE_BIN_LABELS:
            position = COVERAGE_BIN_LABELS.index(label)
            indices = [
                index for index, row in enumerate(signals)
                if _bin_index(row["coverage"], COVERAGE_BINS) == position
            ]
            crosstab["coverage_bins"][label] = shares(indices)

        pool: dict[str, list[float]] = {}
        for index, row in enumerate(signals):
            if row["coverage_estimated"] > 0:
                continue  # coverage fallback; excluded from coverage proxy AUC
            pool.setdefault(verdicts[index], []).append(scores[index])

        auc_report = {
            "substantive_vs_thin": {
                "auc": round(auc(
                    [scores[index] for index in substantive],
                    [scores[index] for index in thin],
                ), 4),
                "positives": len(substantive),
                "negatives": len(thin),
            },
            "entity_present_vs_absent": {
                "auc": round(auc(
                    [scores[index] for index, flag in enumerate(has_entity) if flag],
                    [scores[index] for index, flag in enumerate(has_entity) if not flag],
                ), 4),
                "positives": sum(1 for flag in has_entity if flag),
                "negatives": sum(1 for flag in has_entity if not flag),
            },
            "note": (
                "Proxies only: no human labels exist on this corpus "
                "(asset_decision is empty). AUC here measures whether the score "
                "rank-separates layout heuristics, not ground-truth usefulness."
            ),
        }

        def sweep_row(keep: float, discard: float) -> dict[str, object]:
            counts = {name: 0 for name in CLASSES}
            for score in scores:
                counts[verdict_at(score, keep, discard)] += 1
            substantive_discard = sum(
                1 for index in substantive if verdict_at(scores[index], keep, discard) == "discard"
            )
            entity_discard = sum(
                1 for index, flag in enumerate(has_entity)
                if flag and verdict_at(scores[index], keep, discard) == "discard"
            )
            thin_keep = sum(
                1 for index in thin if verdict_at(scores[index], keep, discard) == "keep"
            )
            thin_discard = sum(
                1 for index in thin if verdict_at(scores[index], keep, discard) == "discard"
            )
            return {
                "keep": keep,
                "discard": discard,
                "counts": counts,
                "rates": {name: round(counts[name] / len(scores), 4) for name in CLASSES},
                "substantive_in_discard": substantive_discard,
                "substantive_discard_rate": round(substantive_discard / len(substantive), 4)
                if substantive else 0.0,
                "entity_in_discard": entity_discard,
                "entity_discard_rate": round(entity_discard / crosstab["entity_present"]["assets_yes"], 4)
                if crosstab["entity_present"]["assets_yes"] else 0.0,
                "thin_in_keep": thin_keep,
                "thin_keep_rate": round(thin_keep / len(thin), 4) if thin else 0.0,
                "thin_in_discard": thin_discard,
                "thin_discard_rate": round(thin_discard / len(thin), 4) if thin else 0.0,
            }

        sweep = [
            sweep_row(keep, discard)
            for keep in (0.60, 0.65, 0.70, 0.75, 0.80)
            for discard in (0.10, 0.20, 0.25, 0.30, 0.35, 0.40)
        ]

        histogram = [0] * 20
        for score in scores:
            histogram[min(19, int(score * 20))] += 1

        entity_kinds = {
            row[0]: row[1]
            for row in connection.execute(
                "SELECT kind, COUNT(*) FROM asset_entity GROUP BY kind ORDER BY kind"
            )
        }
        entity_assets_by_kind = {
            row[0]: row[1]
            for row in connection.execute(
                "SELECT kind, COUNT(DISTINCT asset_id) FROM asset_entity GROUP BY kind ORDER BY kind"
            )
        }
        value_shapes: dict[str, dict[str, int]] = {}
        date_rows: dict[str, list[str]] = {}
        for kind, value, asset_id in connection.execute(
            "SELECT kind, value, asset_id FROM asset_entity"
        ):
            bucket = classify_value(kind, value or "")
            value_shapes.setdefault(kind, {})
            value_shapes[kind][bucket] = value_shapes[kind].get(bucket, 0) + 1
            if kind == "date":
                date_rows.setdefault(asset_id, []).append(bucket)
        date_assets = len(date_rows)
        without_calendar = sum(
            1 for buckets in date_rows.values() if "calendar_date" not in buckets
        )
        entity_shapes = {
            "value_shapes_by_kind": {
                kind: dict(sorted(rows.items(), key=lambda item: (-item[1], item[0])))
                for kind, rows in sorted(value_shapes.items())
            },
            "date_assets_without_calendar_shape": {
                "assets": date_assets,
                "without_calendar_date": without_calendar,
                "share": round(without_calendar / date_assets, 4) if date_assets else 0.0,
            },
            "note": (
                "Buckets are closed-vocabulary value shapes, never values. A "
                "date row with a colon is a time of day (for example a status-bar "
                "clock or a message timestamp), not a calendar date."
            ),
        }

        reason_counts: dict[str, int] = {}
        reason_by_band: dict[str, dict[str, int]] = {name: {} for name in CLASSES}
        for verdict, row in zip(verdicts, reasons):
            for reason in row:
                reason_counts[reason] = reason_counts.get(reason, 0) + 1
                if verdict in CLASSES:
                    reason_by_band[verdict][reason] = reason_by_band[verdict].get(reason, 0) + 1

        result: dict[str, object] = {
            "config": {
                "assets": len(scores),
                "lines_in_db": total_lines,
                "keep_threshold": usefulness.KEEP_THRESHOLD,
                "discard_threshold": usefulness.DISCARD_THRESHOLD,
                "proxy_definitions": {
                    "thin": f"content lines <= {THIN_MAX_LINES} and coverage < {THIN_MAX_COVERAGE}",
                    "substantive": (
                        f"content lines >= {SUBSTANTIVE_MIN_LINES} and coverage >= "
                        f"{SUBSTANTIVE_MIN_COVERAGE}"
                    ),
                },
            },
            "asset_shapes": {
                "without_lines": sum(1 for row in signals if row["line_count"] == 0),
                "with_lines": sum(1 for row in signals if row["line_count"] > 0),
            },
            "runtime_ms": {
                "total": round(sum(runtimes), 3),
                "mean": round(statistics.mean(runtimes), 3),
                "p95": round(_percentile(runtimes, 0.95), 3),
                "max": round(max(runtimes), 3),
            },
            "feature_distributions": distributions,
            "score_histogram_005": histogram,
            "entity_index": {
                "rows_by_kind": entity_kinds,
                "assets_by_kind": entity_assets_by_kind,
                "assets_with_any_entity": len(entity_ids),
            },
            "entity_value_shapes": entity_shapes,
            "bands_v1": {"counts": band_counts, "rates": band_rates},
            "bands_v1_stored_subset": stored_bands,
            "parity_swift_port": parity,
            "parity_components": parity_components,
            "crosstab": crosstab,
            "proxy_classes": {
                "thin": len(thin), "middle": len(middle), "substantive": len(substantive),
                "verdicts": {
                    "thin": shares(thin), "middle": shares(middle),
                    "substantive": shares(substantive),
                },
            },
            "auc": auc_report,
            "sweep": sweep,
            "reasons": {
                "overall": dict(sorted(reason_counts.items(), key=lambda item: (-item[1], item[0]))),
                "by_band": reason_by_band,
            },
        }

        _require_scratch(args.out, "report")
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"wrote {args.out} assets={len(scores)} lines={total_lines}")
        return 0
    finally:
        connection.close()


if __name__ == "__main__":
    raise SystemExit(main())
