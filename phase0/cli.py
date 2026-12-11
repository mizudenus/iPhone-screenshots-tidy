from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from dataclasses import asdict
from pathlib import Path

from .db import connect, has_successful_run, save_result, upsert_asset
from .engines import build_engines, vision_language_report
from .images import discover_samples, prepare_variant
from .models import OCRResult
from .report import build_report, write_outputs
from .search import load_queries, search

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SAMPLES = REPO_ROOT / "samples"
# Detailed artifacts (database, per-sample/per-line CSV/JSON, rendered HTML) contain
# OCR text, filenames, and absolute paths. They belong under the gitignored scratch
# tree, never in reports/, which is reserved for aggregate-only evidence.
DEFAULT_OUT = REPO_ROOT / ".scratch" / "phase0"
DEFAULT_QUERIES = Path(__file__).resolve().parent / "queries.json"


def _display_path(path: Path) -> str:
    """Repo-relative path for help text; avoids leaking absolute local paths."""
    try:
        return str(path.relative_to(REPO_ROOT))
    except ValueError:
        return str(path)


def _reports_output_error(out: Path | None) -> str | None:
    """Reject detailed output under reports/, which is aggregate-only evidence."""
    if out is None:
        return None
    resolved = out.expanduser().resolve()
    reports_root = (REPO_ROOT / "reports").resolve()
    if resolved == reports_root or reports_root in resolved.parents:
        return (
            "reports/ is aggregate-only; write detailed artifacts under "
            ".scratch/phase0 or another path"
        )
    return None


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        message = _reports_output_error(getattr(args, "out", None))
        if message:
            print(f"error: {message}", file=sys.stderr)
            return 2
        if args.command == "index":
            return command_index(args)
        if args.command == "search":
            return command_search(args)
        if args.command == "report":
            return command_report(args)
        if args.command == "run":
            code = command_index(args)
            if code != 0:
                return code
            return command_report(args)
        if args.command == "languages":
            return command_languages()
        parser.print_help()
        return 2
    except KeyboardInterrupt:
        print("\ninterrupted", file=sys.stderr)
        return 130
    except Exception as exc:
        print(f"error: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="phase0",
        description="Local screenshot OCR + FTS5 benchmark for the screenshot knowledge base.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    for name, help_text in [
        ("index", "OCR screenshots and build the SQLite FTS5 index"),
        ("report", "Generate JSON/HTML/CSV reports from an existing index"),
        ("run", "Index, then generate reports"),
    ]:
        cmd = sub.add_parser(name, help=help_text)
        add_common_args(cmd)

    search_cmd = sub.add_parser("search", help="Query an existing index")
    search_cmd.add_argument("--db", required=True, type=Path)
    search_cmd.add_argument("--query", required=True)
    search_cmd.add_argument("--engine")
    search_cmd.add_argument("--variant")
    search_cmd.add_argument("--json", action="store_true")

    sub.add_parser("languages", help="Show macOS Vision supported recognition languages")
    return parser


def add_common_args(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--samples",
        type=Path,
        default=DEFAULT_SAMPLES,
        help=f"screenshot folder (default: {_display_path(DEFAULT_SAMPLES)})",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=DEFAULT_OUT,
        help=(
            "output folder for detailed artifacts (database, OCR text, paths); "
            "reports/ is reserved for aggregate evidence "
            f"(default: {_display_path(DEFAULT_OUT)})"
        ),
    )
    parser.add_argument(
        "--db",
        type=Path,
        help="SQLite path (default: <out>/phase0.sqlite)",
    )
    parser.add_argument(
        "--engines",
        default="vision,rapidocr",
        help="comma list: vision,rapidocr,paddleocr (default: vision,rapidocr)",
    )
    parser.add_argument(
        "--preprocess",
        action="store_true",
        help="also OCR a 2x upscaled, contrast-enhanced variant",
    )
    parser.add_argument(
        "--variants",
        help="comma list: raw,2x (overrides --preprocess)",
    )
    parser.add_argument(
        "--limit",
        type=int,
        help="only process the first N screenshots",
    )
    parser.add_argument(
        "--queries",
        type=Path,
        default=DEFAULT_QUERIES,
        help=f"query suite JSON (default: {_display_path(DEFAULT_QUERIES)})",
    )
    parser.add_argument(
        "--duolingo-term",
        default="duolingo",
        help="term used by the go/no-go gate (default: duolingo)",
    )
    parser.add_argument(
        "--vision-languages",
        help="comma list, e.g. en-US,es-ES; default is automatic multi-pass",
    )
    parser.add_argument(
        "--vision-mode",
        choices=["merge", "best"],
        default="merge",
        help="merge all language passes (max recall) or keep only the best pass",
    )
    parser.add_argument(
        "--custom-words",
        help="extra comma-separated Vision custom words",
    )
    parser.add_argument(
        "--paddle-lang",
        default="en",
        help="PaddleOCR language (default: en)",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="rerun OCR even when a successful run exists",
    )


def command_index(args: argparse.Namespace) -> int:
    samples_dir = args.samples.expanduser().resolve()
    out_dir = args.out.expanduser().resolve()
    db_path = (args.db or (out_dir / "phase0.sqlite")).expanduser().resolve()
    variants = resolve_variants(args)
    engine_names = parse_list(args.engines)
    vision_languages = parse_list(args.vision_languages) if args.vision_languages else None
    custom_words = parse_list(args.custom_words) if args.custom_words else None

    samples = discover_samples(samples_dir, out_dir)
    if args.limit:
        samples = samples[: args.limit]
    if not samples:
        print(f"no screenshots found under {samples_dir}", file=sys.stderr)
        print(
            "create samples/duolingo/ with 20–30 real Duolingo screenshots first",
            file=sys.stderr,
        )
        return 2

    engines = build_engines(
        engine_names,
        vision_languages=vision_languages,
        custom_words=custom_words,
        paddle_lang=args.paddle_lang,
        vision_mode=args.vision_mode,
    )
    connection = connect(db_path)
    for sample in samples:
        upsert_asset(connection, sample)
    connection.commit()

    cache_dir = out_dir / "cache"
    total = len(samples)
    failures = 0
    skipped = 0
    print(
        f"indexing {total} screenshots · engines={','.join(engine_names)} · "
        f"variants={','.join(variants)} · db={db_path}",
        flush=True,
    )

    for index, sample in enumerate(samples, 1):
        for variant in variants:
            try:
                variant_path = prepare_variant(sample, variant, cache_dir)
            except Exception as exc:
                failures += 1
                result = OCRResult(
                    engine="preprocess",
                    variant=variant,
                    error=f"{type(exc).__name__}: {exc}",
                )
                save_result(connection, sample, result)
                print(
                    f"[{index}/{total}] {sample.relative_path} {variant} "
                    f"preprocess error: {result.error}",
                    flush=True,
                )
                continue

            for engine in engines:
                if not args.force and has_successful_run(
                    connection, sample.id, engine.name, variant
                ):
                    skipped += 1
                    continue
                result = engine.run(variant_path, variant)
                save_result(connection, sample, result)
                if result.error:
                    failures += 1
                    print(
                        f"[{index}/{total}] {sample.relative_path} "
                        f"{engine.name}/{variant} ERROR {result.error}",
                        flush=True,
                    )
                else:
                    print(
                        f"[{index}/{total}] {sample.relative_path} "
                        f"{engine.name}/{variant} {len(result.lines)} lines "
                        f"{result.latency_ms:.0f} ms",
                        flush=True,
                    )

    connection.close()
    print(f"indexed {total} screenshots · failures={failures} · skipped={skipped}")
    print(f"db: {db_path}")
    return 0


def command_report(args: argparse.Namespace) -> int:
    samples_dir = args.samples.expanduser().resolve()
    out_dir = args.out.expanduser().resolve()
    db_path = (args.db or (out_dir / "phase0.sqlite")).expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2
    queries = load_queries(args.queries)
    connection = connect(db_path)
    report = build_report(
        connection,
        samples_root=samples_dir,
        db_path=db_path,
        queries=queries,
        duolingo_term=args.duolingo_term,
    )
    outputs = write_outputs(report, out_dir)
    connection.close()

    gate = report["duolingo_gate"]
    if gate["expected_count"] and gate["variants"]:
        statuses = {item["status"] for item in gate["variants"]}
        overall = "PASS" if statuses == {"PASS"} else "FAIL"
    else:
        overall = "NOT RUN"
    print(f"Duolingo gate: {overall} · expected={gate['expected_count']}")
    for item in gate["variants"]:
        print(
            f"  {item['engine']}/{item['variant']}: "
            f"{item['status']} · OCR {item['ocr_contains']}/{item['expected']} "
            f"· FTS {item['fts_retrieved']}/{item['expected']}"
        )
    print(f"report: {outputs['html']}")
    print(f"json:   {outputs['json']}")
    print(f"runs:   {outputs['runs_csv']}")
    print(f"queries:{outputs['queries_csv']}")
    return 0


def command_search(args: argparse.Namespace) -> int:
    db_path = args.db.expanduser().resolve()
    if not db_path.exists():
        print(f"database not found: {db_path}", file=sys.stderr)
        return 2
    connection = sqlite3.connect(db_path)
    connection.row_factory = sqlite3.Row
    hits = search(connection, args.query, args.engine, args.variant)
    connection.close()

    if args.json:
        print(json.dumps([asdict(hit) for hit in hits], ensure_ascii=False, indent=2))
        return 0

    print(f'{len(hits)} hit(s) for "{args.query}"')
    for hit in hits:
        snippet = hit.snippet.replace("<mark>", "[").replace("</mark>", "]")
        print(
            f"  {hit.engine}/{hit.variant} [{hit.index_used}] "
            f"{hit.filename} lines={hit.matched_lines}"
        )
        print(f"    {snippet}")
    return 0


def command_languages() -> int:
    report = vision_language_report()
    print(json.dumps(report, indent=2))
    return 0 if report["available"] else 1


def resolve_variants(args: argparse.Namespace) -> list[str]:
    if args.variants:
        variants = parse_list(args.variants)
    else:
        variants = ["raw"] + (["2x"] if args.preprocess else [])
    allowed = {"raw", "2x"}
    unknown = [variant for variant in variants if variant not in allowed]
    if unknown:
        raise ValueError(f"unknown variants: {', '.join(unknown)}")
    return variants


def parse_list(value: str) -> list[str]:
    return [item.strip() for item in value.split(",") if item.strip()]
