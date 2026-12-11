from __future__ import annotations

import importlib.util
import re
import time
from pathlib import Path
from typing import Optional

from PIL import Image

from .models import Line, OCRResult

CJK_RE = re.compile(r"[\u3400-\u9fff]")
KANA_RE = re.compile(r"[\u3040-\u30ff]")

LATIN_LANGUAGES = [
    "en-US",
    "es-ES",
    "fr-FR",
    "de-DE",
    "it-IT",
    "pt-BR",
]
CHINESE_LANGUAGES = ["zh-Hans", "en-US"]
JAPANESE_LANGUAGES = ["ja-JP", "en-US"]
DEFAULT_CUSTOM_WORDS = [
    "Duolingo",
    "Duolingo Plus",
    "Super Duolingo",
    "Lingots",
    "Streak",
    "Leagues",
    "Quest",
    "XP",
]


def _module_available(name: str) -> bool:
    return importlib.util.find_spec(name) is not None


def _normalize_box(
    coords: list[float], width: int, height: int
) -> tuple[float, float, float, float]:
    if len(coords) == 4:
        x1, y1, x2, y2 = coords
    else:
        xs = coords[0::2]
        ys = coords[1::2]
        x1, x2 = min(xs), max(xs)
        y1, y2 = min(ys), max(ys)
    if width <= 0 or height <= 0:
        return (0.0, 0.0, 0.0, 0.0)
    return (
        round(x1 / width, 5),
        round(y1 / height, 5),
        round((x2 - x1) / width, 5),
        round((y2 - y1) / height, 5),
    )


def _score_lines(lines: list[Line]) -> float:
    text = "".join(line.text for line in lines)
    cjk = len(CJK_RE.findall(text))
    kana = len(KANA_RE.findall(text))
    confidence = sum(line.confidence for line in lines)
    return cjk * 3.0 + kana * 4.0 + len(text) * 0.2 + confidence


def _normalized_text(text: str) -> str:
    return re.sub(r"\s+", "", text).casefold()


def _find_duplicate(line: Line, existing: list[Line]) -> Optional[Line]:
    target = _normalized_text(line.text)
    if not target:
        return None
    for candidate in existing:
        if _normalized_text(candidate.text) != target:
            continue
        if not line.bbox or not candidate.bbox:
            return candidate
        lx, ly, lw, lh = line.bbox
        cx, cy, cw, ch = candidate.bbox
        dx = (lx + lw / 2) - (cx + cw / 2)
        dy = (ly + lh / 2) - (cy + ch / 2)
        if abs(dx) <= 0.02 and abs(dy) <= 0.02:
            return candidate
    return None


class VisionEngine:
    name = "vision"

    def __init__(
        self,
        languages: Optional[list[str]] = None,
        custom_words: Optional[list[str]] = None,
        mode: str = "merge",
    ) -> None:
        if mode not in {"merge", "best"}:
            raise ValueError("vision mode must be 'merge' or 'best'")
        self.languages = languages
        self.custom_words = custom_words or DEFAULT_CUSTOM_WORDS
        self.mode = mode
        self._supported: Optional[list[str]] = None

    @classmethod
    def available(cls) -> bool:
        return _module_available("Vision") and _module_available("Quartz")

    def supported_languages(self) -> list[str]:
        if self._supported is not None:
            return self._supported
        try:
            import Vision

            level = Vision.VNRequestTextRecognitionLevelAccurate
            revision = getattr(Vision, "VNRecognizeTextRequestRevision3", 3)
            result = (
                Vision.VNRecognizeTextRequest
                .supportedRecognitionLanguagesForTextRecognitionLevel_revision_error_(
                    level, revision, None
                )
            )
            languages = result[0] if isinstance(result, tuple) else result
            self._supported = [str(item) for item in languages]
        except Exception:
            self._supported = []
        return self._supported

    def _filter_languages(self, languages: list[str]) -> list[str]:
        supported = self.supported_languages()
        if not supported:
            return languages
        filtered = [code for code in languages if code in supported]
        return filtered or languages

    def run(self, path: Path, variant: str) -> OCRResult:
        started = time.perf_counter()
        try:
            lines, used = self._recognize(path)
            return OCRResult(
                engine=self.name,
                variant=variant,
                lines=lines,
                latency_ms=(time.perf_counter() - started) * 1000,
                languages=used,
            )
        except Exception as exc:
            return OCRResult(
                engine=self.name,
                variant=variant,
                latency_ms=(time.perf_counter() - started) * 1000,
                error=f"{type(exc).__name__}: {exc}",
            )

    def _recognize(self, path: Path) -> tuple[list[Line], str]:
        explicit = self._filter_languages(self.languages) if self.languages else None
        if explicit:
            return self._recognize_pass(path, explicit), ",".join(explicit)

        passes: list[list[str]] = []
        for languages in (LATIN_LANGUAGES, CHINESE_LANGUAGES, JAPANESE_LANGUAGES):
            filtered = self._filter_languages(languages)
            if filtered not in passes:
                passes.append(filtered)

        candidates: list[tuple[list[Line], list[str]]] = []
        errors: list[str] = []
        for languages in passes:
            try:
                candidates.append((self._recognize_pass(path, languages), languages))
            except Exception as exc:
                errors.append(f"{','.join(languages)}: {exc}")

        if not candidates:
            raise RuntimeError("; ".join(errors) or "Vision recognition failed")

        if self.mode == "best":
            best_lines, best_languages = max(
                candidates, key=lambda item: _score_lines(item[0])
            )
            return best_lines, ",".join(best_languages)

        merged: list[Line] = []
        for lines, _ in candidates:
            for line in lines:
                duplicate = _find_duplicate(line, merged)
                if duplicate is None:
                    merged.append(line)
                elif line.confidence > duplicate.confidence:
                    duplicate.confidence = line.confidence
                    duplicate.bbox = line.bbox
        merged.sort(key=lambda line: (line.bbox[1], line.bbox[0]) if line.bbox else (0, 0))
        labels = "|".join(",".join(languages) for _, languages in candidates)
        return merged, f"merged:{labels}"

    def _recognize_pass(self, path: Path, languages: list[str]) -> list[Line]:
        import Foundation
        import Quartz
        import Vision

        url = Foundation.NSURL.fileURLWithPath_(str(path))
        source = Quartz.CGImageSourceCreateWithURL(url, None)
        if source is None:
            raise RuntimeError(f"cannot read image: {path}")
        image = Quartz.CGImageSourceCreateImageAtIndex(source, 0, None)
        if image is None:
            raise RuntimeError(f"cannot decode image: {path}")

        request = Vision.VNRecognizeTextRequest.alloc().init()
        request.setRecognitionLevel_(Vision.VNRequestTextRecognitionLevelAccurate)
        request.setUsesLanguageCorrection_(True)
        if languages:
            request.setRecognitionLanguages_(languages)
        if self.custom_words:
            request.setCustomWords_(self.custom_words)

        handler = Vision.VNImageRequestHandler.alloc().initWithCGImage_options_(
            image, None
        )
        success, error = handler.performRequests_error_([request], None)
        if not success:
            raise RuntimeError(str(error))

        lines: list[Line] = []
        for observation in request.results() or []:
            candidates = observation.topCandidates_(1)
            if not candidates:
                continue
            candidate = candidates[0]
            text = str(candidate.string())
            if not text.strip():
                continue
            box = observation.boundingBox()
            bbox = (
                round(float(box.origin.x), 5),
                round(float(1.0 - box.origin.y - box.size.height), 5),
                round(float(box.size.width), 5),
                round(float(box.size.height), 5),
            )
            lines.append(
                Line(
                    text=text,
                    confidence=float(candidate.confidence()),
                    bbox=bbox,
                )
            )

        lines.sort(key=lambda line: (line.bbox[1], line.bbox[0]) if line.bbox else (0, 0))
        return lines


class RapidOCREngine:
    name = "rapidocr"

    def __init__(self) -> None:
        self._engine = None

    @classmethod
    def available(cls) -> bool:
        return _module_available("rapidocr_onnxruntime")

    def run(self, path: Path, variant: str) -> OCRResult:
        started = time.perf_counter()
        try:
            if self._engine is None:
                from rapidocr_onnxruntime import RapidOCR

                self._engine = RapidOCR()
            output = self._engine(str(path))
            raw = output[0] if isinstance(output, tuple) else output
            with Image.open(path) as image:
                width, height = image.size
            lines: list[Line] = []
            for item in raw or []:
                if isinstance(item, dict):
                    text = str(item.get("txt") or item.get("text") or "")
                    score = float(item.get("score") or 0.0)
                    box = item.get("box") or item.get("points") or []
                elif len(item) >= 3:
                    box, text, score = item[0], str(item[1]), float(item[2])
                else:
                    continue
                if not text.strip():
                    continue
                flat: list[float] = []
                for point in box:
                    if isinstance(point, (list, tuple)) and len(point) >= 2:
                        flat.extend([float(point[0]), float(point[1])])
                bbox = _normalize_box(flat, width, height) if flat else None
                lines.append(Line(text=text, confidence=score, bbox=bbox))
            lines.sort(key=lambda line: (line.bbox[1], line.bbox[0]) if line.bbox else (0, 0))
            return OCRResult(
                engine=self.name,
                variant=variant,
                lines=lines,
                latency_ms=(time.perf_counter() - started) * 1000,
                languages="model-default",
            )
        except Exception as exc:
            return OCRResult(
                engine=self.name,
                variant=variant,
                latency_ms=(time.perf_counter() - started) * 1000,
                error=f"{type(exc).__name__}: {exc}",
            )


class PaddleOCREngine:
    name = "paddleocr"

    def __init__(self, lang: str = "en") -> None:
        self.lang = lang
        self._engine = None

    @classmethod
    def available(cls) -> bool:
        return _module_available("paddleocr")

    def run(self, path: Path, variant: str) -> OCRResult:
        started = time.perf_counter()
        try:
            if self._engine is None:
                from paddleocr import PaddleOCR

                self._engine = PaddleOCR(lang=self.lang, use_angle_cls=True)
            with Image.open(path) as image:
                width, height = image.size
            lines = self._parse(path, width, height)
            lines.sort(key=lambda line: (line.bbox[1], line.bbox[0]) if line.bbox else (0, 0))
            return OCRResult(
                engine=self.name,
                variant=variant,
                lines=lines,
                latency_ms=(time.perf_counter() - started) * 1000,
                languages=self.lang,
            )
        except Exception as exc:
            return OCRResult(
                engine=self.name,
                variant=variant,
                latency_ms=(time.perf_counter() - started) * 1000,
                error=f"{type(exc).__name__}: {exc}",
            )

    def _parse(self, path: Path, width: int, height: int) -> list[Line]:
        engine = self._engine
        if hasattr(engine, "predict"):
            pages = engine.predict(str(path)) or []
            lines: list[Line] = []
            for page in pages:
                if not isinstance(page, dict):
                    continue
                texts = page.get("rec_texts") or []
                scores = page.get("rec_scores") or []
                boxes = page.get("rec_boxes") or page.get("rec_polys") or []
                for index, text in enumerate(texts):
                    score = float(scores[index]) if index < len(scores) else 0.0
                    box = boxes[index] if index < len(boxes) else []
                    bbox = self._bbox_from_paddle(box, width, height)
                    if str(text).strip():
                        lines.append(Line(text=str(text), confidence=score, bbox=bbox))
            if lines:
                return lines

        pages = engine.ocr(str(path), cls=True) or []
        lines = []
        for page in pages:
            for item in page or []:
                if not item or len(item) < 2:
                    continue
                box = item[0]
                value = item[1]
                if isinstance(value, (list, tuple)) and value:
                    text = str(value[0])
                    score = float(value[1]) if len(value) > 1 else 0.0
                else:
                    text = str(value)
                    score = 0.0
                bbox = self._bbox_from_paddle(box, width, height)
                if text.strip():
                    lines.append(Line(text=text, confidence=score, bbox=bbox))
        return lines

    @staticmethod
    def _bbox_from_paddle(
        box, width: int, height: int
    ) -> Optional[tuple[float, float, float, float]]:
        if not box:
            return None
        if isinstance(box, (list, tuple)) and len(box) == 4 and all(
            isinstance(value, (int, float)) for value in box
        ):
            return _normalize_box([float(value) for value in box], width, height)
        flat: list[float] = []
        for point in box:
            if isinstance(point, (list, tuple)) and len(point) >= 2:
                flat.extend([float(point[0]), float(point[1])])
        return _normalize_box(flat, width, height) if flat else None


def build_engines(
    names: list[str],
    vision_languages: Optional[list[str]] = None,
    custom_words: Optional[list[str]] = None,
    paddle_lang: str = "en",
    vision_mode: str = "merge",
):
    engines = []
    for name in names:
        normalized = name.strip().lower()
        if normalized == "vision":
            engine = VisionEngine(vision_languages, custom_words, mode=vision_mode)
        elif normalized == "rapidocr":
            engine = RapidOCREngine()
        elif normalized == "paddleocr":
            engine = PaddleOCREngine(lang=paddle_lang)
        else:
            raise ValueError(f"unknown engine: {name}")
        if not engine.available():
            raise RuntimeError(
                f"engine '{normalized}' is not installed; run "
                f"`.venv/bin/pip install -r phase0/requirements.txt`"
            )
        engines.append(engine)
    return engines


def vision_language_report() -> dict:
    if not VisionEngine.available():
        return {"available": False, "languages": [], "error": "PyObjC Vision not installed"}
    engine = VisionEngine()
    languages = engine.supported_languages()
    return {
        "available": True,
        "languages": languages,
        "has_japanese": "ja-JP" in languages,
        "has_chinese": "zh-Hans" in languages,
        "error": None if languages else "supported-language query returned no values",
    }
