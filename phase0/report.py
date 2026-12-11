from __future__ import annotations

import csv
import html
import json
import sqlite3
from datetime import datetime
from pathlib import Path

from .db import fetch_assets, fetch_runs, list_engine_variants
from .search import duolingo_gate, search_with_timing


def build_report(
    connection: sqlite3.Connection,
    samples_root: Path,
    db_path: Path,
    queries: list[dict],
    duolingo_term: str = "duolingo",
) -> dict:
    assets = fetch_assets(connection)
    runs = fetch_runs(connection)
    variants = list_engine_variants(connection)
    gate = duolingo_gate(connection, duolingo_term)

    summaries = []
    for engine, variant in variants:
        variant_runs = [
            row
            for row in runs
            if row["engine"] == engine and row["variant"] == variant
        ]
        successful = [row for row in variant_runs if row["error"] is None]
        confidences = [
            row["confidence"]
            for row in successful
            if row["confidence"] is not None
        ]
        summaries.append(
            {
                "engine": engine,
                "variant": variant,
                "assets": len(variant_runs),
                "successful": len(successful),
                "failed": len(variant_runs) - len(successful),
                "avg_latency_ms": _average(
                    [row["latency_ms"] for row in variant_runs]
                ),
                "avg_lines": _average([row["line_count"] for row in successful]),
                "avg_confidence": _average(confidences),
                "ocr_duolingo": sum(
                    1
                    for row in successful
                    if duolingo_term in (row["text"] or "").casefold()
                ),
            }
        )

    query_results = []
    for query_spec in queries:
        query_text = str(query_spec["query"])
        expected_group = query_spec.get("expected_group")
        expected_assets = (
            [asset for asset in assets if asset["group_name"].casefold() == expected_group.casefold()]
            if expected_group
            else []
        )
        expected_ids = {asset["id"] for asset in expected_assets}
        per_variant = []
        for engine, variant in variants:
            hits, latency_ms = search_with_timing(
                connection, query_text, engine=engine, variant=variant
            )
            hit_ids = {hit.asset_id for hit in hits}
            per_variant.append(
                {
                    "engine": engine,
                    "variant": variant,
                    "hits": len(hits),
                    "latency_ms": latency_ms,
                    "expected": len(expected_ids) if expected_group else None,
                    "recall": (
                        len(hit_ids & expected_ids) / len(expected_ids)
                        if expected_ids
                        else None
                    ),
                    "results": [
                        {
                            "filename": hit.filename,
                            "group": hit.group,
                            "score": hit.score,
                            "snippet": hit.snippet,
                            "matched_lines": hit.matched_lines,
                            "index_used": hit.index_used,
                        }
                        for hit in hits[:20]
                    ],
                }
            )
        query_results.append(
            {
                "query": query_text,
                "expected_group": expected_group,
                "expected_count": len(expected_ids) if expected_group else None,
                "variants": per_variant,
            }
        )

    assets_payload = []
    runs_by_asset: dict[str, list] = {}
    for row in runs:
        runs_by_asset.setdefault(row["asset_id"], []).append(
            {
                "engine": row["engine"],
                "variant": row["variant"],
                "text": row["text"],
                "line_count": row["line_count"],
                "confidence": row["confidence"],
                "latency_ms": row["latency_ms"],
                "languages": row["languages"],
                "error": row["error"],
            }
        )
    for asset in assets:
        assets_payload.append(
            {
                "id": asset["id"],
                "relative_path": asset["relative_path"],
                "filename": asset["filename"],
                "group": asset["group_name"],
                "width": asset["width"],
                "height": asset["height"],
                "absolute_path": asset["path"],
                "runs": runs_by_asset.get(asset["id"], []),
            }
        )

    failures = [
        {
            "filename": row["filename"],
            "relative_path": row["relative_path"],
            "engine": row["engine"],
            "variant": row["variant"],
            "error": row["error"],
        }
        for row in runs
        if row["error"]
    ]

    return {
        "generated_at": datetime.now().isoformat(timespec="seconds"),
        "samples_root": str(samples_root.resolve()),
        "db_path": str(db_path.resolve()),
        "asset_count": len(assets),
        "run_count": len(runs),
        "variants": [{"engine": engine, "variant": variant} for engine, variant in variants],
        "summaries": summaries,
        "duolingo_gate": gate,
        "queries": query_results,
        "failures": failures,
        "assets": assets_payload,
    }


def write_outputs(report: dict, out_dir: Path) -> dict[str, Path]:
    out_dir.mkdir(parents=True, exist_ok=True)
    json_path = out_dir / "report.json"
    html_path = out_dir / "report.html"
    runs_csv = out_dir / "runs.csv"
    queries_csv = out_dir / "queries.csv"

    json_path.write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    write_runs_csv(report, runs_csv)
    write_queries_csv(report, queries_csv)
    html_path.write_text(render_html(report), encoding="utf-8")
    return {
        "json": json_path,
        "html": html_path,
        "runs_csv": runs_csv,
        "queries_csv": queries_csv,
    }


def write_runs_csv(report: dict, path: Path) -> None:
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "relative_path",
                "group",
                "engine",
                "variant",
                "line_count",
                "confidence",
                "latency_ms",
                "languages",
                "error",
                "contains_duolingo",
                "text",
            ]
        )
        for asset in report["assets"]:
            for run in asset["runs"]:
                writer.writerow(
                    [
                        asset["relative_path"],
                        asset["group"],
                        run["engine"],
                        run["variant"],
                        run["line_count"],
                        run["confidence"],
                        run["latency_ms"],
                        run["languages"],
                        run["error"],
                        "duolingo" in (run["text"] or "").casefold(),
                        run["text"],
                    ]
                )


def write_queries_csv(report: dict, path: Path) -> None:
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        writer.writerow(
            [
                "query",
                "expected_group",
                "expected",
                "engine",
                "variant",
                "hits",
                "recall",
                "latency_ms",
                "filenames",
            ]
        )
        for query in report["queries"]:
            for variant in query["variants"]:
                writer.writerow(
                    [
                        query["query"],
                        query["expected_group"] or "",
                        query["expected_count"] if query["expected_count"] is not None else "",
                        variant["engine"],
                        variant["variant"],
                        variant["hits"],
                        variant["recall"] if variant["recall"] is not None else "",
                        round(variant["latency_ms"], 2),
                        " | ".join(
                            item["filename"] for item in variant["results"]
                        ),
                    ]
                )


def render_html(report: dict) -> str:
    gate = report["duolingo_gate"]
    gate_statuses = {item["status"] for item in gate["variants"]}
    gate_label = (
        "NOT RUN"
        if not gate["expected_count"] or not gate["variants"]
        else "PASS"
        if gate_statuses == {"PASS"}
        else "FAIL"
    )
    gate_class = gate_label.lower().replace(" ", "_")

    summary_rows = "".join(
        f"""
        <tr>
          <td><b>{html.escape(item['engine'])}</b></td>
          <td>{html.escape(item['variant'])}</td>
          <td>{item['assets']}</td>
          <td>{item['successful']}</td>
          <td>{item['failed']}</td>
          <td>{_fmt(item['avg_latency_ms'])}</td>
          <td>{_fmt(item['avg_lines'], digits=1)}</td>
          <td>{_fmt(item['avg_confidence'], digits=3)}</td>
          <td>{item['ocr_duolingo']}</td>
        </tr>
        """
        for item in report["summaries"]
    )

    gate_rows = "".join(
        f"""
        <tr>
          <td><b>{html.escape(item['engine'])}</b></td>
          <td>{html.escape(item['variant'])}</td>
          <td>{item['expected']}</td>
          <td>{item['ocr_contains']}</td>
          <td>{item['fts_retrieved']}</td>
          <td><span class="pill {item['status'].lower()}">{item['status']}</span></td>
          <td>{_missing_list(item['missing_ocr'], 'OCR')}{_missing_list(item['missing_index'], 'index')}</td>
        </tr>
        """
        for item in gate["variants"]
    )

    query_blocks = []
    for query in report["queries"]:
        rows = []
        for variant in query["variants"]:
            examples = "".join(
                f"<li><span class='mono'>{html.escape(item['filename'])}</span> "
                f"<span class='muted'>[{html.escape(item['index_used'])}]</span> "
                f"{safe_snippet(item['snippet'])}</li>"
                for item in variant["results"][:5]
            )
            rows.append(
                f"""
                <tr>
                  <td><b>{html.escape(variant['engine'])}</b> / {html.escape(variant['variant'])}</td>
                  <td>{variant['hits']}</td>
                  <td>{'' if variant['expected'] is None else variant['expected']}</td>
                  <td>{_pct(variant['recall'])}</td>
                  <td>{_fmt(variant['latency_ms'])}</td>
                  <td><ul class="examples">{examples or '<li class="muted">No hits</li>'}</ul></td>
                </tr>
                """
            )
        expected = (
            f" &middot; expected group: <span class='mono'>{html.escape(query['expected_group'])}</span>"
            f" ({query['expected_count']})"
            if query["expected_group"]
            else ""
        )
        query_blocks.append(
            f"""
            <section class="query">
              <h3><span class="mono">{html.escape(query['query'])}</span>{expected}</h3>
              <table>
                <thead><tr><th>Engine</th><th>Hits</th><th>Expected</th><th>Recall</th><th>Search ms</th><th>Examples</th></tr></thead>
                <tbody>{''.join(rows)}</tbody>
              </table>
            </section>
            """
        )

    asset_blocks = []
    for asset in report["assets"]:
        runs = []
        for run in asset["runs"]:
            if run["error"]:
                body = f"<p class='error'>{html.escape(run['error'])}</p>"
            else:
                body = f"<pre>{html.escape(run['text'])}</pre>" if run["text"] else "<p class='muted'>No text recognized.</p>"
            runs.append(
                f"""
                <details>
                  <summary>
                    <b>{html.escape(run['engine'])}</b> / {html.escape(run['variant'])}
                    <span class="muted">{run['line_count']} lines &middot; {_fmt(run['latency_ms'])}</span>
                  </summary>
                  {body}
                </details>
                """
            )
        image_uri = Path(asset["absolute_path"]).resolve().as_uri()
        asset_blocks.append(
            f"""
            <article class="asset">
              <div class="thumb"><img loading="lazy" src="{html.escape(image_uri)}" alt=""></div>
              <div class="asset-body">
                <h3>{html.escape(asset['relative_path'])}</h3>
                <p class="muted">group: {html.escape(asset['group'])} &middot; {asset['width']}×{asset['height']}</p>
                {''.join(runs) or "<p class='muted'>No OCR runs.</p>"}
              </div>
            </article>
            """
        )

    failures = "".join(
        f"<li><span class='mono'>{html.escape(item['relative_path'])}</span> "
        f"({html.escape(item['engine'])}/{html.escape(item['variant'])}): "
        f"{html.escape(item['error'])}</li>"
        for item in report["failures"]
    )

    return f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Phase 0 OCR report</title>
<style>
  :root {{
    color-scheme: light;
    --ink: #1c1c1e;
    --muted: #6b6b70;
    --line: #e5e5ea;
    --panel: #ffffff;
    --bg: #f4f4f7;
    --blue: #007aff;
    --green: #1e7a3b;
    --red: #b42318;
    --amber: #8a4b00;
  }}
  * {{ box-sizing: border-box; }}
  body {{ margin: 0; background: var(--bg); color: var(--ink); font: 14px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }}
  main {{ max-width: 1180px; margin: 0 auto; padding: 32px 20px 72px; }}
  h1 {{ font-size: 30px; margin: 0 0 4px; letter-spacing: -.02em; }}
  h2 {{ font-size: 20px; margin: 32px 0 12px; }}
  h3 {{ font-size: 15px; margin: 18px 0 8px; }}
  .sub {{ color: var(--muted); margin: 0 0 22px; }}
  .grid {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(160px, 1fr)); gap: 10px; }}
  .card {{ background: var(--panel); border: 1px solid var(--line); border-radius: 14px; padding: 14px 16px; }}
  .card small {{ display: block; color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: .06em; }}
  .card b {{ display: block; font-size: 24px; margin-top: 4px; }}
  .panel {{ background: var(--panel); border: 1px solid var(--line); border-radius: 14px; padding: 16px; overflow: auto; }}
  table {{ border-collapse: collapse; width: 100%; }}
  th, td {{ text-align: left; vertical-align: top; padding: 8px 9px; border-bottom: 1px solid var(--line); }}
  th {{ color: var(--muted); font-size: 11px; text-transform: uppercase; letter-spacing: .05em; }}
  tr:last-child td {{ border-bottom: 0; }}
  .mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }}
  .muted {{ color: var(--muted); }}
  .pill {{ display: inline-block; padding: 2px 7px; border-radius: 999px; font-size: 11px; font-weight: 700; }}
  .pill.pass {{ background: #eaf9ef; color: var(--green); }}
  .pill.fail_ocr, .pill.fail_index {{ background: #fdeceb; color: var(--red); }}
  .pill.not_available {{ background: #fff4e5; color: var(--amber); }}
  .gate {{ border-left: 5px solid var(--green); }}
  .gate.fail {{ border-left-color: var(--red); }}
  .gate.not_run {{ border-left-color: var(--amber); }}
  .gate-head {{ display: flex; align-items: center; gap: 10px; }}
  .gate-head h2 {{ margin: 0; }}
  .examples {{ margin: 0; padding-left: 18px; }}
  .examples li {{ margin: 2px 0; }}
  mark {{ background: #fff1a8; color: inherit; padding: 0 1px; }}
  details {{ border-top: 1px solid var(--line); padding: 7px 0; }}
  summary {{ cursor: pointer; }}
  pre {{ margin: 6px 0 2px; white-space: pre-wrap; word-break: break-word; font: 12px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; background: #fafafa; border-radius: 8px; padding: 9px; }}
  .error {{ color: var(--red); font-family: ui-monospace, monospace; font-size: 12px; }}
  .asset {{ display: flex; gap: 14px; background: var(--panel); border: 1px solid var(--line); border-radius: 14px; padding: 14px; margin: 10px 0; }}
  .asset-body {{ flex: 1; min-width: 0; }}
  .asset-body h3 {{ margin: 0 0 2px; }}
  .thumb {{ flex: 0 0 116px; }}
  .thumb img {{ width: 116px; max-height: 180px; object-fit: contain; border-radius: 8px; border: 1px solid var(--line); background: #fff; }}
  .query {{ margin: 18px 0 28px; }}
  .note {{ background: #fff; border: 1px dashed #c7c7cc; border-radius: 14px; padding: 14px 16px; color: #3a3a3c; }}
  @media (max-width: 640px) {{ .asset {{ flex-direction: column; }} .thumb img {{ width: 100%; max-height: 220px; }} }}
</style>
</head>
<body>
<main>
  <h1>Phase 0 OCR + FTS5 report</h1>
  <p class="sub">Generated {html.escape(report['generated_at'])} &middot; {report['asset_count']} unique screenshots &middot; {report['run_count']} OCR runs</p>

  <div class="grid">
    <div class="card"><small>Duolingo gate</small><b>{gate_label}</b></div>
    <div class="card"><small>Expected Duolingo shots</small><b>{gate['expected_count']}</b></div>
    <div class="card"><small>Engines</small><b>{len(report['summaries'])}</b></div>
    <div class="card"><small>OCR failures</small><b>{len(report['failures'])}</b></div>
  </div>

  <section class="panel gate {gate_class}" style="margin-top:18px">
    <div class="gate-head"><h2>Duolingo gate</h2><span class="pill {('pass' if gate_label == 'PASS' else 'fail_ocr' if gate_label == 'FAIL' else 'not_available')}">{gate_label}</span></div>
    <p class="mono">{html.escape(gate['term'])} &middot; expected from {html.escape(gate['expected_source'])}</p>
    <table>
      <thead><tr><th>Engine</th><th>Variant</th><th>Expected</th><th>OCR contains</th><th>FTS retrieved</th><th>Status</th><th>Misses</th></tr></thead>
      <tbody>{gate_rows or '<tr><td colspan="7" class="muted">No OCR runs yet.</td></tr>'}</tbody>
    </table>
    <p class="note">Put real Duolingo screenshots in <span class="mono">samples/duolingo/</span>. Every image in that folder is treated as an expected match. A PASS requires both OCR recovery and FTS retrieval.</p>
  </section>

  <h2>Engine summary</h2>
  <div class="panel">
    <table>
      <thead><tr><th>Engine</th><th>Variant</th><th>Assets</th><th>OK</th><th>Failed</th><th>Avg ms</th><th>Avg lines</th><th>Avg conf.</th><th>OCR “duolingo”</th></tr></thead>
      <tbody>{summary_rows or '<tr><td colspan="9" class="muted">No runs yet.</td></tr>'}</tbody>
    </table>
  </div>

  <h2>Query suite</h2>
  {''.join(query_blocks) or '<p class="muted">No queries configured.</p>'}

  <h2>Failures</h2>
  <div class="panel"><ul>{failures or '<li class="muted">No OCR failures.</li>'}</ul></div>

  <h2>Screenshots and OCR text</h2>
  {''.join(asset_blocks) or '<p class="muted">No screenshots found.</p>'}

  <h2>Method</h2>
  <div class="note">
    <p><b>What this measures.</b> The harness OCRs the same images with each installed engine, stores line text and boxes in SQLite, and indexes every line twice: FTS5 <span class="mono">unicode61</span> for ranked words/prefixes and FTS5 <span class="mono">trigram</span> for substrings and CJK. Search tries word index, then trigram, then a LIKE fallback. The Duolingo gate checks both OCR recovery and retrieval.</p>
    <p><b>What it is not.</b> It is not the production schema and it does not copy images. OCR text, boxes, and links to the original files are stored locally. Nothing is uploaded.</p>
    <p><b>Next.</b> Use the gate result and per-engine misses to choose Vision-only, Vision + preprocessing, RapidOCR fallback, or an optional Python high-accuracy service.</p>
  </div>
</main>
</body>
</html>"""


def safe_snippet(value: str) -> str:
    escaped = html.escape(value or "")
    return escaped.replace("&lt;mark&gt;", "<mark>").replace(
        "&lt;/mark&gt;", "</mark>"
    )


def _missing_list(items: list[str], label: str) -> str:
    if not items:
        return ""
    names = "".join(f"<li>{html.escape(item)}</li>" for item in items[:8])
    extra = f"<li>+{len(items) - 8} more</li>" if len(items) > 8 else ""
    return f"<b>{label} misses:</b><ul class='examples'>{names}{extra}</ul>"


def _fmt(value, digits: int = 1) -> str:
    if value is None:
        return "—"
    return f"{value:.{digits}f}"


def _pct(value) -> str:
    if value is None:
        return ""
    return f"{value:.0%}"


def _average(values: list[float]) -> float | None:
    if not values:
        return None
    return sum(values) / len(values)
