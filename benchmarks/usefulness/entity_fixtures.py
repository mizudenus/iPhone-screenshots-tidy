"""Fixed synthetic entity fixtures for extraction precision/recall.

The Phase 0 corpus is 23 language-study screenshots; it contains no links,
emails, phone numbers, dates, or amounts (measured: zero candidates). To still
measure the extractor, this module ships a small, deterministic suite of
entity-bearing strings plus near-miss negatives. Every string is written here;
no repository data or OCR text is read.

Each case carries the *intended* canonical form, so the evaluation counts
true positives, false positives (surfaced but not expected), and false
negatives (expected but missed) per kind. See ``README.md`` for the measured
numbers and the caveat that this is a synthetic instrument, not real traffic.
"""

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class Case:
    text: str
    expected: tuple[tuple[str, str], ...]


CASES: tuple[Case, ...] = (
    # URLs
    Case("https://example.com/orders/42", (("url", "example.com/orders/42"),)),
    Case("Visit www.example.org/help", (("url", "example.org/help"),)),
    Case("shop.example.dev/cart", (("url", "shop.example.dev/cart"),)),
    Case("Open https://example.com", (("url", "example.com"),)),
    # Emails
    Case("a.b+tag@example.co.uk", (("email", "a.b+tag@example.co.uk"),)),
    Case("support@example.io", (("email", "support@example.io"),)),
    Case("Mail person@example.com", (("email", "person@example.com"),)),
    Case("Email: first.last@example.app", (("email", "first.last@example.app"),)),
    # Phones
    Case("+1 (415) 555-0100", (("phone", "14155550100"),)),
    Case("Call 415-555-0100 today", (("phone", "4155550100"),)),
    # Dates
    Case("Due 2026-12-13", (("date", "2026-12-13"),)),
    Case("Due Dec 25, 2026", (("date", "2026-12-25"),)),
    Case("Released 12/25/2026", (("date", "2026-12-25"),)),
    Case("March 3", (("date", "--03-03"),)),
    Case("Order A1B2 ships 2027-01-05", (("date", "2027-01-05"),)),
    # Amounts
    Case("Total $1,299.00", (("amount", "USD:129900"),)),
    Case("Paid 42.50 EUR", (("amount", "EUR:4250"),)),
    Case("Price ¥1,200", (("amount", "JPY:120000"),)),
    Case("Only ₹499", (("amount", "INR:49900"),)),
    Case("Total: 1,299.00 USD", (("amount", "USD:129900"),)),
    # Near misses: must yield no validated entities.
    Case("v1.2.3", ()),
    Case("12:30", ()),
    Case("2026-13-45", ()),
    Case("1234567", ()),
    Case("USD 0", ()),
    Case("user@", ()),
    Case("http://", ()),
    Case("localhost:8080", ()),
    Case("$", ()),
    Case("Phone: 12345", ()),
    Case("1,000,000", ()),
    Case("example", ()),
    Case("05/06", ()),
    Case("2.5", ()),
    Case("jan@example", ()),
    Case("www.example", ()),
    Case("Save 20%", ()),
    Case("Version 4.2.0 (312)", ()),
    Case("12.5%", ()),
)
