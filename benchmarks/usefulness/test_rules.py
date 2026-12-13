"""Unit tests for the Phase 2 usefulness rules and entity extraction.

All fixtures are synthetic strings generated in-process; no repository data,
index, or image is read. These tests pin the determinism, score bounds,
verdict bucketing, and the guarantee that reason strings never contain raw
digits, punctuation, or addresses.
"""

from __future__ import annotations

import unittest

from benchmarks.usefulness import entities, usefulness


def _lines(texts: list[str], *, box: bool = False) -> list[usefulness.LineLike]:
    class _Line:
        def __init__(self, text: str, bbox):
            self.text = text
            self.bbox = bbox

    if not box:
        return [_Line(text, None) for text in texts]
    step = 0.9 / max(1, len(texts))
    return [
        _Line(text, (0.05, 0.05 + index * step, 0.8, step * 0.6))
        for index, text in enumerate(texts)
    ]


class EntityTests(unittest.TestCase):
    def test_url_email_amount_extracted_and_validated(self) -> None:
        text = "See https://example.com/orders/42 or mail a.b@example.co.uk $1,299.00"
        counts = entities.to_counts(text)
        self.assertEqual(counts["url"], 1)
        self.assertEqual(counts["email"], 1)
        self.assertEqual(counts["amount"], 1)

    def test_email_domain_is_not_double_counted_as_url(self) -> None:
        hits = entities.extract("contact person@example.com")
        kinds = [(hit.kind, hit.valid) for hit in hits]
        self.assertEqual(kinds, [("email", True)])

    def test_rejects_shapes_that_are_not_entities(self) -> None:
        for text in ("1.2.3", "v1.2.3", "12:30", "$", "@", "1-2-3"):
            self.assertEqual(entities.to_counts(text), {kind: 0 for kind in entities.KINDS})

    def test_numeric_date_and_month_date(self) -> None:
        counts = entities.to_counts("Due 2026-12-13 and also Dec 25, 2026")
        self.assertEqual(counts["date"], 2)

    def test_phone_requires_structure(self) -> None:
        self.assertEqual(entities.to_counts("call +1 (415) 555-0100")["phone"], 1)
        self.assertEqual(entities.to_counts("order 4155550100")["phone"], 0)

    def test_same_entity_tolerates_country_prefix(self) -> None:
        self.assertTrue(entities.same_entity("phone", "4155550100", "14155550100"))
        self.assertFalse(entities.same_entity("phone", "4155550100", "4155550199"))
        self.assertFalse(entities.same_entity("date", "2026-12-13", "2026-12-14"))


class UsefulnessTests(unittest.TestCase):
    def test_deterministic_and_bounded(self) -> None:
        lines = _lines(["order shipped", "tracking number below", "arrives Friday"])
        first = usefulness.assess(lines)
        second = usefulness.assess(lines)
        self.assertEqual(first, second)
        self.assertGreaterEqual(first.score, 0.0)
        self.assertLessEqual(first.score, 1.0)

    def test_empty_screen_discards(self) -> None:
        assessment = usefulness.assess(_lines([""]))
        self.assertEqual(assessment.verdict, "discard")
        self.assertIn("very little text", assessment.reasons)

    def test_dense_entity_screen_keeps(self) -> None:
        texts = [
            "Order confirmation",
            "Thanks for your purchase from the online store",
            "Receipt number and summary details are shown below",
            "Total paid $42.50 on 2026-12-13",
            "Contact support@example.com with any questions",
            "Track your parcel at https://example.com/track/42",
            "Delivery address is confirmed and cannot be changed",
            "Items are packed and ready for dispatch today",
            "Estimated arrival window is two business days",
            "You can request a refund within thirty days",
            "See the help centre for more information",
            "This message was sent automatically by the shop",
        ]
        assessment = usefulness.assess(_lines(texts, box=True))
        self.assertEqual(assessment.verdict, "keep")
        self.assertGreaterEqual(assessment.score, usefulness.KEEP_THRESHOLD)
        self.assertEqual(assessment.entity_counts["amount"], 1)
        self.assertEqual(assessment.entity_counts["date"], 1)
        self.assertLessEqual(len(assessment.reasons), usefulness.MAX_REASONS)

    def test_repeated_lines_penalised(self) -> None:
        texts = ["loading"] * 12
        assessment = usefulness.assess(_lines(texts))
        self.assertLess(assessment.score, 0.5)
        self.assertIn("mostly repeated lines", assessment.reasons)

    def test_keyboard_overlay_penalised(self) -> None:
        keys = ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p",
                "a", "s", "d", "f", "g", "h", "j", "k", "l",
                "z", "x", "c", "v", "b", "n", "m", "space", "return"]
        assessment = usefulness.assess_texts(["search"] + keys)
        self.assertIn("keyboard overlay with little content", assessment.reasons)
        self.assertLess(assessment.score, usefulness.KEEP_THRESHOLD)

    def test_settings_list_penalised(self) -> None:
        texts = [
            "Settings", "General", "Privacy & Security", "Notifications",
            "Bluetooth", "Wi-Fi", "Cellular", "About", "Accessibility",
            "Display & Brightness", "Sounds & Haptics", "Focus", "Screen Time",
            "Storage", "Battery",
        ]
        assessment = usefulness.assess(_lines(texts))
        self.assertIn("settings-style list", assessment.reasons)
        self.assertLess(assessment.score, usefulness.KEEP_THRESHOLD)

    def test_reasons_carry_no_raw_text(self) -> None:
        texts = [
            "Call +1 (415) 555-0100 or email person@example.com",
            "Invoice 2026-12-13 total $19.99",
        ]
        assessment = usefulness.assess(_lines(texts))
        for reason in assessment.reasons:
            self.assertFalse(any(char.isdigit() for char in reason), reason)
            self.assertNotIn("@", reason)
            self.assertNotIn("$", reason)

    def test_classify_boundaries(self) -> None:
        self.assertEqual(usefulness.classify(usefulness.KEEP_THRESHOLD), "keep")
        self.assertEqual(usefulness.classify(usefulness.DISCARD_THRESHOLD), "discard")
        mid = (usefulness.KEEP_THRESHOLD + usefulness.DISCARD_THRESHOLD) / 2
        self.assertEqual(usefulness.classify(mid), "review")


class CalibrationTests(unittest.TestCase):
    """The calibration tool's maths and value-shape buckets (synthetic inputs)."""

    def test_auc_perfect_and_tied(self) -> None:
        from benchmarks.usefulness import calibrate

        self.assertEqual(calibrate.auc([0.9, 0.8], [0.4, 0.2]), 1.0)
        self.assertEqual(calibrate.auc([0.5], [0.5]), 0.5)
        self.assertEqual(calibrate.auc([], [0.5]), 0.0)

    def test_verdict_bands_are_inclusive_at_thresholds(self) -> None:
        from benchmarks.usefulness import calibrate

        self.assertEqual(calibrate.verdict_at(0.75, 0.75, 0.35), "keep")
        self.assertEqual(calibrate.verdict_at(0.35, 0.75, 0.35), "discard")
        self.assertEqual(calibrate.verdict_at(0.50, 0.75, 0.35), "review")

    def test_value_shape_buckets_are_closed_vocabulary(self) -> None:
        from benchmarks.usefulness import calibrate

        self.assertEqual(calibrate.classify_value("date", "2026-12-13"), "calendar_date")
        self.assertEqual(calibrate.classify_value("date", "Dec 25, 2026"), "calendar_date")
        self.assertEqual(calibrate.classify_value("date", "9:41"), "time_of_day_or_datetime")
        self.assertEqual(calibrate.classify_value("date", "2026-12-13 09:41"), "time_of_day_or_datetime")
        self.assertEqual(calibrate.classify_value("amount", "$42.50"), "currency_symbol")
        shapes = {calibrate.classify_value("date", value) for value in ("9:41", "2026-12-13")}
        self.assertTrue(shapes <= {"calendar_date", "time_of_day_or_datetime"})


if __name__ == "__main__":
    unittest.main()
