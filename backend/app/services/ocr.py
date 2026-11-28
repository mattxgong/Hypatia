"""Local OCR for photos and scanned PDF pages (Task 10.13a).

Uses RapidOCR (PP-OCR models run by onnxruntime, bundled in the wheel), so no
system install and no download. It reads printed text well and neat
handwriting reasonably; cursive comes out with a wrong word in every few.

The text-direction classifier stays off: on real photos it flipped correctly
oriented lines and read them backwards. A page that is upside down as a whole
reads with low confidence, so that case is retried at 180 degrees instead.
"""

from __future__ import annotations

import threading
from dataclasses import dataclass
from importlib.util import find_spec
from pathlib import Path
from statistics import median
from typing import Any

from PIL import Image, ImageOps

from app.utils.logging import get_logger

logger = get_logger()

#: False when the package isn't installed; images then fail with a clear reason.
OCR_AVAILABLE = find_spec("rapidocr") is not None

#: Long edge photos are shrunk to. Larger costs memory without reading better.
MAX_EDGE = 2500

#: Below this mean confidence, the image is also read upside down. Upright
#: text in the sample photos scored 0.83 or more, the same pages flipped 0.70
#: or less.
_RETRY_ROTATED_BELOW = 0.8

#: Lines read with less confidence than this are noise more often than text.
_MIN_LINE_SCORE = 0.5

_engine: Any = None
_engine_failed = False
#: One image at a time: each read can briefly use several hundred MB.
_lock = threading.Lock()


class OcrUnavailableError(RuntimeError):
    """OCR isn't installed, or its models wouldn't load."""


@dataclass(frozen=True)
class OcrText:
    """Text read from one image."""

    text: str
    #: Mean confidence of the kept lines, 0 when nothing was read.
    confidence: float
    lines: int
    #: True when the image read better turned upside down.
    rotated: bool = False


def _get_engine() -> Any:
    global _engine, _engine_failed
    if _engine is None:
        if not OCR_AVAILABLE or _engine_failed:
            raise OcrUnavailableError("OCR isn't installed")
        try:
            from rapidocr import RapidOCR

            _engine = RapidOCR(params={"Global.use_cls": False, "Global.log_level": "error"})
        except Exception as exc:
            _engine_failed = True
            logger.warning("ocr_unavailable", error=str(exc))
            raise OcrUnavailableError(f"OCR couldn't start: {exc}") from exc
    return _engine


def prepare_image(path: Path) -> Image.Image:
    """Open a photo upright (phones store rotation in EXIF), in RGB, no larger
    than MAX_EDGE on its long side. A GIF gives its first frame."""
    with Image.open(path) as opened:
        image = ImageOps.exif_transpose(opened).convert("RGB")
    image.thumbnail((MAX_EDGE, MAX_EDGE), Image.Resampling.LANCZOS)
    return image


def _layout(lines: list[tuple[Any, str]]) -> str:
    """Join detected lines, given as (box, text) in reading order, into text.

    A box is four corner points, top-left first. Boxes on the same row are
    joined with a space, and a gap taller than most lines starts a paragraph.
    """
    if not lines:
        return ""
    tops = [min(float(p[1]) for p in box) for box, _ in lines]
    bottoms = [max(float(p[1]) for p in box) for box, _ in lines]
    height = median(b - t for t, b in zip(tops, bottoms, strict=True)) or 1.0
    out = [lines[0][1]]
    for i in range(1, len(lines)):
        gap = tops[i] - bottoms[i - 1]
        if gap < -height / 2:
            out.append(" ")
        elif gap > height * 0.8:
            out.append("\n\n")
        else:
            out.append("\n")
        out.append(lines[i][1])
    return "".join(out)


def _read(engine: Any, image: Image.Image) -> tuple[OcrText, bool]:
    result = engine(image)
    kept = [
        (box, text.strip(), float(score))
        for box, text, score in zip(
            result.boxes if result.boxes is not None else (),
            result.txts or (),
            result.scores or (),
            strict=False,
        )
        if float(score) >= _MIN_LINE_SCORE and text.strip()
    ]
    confidence = sum(s for *_, s in kept) / len(kept) if kept else 0.0
    text = _layout([(box, text) for box, text, _ in kept])
    return OcrText(text=text, confidence=confidence, lines=len(kept)), bool(kept)


def read_image(image: Image.Image) -> OcrText:
    """Read the text in an upright, prepared image (see prepare_image).

    Raises OcrUnavailableError when OCR can't run.
    """
    engine = _get_engine()
    with _lock:
        upright, _ = _read(engine, image)
        if upright.confidence >= _RETRY_ROTATED_BELOW:
            return upright
        flipped, found = _read(engine, image.rotate(180))
    if found and flipped.confidence > upright.confidence:
        return OcrText(flipped.text, flipped.confidence, flipped.lines, rotated=True)
    return upright
