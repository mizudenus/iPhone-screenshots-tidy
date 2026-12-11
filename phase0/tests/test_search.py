from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from phase0.db import connect, save_result, upsert_asset
from phase0.models import Line, OCRResult, Sample
from phase0.search import duolingo_gate, search


def sample(name: str, group: str = "duolingo") -> Sample:
    return Sample(
        id=name,
        sha256=name,
        path=Path("/tmp") / name,
        relative_path=f"{group}/{name}",
        filename=name,
        group=group,
        width=100,
        height=200,
    )


def result(engine: str, variant: str, texts: list[str]) -> OCRResult:
    return OCRResult(
        engine=engine,
        variant=variant,
        lines=[Line(text=text, confidence=0.9) for text in texts],
        latency_ms=10.0,
    )


class SearchTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.db_path = Path(self.temp.name) / "test.sqlite"
        self.connection = connect(self.db_path)
        self.duo = sample("duo.png")
        self.zh = sample("zh.png", group="zh")
        upsert_asset(self.connection, self.duo)
        upsert_asset(self.connection, self.zh)
        save_result(
            self.connection,
            self.duo,
            result("vision", "raw", ["Duolingo", "42 day streak", "10 XP"]),
        )
        save_result(
            self.connection,
            self.zh,
            result("vision", "raw", ["知识库的四个步骤", "从收集到回顾"]),
        )

    def tearDown(self) -> None:
        self.connection.close()
        self.temp.cleanup()

    def test_word_and_prefix_search(self) -> None:
        hits = search(self.connection, "duolingo")
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0].filename, "duo.png")
        self.assertIn("fts", hits[0].index_used)
        self.assertIn("duol", search(self.connection, "duol")[0].snippet.lower())

    def test_trigram_substring(self) -> None:
        hits = search(self.connection, "olingo")
        self.assertEqual(len(hits), 1)
        self.assertIn("trigram", hits[0].index_used)

    def test_cjk_fts_and_short_like_fallback(self) -> None:
        hits = search(self.connection, "知识库")
        self.assertEqual(len(hits), 1)
        self.assertIn("fts", hits[0].index_used)
        short = search(self.connection, "步骤")
        self.assertEqual(len(short), 1)
        self.assertIn("like", short[0].index_used)

    def test_engine_filter_and_like_case_insensitive(self) -> None:
        self.assertEqual(search(self.connection, "duolingo", engine="missing"), [])
        save_result(
            self.connection,
            self.duo,
            result("rapidocr", "raw", ["DUOLINGO", "Receipt total"]),
        )
        hits = search(self.connection, "receipt", engine="rapidocr")
        self.assertEqual(len(hits), 1)
        self.assertEqual(hits[0].engine, "rapidocr")

    def test_gate_passes_when_ocr_and_index_both_hit(self) -> None:
        gate = duolingo_gate(self.connection)
        self.assertEqual(gate["expected_count"], 1)
        self.assertEqual({item["status"] for item in gate["variants"]}, {"PASS"})

    def test_gate_reports_ocr_miss(self) -> None:
        missed = sample("missed.png")
        upsert_asset(self.connection, missed)
        save_result(
            self.connection,
            missed,
            result("vision", "raw", ["No brand here", "Just text"]),
        )
        gate = duolingo_gate(self.connection)
        self.assertEqual(gate["expected_count"], 2)
        vision = next(
            item for item in gate["variants"] if item["engine"] == "vision"
        )
        self.assertEqual(vision["status"], "FAIL_OCR")
        self.assertEqual(vision["missing_ocr"], ["duolingo/missed.png"])


if __name__ == "__main__":
    unittest.main()
