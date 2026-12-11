from __future__ import annotations

import hashlib
from pathlib import Path

from PIL import Image, ImageEnhance, ImageOps

from .models import Sample

IMAGE_EXTENSIONS = {
    ".png",
    ".jpg",
    ".jpeg",
    ".heic",
    ".heif",
    ".tif",
    ".tiff",
    ".bmp",
    ".webp",
}

try:
    from pillow_heif import register_heif_opener

    register_heif_opener()
except ImportError:
    pass


def discover_samples(samples_dir: Path, output_dir: Path | None = None) -> list[Sample]:
    root = samples_dir.expanduser().resolve()
    if not root.is_dir():
        raise FileNotFoundError(f"samples directory not found: {root}")

    skip_root = output_dir.expanduser().resolve() if output_dir else None
    found: list[Sample] = []
    seen_hashes: dict[str, Path] = {}

    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.suffix.lower() not in IMAGE_EXTENSIONS:
            continue
        if any(part.startswith(".") for part in path.relative_to(root).parts):
            continue
        if skip_root and (path == skip_root or skip_root in path.parents):
            continue
        relative = path.relative_to(root)
        group = relative.parts[0] if len(relative.parts) > 1 else "root"

        digest = _sha256(path)
        if digest in seen_hashes:
            print(f"skip duplicate: {relative} == {seen_hashes[digest]}")
            continue
        seen_hashes[digest] = relative

        try:
            with Image.open(path) as image:
                width, height = image.size
        except Exception as exc:
            print(f"skip unreadable image: {relative} ({exc})")
            continue

        found.append(
            Sample(
                id=digest,
                sha256=digest,
                path=path.resolve(),
                relative_path=str(relative),
                filename=path.name,
                group=group,
                width=width,
                height=height,
            )
        )

    return found


def prepare_variant(sample: Sample, variant: str, cache_dir: Path) -> Path:
    """Return a path for the requested OCR variant. 2x is upscaled and sharpened."""
    if variant == "raw":
        return sample.path
    if variant != "2x":
        raise ValueError(f"unknown variant: {variant}")

    cache_dir.mkdir(parents=True, exist_ok=True)
    target = cache_dir / f"{sample.id}-2x.png"
    if target.exists():
        return target

    with Image.open(sample.path) as image:
        image = ImageOps.exif_transpose(image).convert("RGB")
        width, height = image.size
        image = image.resize((width * 2, height * 2), Image.Resampling.LANCZOS)
        image = ImageOps.autocontrast(image, cutoff=1)
        image = ImageEnhance.Contrast(image).enhance(1.25)
        image = ImageEnhance.Sharpness(image).enhance(1.15)
        image.save(target, format="PNG", optimize=True)
    return target


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()
