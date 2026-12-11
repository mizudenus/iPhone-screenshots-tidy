from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional


@dataclass(frozen=True)
class Sample:
    id: str
    sha256: str
    path: Path
    relative_path: str
    filename: str
    group: str
    width: int
    height: int


@dataclass
class Line:
    text: str
    confidence: float = 0.0
    bbox: Optional[tuple[float, float, float, float]] = None
    language: Optional[str] = None


@dataclass
class OCRResult:
    engine: str
    variant: str
    lines: list[Line] = field(default_factory=list)
    latency_ms: float = 0.0
    languages: Optional[str] = None
    error: Optional[str] = None

    @property
    def text(self) -> str:
        return "\n".join(line.text for line in self.lines if line.text)

    @property
    def average_confidence(self) -> Optional[float]:
        values = [line.confidence for line in self.lines if line.confidence > 0]
        if not values:
            return None
        return sum(values) / len(values)


@dataclass
class SearchHit:
    asset_id: str
    filename: str
    group: str
    engine: str
    variant: str
    score: float
    snippet: str
    matched_lines: list[int]
    index_used: str
