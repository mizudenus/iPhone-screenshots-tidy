#!/usr/bin/env python3
"""Evaluate the Phase 2 usefulness rules against local hand labels.

Runs, read-only, over the Phase 0 OCR index and reports:

* per-class precision/recall/F1 (keep / discard / review), macro-F1, accuracy,
  and the confusion matrix;
* score distribution overall and per true class, plus reason fire rates;
* runtime per asset (mean, p95, max);
* entity-extraction precision proxies for url / email / phone / date / amount,
  using an independent strict validator and cross-engine agreement.

Aggregate only. OCR text, filenames, and per-asset scores are never printed.
Labels live in a gitignored ``.scratch/`` file; the tool refuses to write labels
or reports elsewhere inside the repo.

Usage (from the repository root):
    .venv/bin/python -m benchmarks.usefulness.label_helper     # fingerprints
    .venv/bin/python -m benchmarks.usefulness.label_helper --assign A01=keep ...
    .venv/bin/python -m benchmarks.usefulness.evaluate

Exit status: 0 on a completed run (including "labels missing, metrics skipped");
2 on missing input; 3 if labels exist but reference unknown assets.
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import statistics
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

from . import entities, entity_fixtures, usefulness
from .label_helper import default_db_path, default_labels_path

REPO_ROOT = Path(__file__).resolve().parents[2]
CLASSES = ("keep", "review", "discard")
FINGERPRINT_KEYS = (
    "line_count",
    "avg_line_length",
    "coverage",
    "repetition_ratio",
    "status_share",
    "keyboard_share",
    "settings_share",
    "chrome_share",
    "entity_types",
)


@dataclass(frozen=True)
class Line:
    text: str
    bbox: tuple[float, float, float, float] | None
    confidence: float


def default_out_path() -> Path:
    return REPO_ROOT / ".scratch" / "usefulness" / "report.json"


def _require_scratch(path: Path, what: str) -> None:
    resolved = path.expanduser().resolve()
    if resolved.is_relative_to(REPO_ROOT) and ".scratch" not in resolved.parts:
        raise SystemExit(
            f"refusing to write {what} outside a .scratch/ directory "
            "(labels and reports must never be tracked)"
        )


def load_lines(
    connection: sqlite3.Connection, asset_id: str, engine: str, variant: str
) -> list[Line]:
    rows = connection.execute(
        """
        SELECT text, bbox, confidence FROM ocr_line
        WHERE asset_id=? AND engine=? AND variant=?
        ORDER BY line_index
        """,
        (asset_id, engine, variant),
    ).fetchall()
    lines: list[Line] = []
    for text, bbox, confidence in rows:
        box = tuple(json.loads(bbox)) if bbox else None
        lines.append(Line(text=text or "", bbox=box, confidence=confidence or 0.0))
    return lines


def asset_ids(connection: sqlite3.Connection) -> list[str]:
    return [row[0] for row in connection.execute("SELECT id FROM asset ORDER BY id")]


# --------------------------------------------------------------------------- #
# Metrics
# --------------------------------------------------------------------------- #


def classification_metrics(
    truth: list[str], predicted: list[str]
) -> dict[str, object]:
    matrix = {t: {p: 0 for p in CLASSES} for t in CLASSES}
    for actual, guess in zip(truth, predicted):
        matrix[actual][guess] += 1

    per_class: dict[str, dict[str, float]] = {}
    for name in CLASSES:
        tp = matrix[name][name]
        fp = sum(matrix[other][name] for other in CLASSES if other != name)
        fn = sum(matrix[name][other] for other in CLASSES if other != name)
        precision = tp / (tp + fp) if tp + fp else 0.0
        recall = tp / (tp + fn) if tp + fn else 0.0
        f1 = (2 * precision * recall / (precision + recall)) if precision + recall else 0.0
        per_class[name] = {
            "precision": round(precision, 4),
            "recall": round(recall, 4),
            "f1": round(f1, 4),
            "support": tp + fn,
        }

    total = len(truth)
    correct = sum(matrix[name][name] for name in CLASSES)
    macro_f1 = sum(per_class[name]["f1"] for name in CLASSES) / len(CLASSES)
    return {
        "per_class": per_class,
        "macro_f1": round(macro_f1, 4),
        "accuracy": round((correct / total) if total else 0.0, 4),
        "support": total,
        "matrix": matrix,
    }


def _percentile(values: list[float], fraction: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]


def score_report(
    truth: list[str], labelled_scores: list[float], all_scores: list[float]
) -> dict[str, object]:
    histogram = [0] * 10
    for score in all_scores:
        histogram[min(9, int(score * 10))] += 1
    by_class: dict[str, dict[str, float]] = {}
    for name in CLASSES:
        values = [score for label, score in zip(truth, labelled_scores) if label == name]
        if not values:
            by_class[name] = {"n": 0}
            continue
        by_class[name] = {
            "n": len(values),
            "min": round(min(values), 3),
            "median": round(statistics.median(values), 3),
            "max": round(max(values), 3),
        }
    return {
        "overall_min": round(min(all_scores), 3) if all_scores else 0.0,
        "overall_max": round(max(all_scores), 3) if all_scores else 0.0,
        "histogram": histogram,
        "by_class": by_class,
    }


def reason_report(assessments: list[usefulness.Assessment]) -> dict[str, int]:
    counts: dict[str, int] = {}
    for assessment in assessments:
        for reason in assessment.reasons:
            counts[reason] = counts.get(reason, 0) + 1
    return dict(sorted(counts.items(), key=lambda item: (-item[1], item[0])))


def signal_means(
    assessments: list[usefulness.Assessment], truth: list[str]
) -> dict[str, dict[str, float]]:
    result: dict[str, dict[str, float]] = {}
    for name in CLASSES:
        rows = [
            assessment.signals
            for assessment, label in zip(assessments, truth)
            if label == name
        ]
        if not rows:
            continue
        result[name] = {
            key: round(sum(row[key] for row in rows) / len(rows), 3)
            for key in FINGERPRINT_KEYS
        }
    return result


# --------------------------------------------------------------------------- #
# Entity extraction
# --------------------------------------------------------------------------- #


def _match_entities(
    kind: str, left: Iterable[str], right: Iterable[str]
) -> int:
    """Count canonical matches between two engines for one kind."""
    remaining = list(right)
    confirmed = 0
    for canonical in left:
        for index, other in enumerate(remaining):
            if entities.same_entity(kind, canonical, other):
                confirmed += 1
                remaining.pop(index)
                break
    return confirmed


def entity_report(
    connection: sqlite3.Connection,
    ids: list[str],
    engine: str,
    variant: str,
    other_engine: str,
    other_variant: str,
) -> dict[str, object]:
    stats: dict[str, dict[str, float]] = {
        kind: {
            "candidates": 0,
            "valid": 0,
            "cross_confirmed": 0,
            "other_valid": 0,
            "union": 0,
        }
        for kind in entities.KINDS
    }

    for asset_id in ids:
        texts = "\n".join(
            line.text for line in load_lines(connection, asset_id, engine, variant)
        )
        other_texts = "\n".join(
            line.text
            for line in load_lines(connection, asset_id, other_engine, other_variant)
        )
        hits = entities.extract(texts)
        other_hits = entities.extract(other_texts)
        for kind in entities.KINDS:
            candidates = [hit for hit in hits if hit.kind == kind]
            valid = [hit for hit in candidates if hit.valid]
            other_valid = [hit for hit in other_hits if hit.kind == kind and hit.valid]
            left = [hit.canonical for hit in valid]
            right = [hit.canonical for hit in other_valid]
            confirmed = _match_entities(kind, left, right)
            stats[kind]["candidates"] += len(candidates)
            stats[kind]["valid"] += len(valid)
            stats[kind]["other_valid"] += len(right)
            stats[kind]["cross_confirmed"] += confirmed
            stats[kind]["union"] += len(left) + len(right) - confirmed

    report: dict[str, object] = {}
    for kind, row in stats.items():
        candidates = row["candidates"]
        valid = row["valid"]
        confirmed = row["cross_confirmed"]
        union = row["union"]
        report[kind] = {
            "candidates": int(candidates),
            "valid": int(valid),
            "validator_precision": round(valid / candidates, 4) if candidates else 0.0,
            "cross_precision": round(confirmed / valid, 4) if valid else 0.0,
            "recall_proxy": round(confirmed / row["other_valid"], 4)
            if row["other_valid"]
            else 0.0,
            "jaccard": round(confirmed / union, 4) if union else 0.0,
        }
    return report


# --------------------------------------------------------------------------- #
# Synthetic entity fixtures
# --------------------------------------------------------------------------- #


def fixture_report() -> dict[str, object]:
    """Precision/recall of extraction+validation on the fixed fixture suite."""
    expected_counts = {kind: 0 for kind in entities.KINDS}
    per_kind = {
        kind: {"tp": 0, "fp": 0, "fn": 0} for kind in entities.KINDS
    }
    rejected = 0
    for case in entity_fixtures.CASES:
        for kind, _ in case.expected:
            expected_counts[kind] += 1
        hits = entities.extract(case.text)
        got = [(hit.kind, hit.canonical) for hit in hits if hit.valid]
        rejected += sum(1 for hit in hits if not hit.valid)
        remaining = list(case.expected)
        for item in got:
            if item in remaining:
                remaining.remove(item)
            else:
                per_kind[item[0]]["fp"] += 1
        for kind, _ in remaining:
            per_kind[kind]["fn"] += 1

    totals = {"tp": 0, "fp": 0, "fn": 0}
    for kind, counts in per_kind.items():
        counts["tp"] = expected_counts[kind] - counts["fn"]
        totals["tp"] += counts["tp"]
        totals["fp"] += counts["fp"]
        totals["fn"] += counts["fn"]

    def scores(counts: dict[str, int]) -> dict[str, float]:
        tp, fp, fn = counts["tp"], counts["fp"], counts["fn"]
        precision = tp / (tp + fp) if tp + fp else 0.0
        recall = tp / (tp + fn) if tp + fn else 0.0
        f1 = (2 * precision * recall / (precision + recall)) if precision + recall else 0.0
        return {
            "precision": round(precision, 4),
            "recall": round(recall, 4),
            "f1": round(f1, 4),
            "tp": tp,
            "fp": fp,
            "fn": fn,
        }

    return {
        "cases": len(entity_fixtures.CASES),
        "rejected_candidates": rejected,
        "per_kind": {kind: scores(counts) for kind, counts in per_kind.items()},
        "micro": scores(totals),
    }


# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #


def _fmt(value: float, width: int = 7, digits: int = 3) -> str:
    return f"{value:>{width}.{digits}f}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--db", type=Path, default=default_db_path())
    parser.add_argument("--engine", default="vision")
    parser.add_argument("--variant", default="raw")
    parser.add_argument("--other-engine", default="rapidocr")
    parser.add_argument("--other-variant", default="raw")
    parser.add_argument("--labels", type=Path, default=default_labels_path())
    parser.add_argument("--out", type=Path, default=default_out_path())
    parser.add_argument("--limit", type=int, default=0, help="cap assets (0 = all)")
    parser.add_argument(
        "--json", action="store_true", help="print the aggregate JSON instead of tables"
    )
    parser.add_argument(
        "--no-fixtures",
        action="store_true",
        help="skip the synthetic entity fixture suite",
    )
    args = parser.parse_args(argv)

    db_path = args.db.expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2

    labels: dict[str, str] = {}
    labels_path = args.labels.expanduser().resolve()
    if labels_path.exists():
        raw = json.loads(labels_path.read_text(encoding="utf-8"))
        labels = {str(key): str(value) for key, value in raw.items()}
        invalid = sorted({value for value in labels.values() if value not in CLASSES})
        if invalid:
            print(f"labels contain invalid classes: {invalid}", file=sys.stderr)
            return 2

    connection = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        ids = asset_ids(connection)
        if not ids:
            print("no assets in index", file=sys.stderr)
            return 2
        if args.limit:
            ids = ids[: args.limit]

        unknown = [asset_id for asset_id in labels if asset_id not in set(ids)]
        if labels and unknown:
            print(
                f"labels reference {len(unknown)} asset(s) absent from this index",
                file=sys.stderr,
            )
            return 3

        assessments: list[usefulness.Assessment] = []
        runtimes: list[float] = []
        scored: list[str] = []
        for asset_id in ids:
            lines = load_lines(connection, asset_id, args.engine, args.variant)
            started = time.perf_counter()
            assessment = usefulness.assess(lines)
            runtimes.append((time.perf_counter() - started) * 1000.0)
            assessments.append(assessment)
            scored.append(asset_id)

        labelled = [(asset_id, labels[asset_id]) for asset_id in scored if asset_id in labels]
        truth = [value for _, value in labelled]
        predicted = [
            assessment.verdict
            for assessment, asset_id in zip(assessments, scored)
            if asset_id in labels
        ]
        selected_scores = [
            assessment.score
            for assessment, asset_id in zip(assessments, scored)
            if asset_id in labels
        ]
        entity_metrics = entity_report(
            connection,
            scored,
            args.engine,
            args.variant,
            args.other_engine,
            args.other_variant,
        )
        fixtures = None if args.no_fixtures else fixture_report()

        result: dict[str, object] = {
            "config": {
                "engine": args.engine,
                "variant": args.variant,
                "other_engine": args.other_engine,
                "other_variant": args.other_variant,
                "assets": len(scored),
                "labelled": len(labelled),
                "keep_threshold": usefulness.KEEP_THRESHOLD,
                "discard_threshold": usefulness.DISCARD_THRESHOLD,
            },
            "runtime_ms": {
                "total": round(sum(runtimes), 3),
                "mean": round(statistics.mean(runtimes), 3) if runtimes else 0.0,
                "p95": round(_percentile(runtimes, 0.95), 3),
                "max": round(max(runtimes), 3) if runtimes else 0.0,
            },
            "score_distribution": score_report(
                truth, selected_scores, [assessment.score for assessment in assessments]
            ),
            "reasons": reason_report(assessments),
            "entities": entity_metrics,
            "entity_fixtures": fixtures,
        }
        if labelled:
            labelled_assessments = [
                assessment
                for assessment, asset_id in zip(assessments, scored)
                if asset_id in labels
            ]
            result["classification"] = classification_metrics(truth, predicted)
            result["signal_means"] = signal_means(labelled_assessments, truth)
            result["verdict_counts"] = {
                name: sum(1 for value in predicted if value == name) for name in CLASSES
            }

        _require_scratch(args.out, "report")
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(
            json.dumps(result, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )

        if args.json:
            print(json.dumps(result, indent=2, sort_keys=True))
            return 0

        config = result["config"]
        print(
            f"assets={config['assets']} labelled={config['labelled']} "
            f"engine={config['engine']}/{config['variant']} "
            f"keep>={config['keep_threshold']} discard<={config['discard_threshold']}"
        )
        runtime = result["runtime_ms"]
        print(
            f"runtime_ms total={runtime['total']:.3f} mean={runtime['mean']:.3f} "
            f"p95={runtime['p95']:.3f} max={runtime['max']:.3f}"
        )

        print("\nscore histogram (bin: count)")
        histogram = result["score_distribution"]["histogram"]
        for index, count in enumerate(histogram):
            print(f"  {index / 10:.1f}-{(index + 1) / 10:.1f}: {count}")

        if labelled:
            classification = result["classification"]
            print("\nper-class metrics")
            print(f"  {'class':<8}{'prec':>8}{'recall':>8}{'f1':>8}{'n':>6}")
            for name in CLASSES:
                row = classification["per_class"][name]
                print(
                    f"  {name:<8}{_fmt(row['precision'], 8, 3)}"
                    f"{_fmt(row['recall'], 8, 3)}{_fmt(row['f1'], 8, 3)}"
                    f"{row['support']:>6}"
                )
            print(
                f"  macro_f1={classification['macro_f1']:.3f} "
                f"accuracy={classification['accuracy']:.3f}"
            )
            print("\nconfusion (rows=true, cols=pred: keep review discard)")
            for actual in CLASSES:
                row = classification["matrix"][actual]
                print(
                    f"  {actual:<8}{row['keep']:>6}{row['review']:>7}{row['discard']:>9}"
                )
            print("\nscore range by true class")
            for name in CLASSES:
                row = result["score_distribution"]["by_class"][name]
                if row.get("n"):
                    print(
                        f"  {name:<8}n={row['n']:<3} "
                        f"min={row['min']:.3f} median={row['median']:.3f} max={row['max']:.3f}"
                    )
            print("\nreason fire rates (assets)")
            for reason, count in result["reasons"].items():
                print(f"  {reason:<42}{count:>4}")
        else:
            print(
                "\nlabels missing: class metrics skipped. "
                "Run label_helper, then --assign, then re-run."
            )

        print("\nentity extraction (engine vs strict validator + other engine)")
        print(
            f"  {'kind':<8}{'cand':>6}{'valid':>7}{'validP':>8}"
            f"{'crossP':>8}{'recallP':>9}{'jaccard':>9}"
        )
        for kind in entities.KINDS:
            row = entity_metrics[kind]
            print(
                f"  {kind:<8}{row['candidates']:>6}{row['valid']:>7}"
                f"{_fmt(row['validator_precision'], 8, 3)}"
                f"{_fmt(row['cross_precision'], 8, 3)}"
                f"{_fmt(row['recall_proxy'], 9, 3)}"
                f"{_fmt(row['jaccard'], 9, 3)}"
            )
        if not any(row["candidates"] for row in entity_metrics.values()):
            print("  note: no entity candidates in this corpus; see fixtures below")

        if fixtures:
            print(
                f"\nentity fixtures (synthetic, cases={fixtures['cases']}, "
                f"validator_rejections={fixtures['rejected_candidates']})"
            )
            print(
                f"  {'kind':<8}{'prec':>8}{'recall':>8}{'f1':>8}"
                f"{'tp':>4}{'fp':>4}{'fn':>4}"
            )
            for kind in entities.KINDS:
                row = fixtures["per_kind"][kind]
                print(
                    f"  {kind:<8}{_fmt(row['precision'], 8, 3)}"
                    f"{_fmt(row['recall'], 8, 3)}{_fmt(row['f1'], 8, 3)}"
                    f"{row['tp']:>4}{row['fp']:>4}{row['fn']:>4}"
                )
            micro = fixtures["micro"]
            print(
                f"  micro   {_fmt(micro['precision'], 8, 3)}"
                f"{_fmt(micro['recall'], 8, 3)}{_fmt(micro['f1'], 8, 3)}"
                f"{micro['tp']:>4}{micro['fp']:>4}{micro['fn']:>4}"
            )
        return 0
    finally:
        connection.close()


if __name__ == "__main__":
    raise SystemExit(main())
