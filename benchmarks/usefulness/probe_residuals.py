#!/usr/bin/env python3
"""Measure the two entity residuals on a synthetic probe set (no device data).

Compares three candidate generators on the fixed lines in ``probe_lines.json``:

* ``ref``   - the Python reference in ``benchmarks/usefulness/entities.py``
* ``port``  - the real iOS port (``ios/ScreenshotVault/Data/EntityExtractor.swift``)
              run through the Swift probe in ``probe_detector.swift``
* ``rule``  - a proposed candidate-generation rule, applies only to the
              detector candidates the port already sees

Everything is synthetic and deterministic. Nothing here reads the vault, Photos,
OCR output, or any device state. Line text is fixture text authored in the JSON.

Usage (repository root):

    swiftc -O ios/ScreenshotVault/Data/EntityExtractor.swift \
        benchmarks/usefulness/probe_detector.swift -o /tmp/probe_detector
    .venv/bin/python -m benchmarks.usefulness.probe_residuals \
        --probe /tmp/probe_detector --json .scratch/usefulness/residuals.json
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

from . import entities

HERE = Path(__file__).resolve().parent
PROBE_LINES = HERE / "probe_lines.json"


def run_port(probe: Path) -> list[dict]:
    output = subprocess.run(
        [str(probe), str(PROBE_LINES)], check=True, capture_output=True, text=True
    ).stdout
    return [json.loads(line) for line in output.splitlines() if line.strip()]


def digits(text: str) -> str:
    return re.sub(r"\D", "", text)


def rule_phone_ten_plus(text: str) -> bool:
    """Proposed rule R1: `+` prefix and 7-15 digits, else >=10 digits with structure."""
    count = len(digits(text))
    if not (7 <= count <= 15):
        return False
    if text.startswith("+") and count >= 7:
        return True
    return count >= 10 and bool(re.search(r"[+\-().\s]", text))


_R2_SHAPE = re.compile(r"\(?\d{3,4}\)?[\s.\-]\d{3}[\s.\-]\d{4}")


def rule_phone_reference_shape(text: str) -> bool:
    """Proposed rule R2: exact reference shapes (`+` prefix, or 3-4/3/4 grouping)."""
    count = len(digits(text))
    if not (7 <= count <= 15):
        return False
    if text.startswith("+") and count >= 7:
        return True
    return _R2_SHAPE.fullmatch(text) is not None


def proposed_date_source(text: str) -> list[str]:
    """Proposed date source: the reference's regexes, not the detector span."""
    found: list[str] = []
    for pattern in (entities._DATE_MONTH, entities._DATE_NUMERIC):
        for match in pattern.finditer(text):
            if entities._valid_date(match.group(0)) is not None:
                found.append(match.group(0))
    return found


def reference(text: str) -> dict:
    hits = [hit for hit in entities.extract(text) if hit.valid]
    return {
        "date": [hit.raw for hit in hits if hit.kind == "date"],
        "phone": [hit.raw for hit in hits if hit.kind == "phone"],
    }


def port_kinds(row: dict) -> dict:
    out = {"date": [], "phone": []}
    for item in row["port"]:
        kind, _, value = item.partition(":")
        if kind in out:
            out[kind].append(value)
    return out


def date_mechanism(row: dict) -> str:
    raws = row["det_date_raw"]
    if not raws:
        return "detector_no_match"
    if any(":" in raw for raw in raws):
        return "detector_span_includes_time"
    if any(row["det_date_leading_prose"]):
        return "detector_span_includes_words"
    return "validator_rejected"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--probe", type=Path, required=True, help="compiled Swift probe")
    parser.add_argument("--json", type=Path, default=None, help="write aggregates here")
    args = parser.parse_args(argv)

    rows = run_port(args.probe)
    cases = json.loads(PROBE_LINES.read_text(encoding="utf-8"))["lines"]
    if len(rows) != len(cases):
        print("probe/case count mismatch", file=sys.stderr)
        return 2

    totals = {
        "lines": len(cases),
        "date_ref": 0, "date_port": 0, "date_both": 0,
        "date_ref_only": 0, "date_port_only": 0,
        "date_rule": 0, "date_sim": 0, "date_sim_only": 0, "date_sim_missing": 0,
        "phone_ref": 0, "phone_port": 0, "phone_both": 0,
        "phone_ref_only": 0, "phone_port_only": 0,
        "phone_r1": 0, "phone_r2": 0, "phone_sim": 0,
        "phone_sim_only": 0, "phone_sim_missing": 0,
        "negatives": 0, "negative_port_fp": 0, "negative_sim_fp": 0,
    }
    mechanisms: dict[str, int] = {}
    detail: list[dict] = []
    phone_shapes: dict[str, dict[str, int]] = {}

    for case, row in zip(cases, rows, strict=True):
        text = case["text"]
        ref = reference(text)
        port = port_kinds(row)
        proposed_dates = proposed_date_source(text)
        sim_date = row.get("sim_date", [])
        sim_phone = row.get("sim_phone", [])

        if ref["date"]:
            totals["date_ref"] += 1
        if port["date"]:
            totals["date_port"] += 1
        if proposed_dates:
            totals["date_rule"] += 1
        if sim_date:
            totals["date_sim"] += 1
        if sim_date and not ref["date"]:
            totals["date_sim_only"] += 1
        if ref["date"] and not sim_date:
            totals["date_sim_missing"] += 1
        if ref["date"] and port["date"]:
            totals["date_both"] += 1
        if ref["date"] and not port["date"]:
            totals["date_ref_only"] += 1
            key = date_mechanism(row)
            mechanisms[key] = mechanisms.get(key, 0) + 1
        if port["date"] and not ref["date"]:
            totals["date_port_only"] += 1

        if ref["phone"]:
            totals["phone_ref"] += 1
        if port["phone"]:
            totals["phone_port"] += 1
        if sim_phone:
            totals["phone_sim"] += 1
        if sim_phone and not ref["phone"]:
            totals["phone_sim_only"] += 1
        if ref["phone"] and not sim_phone:
            totals["phone_sim_missing"] += 1
        if ref["phone"] and port["phone"]:
            totals["phone_both"] += 1
        if ref["phone"] and not port["phone"]:
            totals["phone_ref_only"] += 1
        if port["phone"] and not ref["phone"]:
            totals["phone_port_only"] += 1

        for raw in row["det_phone_raw"]:
            count = len(digits(raw))
            # Bucket by what the reference *generates*, not what its validator
            # would accept: the residual is a candidate-generation gap.
            generated = entities._PHONE.fullmatch(raw) is not None
            bucket = "ref_generated" if generated else "ref_never_generates"
            shape = phone_shapes.setdefault(
                f"{count}_digits/{bucket}", {"candidates": 0, "r1_accepts": 0, "r2_accepts": 0}
            )
            shape["candidates"] += 1
            shape["r1_accepts"] += int(rule_phone_ten_plus(raw))
            shape["r2_accepts"] += int(rule_phone_reference_shape(raw))

        if any(rule_phone_ten_plus(raw) for raw in row["det_phone_raw"]):
            totals["phone_r1"] += 1
        if any(rule_phone_reference_shape(raw) for raw in row["det_phone_raw"]):
            totals["phone_r2"] += 1

        if case["group"] == "negative":
            totals["negatives"] += 1
            if port["date"] or port["phone"]:
                totals["negative_port_fp"] += 1
            if sim_date or sim_phone:
                totals["negative_sim_fp"] += 1

        detail.append({
            "i": row["i"], "group": case["group"], "text": text,
            "ref_date": len(ref["date"]), "port_date": len(port["date"]),
            "rule_date": len(proposed_dates), "sim_date": len(sim_date),
            "ref_phone": len(ref["phone"]), "port_phone": len(port["phone"]),
            "sim_phone": len(sim_phone), "det_phone": row["det_phone_raw"],
        })

    report = {"totals": totals, "date_mechanisms": mechanisms,
              "phone_candidate_shapes": phone_shapes, "detail": detail}

    print("group  ref_date port_date rule sim_date ref_phone port_phone sim_phone  text")
    for item in detail:
        print(
            f"{item['group'][:6]:6} {item['ref_date']:8} {item['port_date']:9} "
            f"{item['rule_date']:4} {item['sim_date']:8} {item['ref_phone']:9} "
            f"{item['port_phone']:10} {item['sim_phone']:9}  {item['text']}"
        )
    print()
    print(json.dumps({"totals": totals, "date_mechanisms": mechanisms,
                      "phone_candidate_shapes": phone_shapes}, indent=2, sort_keys=True))

    if args.json:
        args.json.parent.mkdir(parents=True, exist_ok=True)
        args.json.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(f"wrote {args.json}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
