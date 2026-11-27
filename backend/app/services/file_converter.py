"""Document-to-markdown conversion via MarkItDown (Task 2.2).

Wraps Microsoft's `markitdown <https://github.com/microsoft/markitdown>`_
library to turn documents, spreadsheets, presentations, and images into
markdown. Conversion is best-effort per file: a corrupted or unsupported
input produces a failed :class:`ConversionResult` rather than raising, so
callers (e.g. a background file-processing task) can record the failure on
the ``File`` row instead of crashing the pipeline.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from dataclasses import dataclass, field
from io import StringIO
from pathlib import Path
from typing import Any
from uuid import UUID

import pypdfium2 as pdfium
from markitdown import MarkItDown
from markitdown._exceptions import MarkItDownException
from pdfminer.converter import TextConverter
from pdfminer.layout import LAParams
from pdfminer.pdffont import PDFFont
from pdfminer.pdfinterp import PDFPageInterpreter, PDFResourceManager
from pdfminer.pdfpage import PDFPage
from pdfminer.psexceptions import PSException
from PIL import Image
from sqlalchemy.ext.asyncio import AsyncSession

from app.models.db_models import FileStatus, FileType
from app.services import ocr, video_processor
from app.services.summary_generator import generate_document_summary, summary_path_for
from app.services.video_processor import ProcessingResult, update_file_status
from app.utils.logging import get_logger

logger = get_logger()

_converter: MarkItDown | None = None


def _get_converter() -> MarkItDown:
    """Return a lazily-created, process-wide MarkItDown instance.

    MarkItDown's constructor eagerly loads its converter plugins, so it is
    reused across calls instead of being recreated per file.
    """
    global _converter
    if _converter is None:
        _converter = MarkItDown()
    return _converter


@dataclass
class ConversionResult:
    """Result of converting a single file to markdown."""

    success: bool
    markdown_text: str = ""
    metadata: dict[str, Any] = field(default_factory=dict)
    error: str | None = None


# LaTeX PDFs often embed Computer Modern math fonts without a Unicode map, so
# pdfminer can only emit "(cid:N)". N is the glyph's slot in the TeX encoding.
_CMEX_GLYPHS: dict[int, str] = {
    **dict.fromkeys((0x00, 0x10, 0x12, 0x20), "("),
    **dict.fromkeys((0x01, 0x11, 0x13, 0x21), ")"),
    **dict.fromkeys((0x02, 0x14, 0x22, 0x68), "["),
    **dict.fromkeys((0x03, 0x15, 0x23, 0x69), "]"),
    **dict.fromkeys((0x04, 0x16, 0x24, 0x6A), "⌊"),
    **dict.fromkeys((0x05, 0x17, 0x25, 0x6B), "⌋"),
    **dict.fromkeys((0x06, 0x18, 0x26, 0x6C), "⌈"),
    **dict.fromkeys((0x07, 0x19, 0x27, 0x6D), "⌉"),
    **dict.fromkeys((0x08, 0x1A, 0x28, 0x6E), "{"),
    **dict.fromkeys((0x09, 0x1B, 0x29, 0x6F), "}"),
    **dict.fromkeys((0x0A, 0x1C, 0x2A, 0x44), "⟨"),
    **dict.fromkeys((0x0B, 0x1D, 0x2B, 0x45), "⟩"),
    0x0C: "|",
    0x0D: "‖",
    **dict.fromkeys((0x0E, 0x1E, 0x2C), "/"),
    **dict.fromkeys((0x0F, 0x1F, 0x2D), "\\"),
    **dict.fromkeys((0x48, 0x49), "∮"),
    **dict.fromkeys((0x4C, 0x4D), "⨁"),
    **dict.fromkeys((0x4E, 0x4F), "⨂"),
    **dict.fromkeys((0x50, 0x58), "∑"),
    **dict.fromkeys((0x51, 0x59), "∏"),
    **dict.fromkeys((0x52, 0x5A), "∫"),
    **dict.fromkeys((0x53, 0x5B), "⋃"),
    **dict.fromkeys((0x54, 0x5C), "⋂"),
    **dict.fromkeys((0x56, 0x5E), "⋀"),
    **dict.fromkeys((0x57, 0x5F), "⋁"),
    **dict.fromkeys((0x60, 0x61), "∐"),
    **dict.fromkeys((0x70, 0x71, 0x72, 0x73, 0x74), "√"),
}
_CMSY_GLYPHS: dict[int, str] = dict(
    enumerate(
        "−·×∗÷⋄±∓⊕⊖⊗⊘⊙◯∘•≍≡⊆⊇≤≥⪯⪰∼≈⊂⊃≪≫≺≻←→↑↓↔↗↘≃⇐⇒⇑⇓⇔↖↙∝′∞∈∋△▽/|∀∃¬∅ℜℑ⊤⊥"
        "ℵ𝒜ℬ𝒞𝒟ℰℱ𝒢ℋℐ𝒥𝒦ℒℳ𝒩𝒪𝒫𝒬ℛ𝒮𝒯𝒰𝒱𝒲𝒳𝒴𝒵∪∩⊎∧∨⊢⊣⌊⌋⌈⌉{}⟨⟩|‖↕⇕\\≀√⨿∇∫⊔⊓⊑⊒§†‡¶♣♦♥♠"
    )
)
_LIGATURES = str.maketrans({"ﬀ": "ff", "ﬁ": "fi", "ﬂ": "fl", "ﬃ": "ffi", "ﬄ": "ffl"})

#: Heads each page of a converted PDF; the wiki schema tells the LLM to cite it.
PDF_PAGE_MARKER = "**[Page {}]**"


class _TexAwareTextConverter(TextConverter):
    def handle_undefined_char(self, font: PDFFont, cid: int) -> str:
        name = (getattr(font, "fontname", "") or "").split("+")[-1].upper()
        if name.startswith("CMEX"):
            glyph = _CMEX_GLYPHS.get(cid)
        elif name.startswith("CMSY"):
            glyph = _CMSY_GLYPHS.get(cid)
        else:
            glyph = None
        return glyph if glyph is not None else super().handle_undefined_char(font, cid)


#: A PDF page with fewer visible characters than this has no text layer
#: (a scan, or a photo saved as PDF), so its text is read by OCR.
_SCANNED_PAGE_CHARS = 10

#: Rendered pages for OCR are this many pixels on their long edge.
_SCAN_RENDER_EDGE = 2000

_OCR_PAGE_NOTE = "*This page's text was read by OCR and may contain mistakes.*"
_OCR_IMAGE_NOTE = (
    "*Text read from this image by OCR. It may contain mistakes, especially in handwriting.*"
)


def _ocr_pdf_pages(file_path: Path, pages: list[int]) -> dict[int, str]:
    """OCR the given (0-based) pages of a PDF. Pages with no text are left out."""
    texts: dict[int, str] = {}
    pdf = pdfium.PdfDocument(file_path)
    try:
        for index in pages:
            page = pdf[index]
            try:
                width, height = page.get_size()
                scale = min(_SCAN_RENDER_EDGE / max(width, height, 1.0), 4.0)
                image = page.render(scale=scale).to_pil().convert("RGB")
            finally:
                page.close()
            text = ocr.read_image(image).text
            if text:
                texts[index] = text
    finally:
        pdf.close()
    return texts


def _extract_pdf_text(file_path: Path) -> tuple[str, list[int]]:
    """Extract reading-order prose from a PDF.

    MarkItDown's PDF converter guesses at borderless tables from word
    positions; on math-heavy papers that turns prose into bogus tables and
    drops inter-word spaces, so PDFs use pdfminer's text layout directly.

    Each page starts with a ``**[Page N]**`` marker so wiki citations can
    point at the page a claim came from. Pages without a text layer are read
    by OCR when it's available; their numbers (1-based) are returned too.
    """
    rsrcmgr = PDFResourceManager()
    out = StringIO()
    device = _TexAwareTextConverter(rsrcmgr, out, laparams=LAParams())
    pages: list[str] = []
    try:
        interpreter = PDFPageInterpreter(rsrcmgr, device)
        with file_path.open("rb") as fp:
            for page in PDFPage.get_pages(fp):
                interpreter.process_page(page)
                pages.append(out.getvalue())
                out.seek(0)
                out.truncate()
    finally:
        device.close()

    scanned = [
        i for i, text in enumerate(pages) if len("".join(text.split())) < _SCANNED_PAGE_CHARS
    ]
    read: dict[int, str] = {}
    if scanned:
        try:
            read = _ocr_pdf_pages(file_path, scanned)
        except ocr.OcrUnavailableError as exc:
            logger.warning("pdf_ocr_skipped", file=str(file_path), error=str(exc))
        except pdfium.PdfiumError as exc:
            logger.warning("pdf_ocr_failed", file=str(file_path), error=str(exc))
    for index, text in read.items():
        pages[index] = f"{_OCR_PAGE_NOTE}\n\n{text}\n\n"

    body = "".join(
        f"{PDF_PAGE_MARKER.format(number)}\n\n{text}" for number, text in enumerate(pages, start=1)
    )
    markdown = body.replace("\f", "\n\n").translate(_LIGATURES).strip() + "\n"
    return markdown, sorted(i + 1 for i in read)


def _convert_image(file_path: Path, output_path: Path) -> ConversionResult:
    """Read a photo's text by OCR. An image with no readable text fails, with
    the reason, rather than giving the wiki an empty source to write about."""
    if not ocr.OCR_AVAILABLE:
        return ConversionResult(
            success=False, error="OCR isn't installed, so text in images can't be read."
        )
    try:
        found = ocr.read_image(ocr.prepare_image(file_path))
    except ocr.OcrUnavailableError as exc:
        return ConversionResult(success=False, error=str(exc))
    except (OSError, Image.DecompressionBombError) as exc:
        logger.warning("image_open_failed", file=str(file_path), error=str(exc))
        return ConversionResult(success=False, error=f"The image couldn't be opened: {exc}")
    if not found.text:
        return ConversionResult(
            success=False,
            error=(
                "No text could be read from this image. Printed text and neat handwriting "
                "in good light read best."
            ),
        )

    markdown_text = f"{_OCR_IMAGE_NOTE}\n\n{found.text}\n"
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(markdown_text, encoding="utf-8")
    metadata: dict[str, Any] = {
        "source_filename": file_path.name,
        "source_extension": file_path.suffix.lower(),
        "title": None,
        "word_count": len(found.text.split()),
        "char_count": len(found.text),
        "ocr": {
            "confidence": round(found.confidence, 3),
            "lines": found.lines,
            "rotated": found.rotated,
        },
    }
    logger.info(
        "image_ocr_done",
        file=str(file_path),
        lines=found.lines,
        confidence=metadata["ocr"]["confidence"],
        rotated=found.rotated,
    )
    return ConversionResult(success=True, markdown_text=markdown_text, metadata=metadata)


def convert_document(file_path: Path, output_path: Path) -> ConversionResult:
    """Convert ``file_path`` to markdown and write the result to ``output_path``.

    Supports PDF, DOCX, PPTX, XLSX, CSV, HTML, images (EXIF/OCR), plain text,
    and markdown (passthrough) -- anything MarkItDown's installed converters
    support. On failure (unsupported format, corrupted file), returns a
    :class:`ConversionResult` with ``success=False`` and no file is written.
    """
    title: str | None = None
    ocr_pages: list[int] = []
    try:
        if file_path.suffix.lower() == ".pdf":
            markdown_text, ocr_pages = _extract_pdf_text(file_path)
        else:
            result = _get_converter().convert(file_path)
            markdown_text = result.markdown
            title = result.title
    except (MarkItDownException, PSException, OSError) as exc:
        logger.warning("document_conversion_failed", file=str(file_path), error=str(exc))
        return ConversionResult(success=False, error=str(exc))

    metadata: dict[str, Any] = {
        "source_filename": file_path.name,
        "source_extension": file_path.suffix.lower(),
        "title": title,
        "word_count": len(markdown_text.split()),
        "char_count": len(markdown_text),
    }
    if ocr_pages:
        metadata["ocr_pages"] = ocr_pages

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(markdown_text, encoding="utf-8")

    logger.info(
        "document_converted",
        file=str(file_path),
        output=str(output_path),
        word_count=metadata["word_count"],
    )
    return ConversionResult(success=True, markdown_text=markdown_text, metadata=metadata)


_VIDEO_EXTENSIONS = {".mp4", ".avi", ".mov", ".mkv"}
_AUDIO_EXTENSIONS = {".mp3", ".wav", ".m4a"}
_IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".gif", ".webp"}
_TEXT_EXTENSIONS = {".md", ".markdown", ".txt"}


def classify_file_type(filename: str) -> FileType:
    """Map a filename extension to a FileType, used both to tag a newly
    uploaded File row and to route it to a pipeline in process_file.
    """
    suffix = Path(filename).suffix.lower()
    if suffix in _VIDEO_EXTENSIONS:
        return FileType.VIDEO
    if suffix in _AUDIO_EXTENSIONS:
        return FileType.AUDIO
    if suffix == ".pdf":
        return FileType.PDF
    if suffix == ".docx":
        return FileType.DOCX
    if suffix == ".pptx":
        return FileType.PPTX
    if suffix == ".xlsx":
        return FileType.XLSX
    if suffix in _IMAGE_EXTENSIONS:
        return FileType.IMAGE
    if suffix in _TEXT_EXTENSIONS:
        return FileType.MARKDOWN
    return FileType.OTHER


def _decode_text(raw: bytes) -> str:
    """Text files are usually UTF-8, but notes saved on Windows are often cp1252."""
    for encoding in ("utf-8-sig", "cp1252"):
        try:
            return raw.decode(encoding)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


def _passthrough_markdown(file_path: Path, output_path: Path) -> ConversionResult:
    """Copy a markdown/text file to converted/ with a small frontmatter header.

    Markdown/text files need no MarkItDown conversion -- passthrough avoids
    MarkItDown reformatting content that is already the target format.
    """
    text = _decode_text(file_path.read_bytes())
    frontmatter = f"---\nsource: {file_path.name}\ntype: passthrough\n---\n\n"
    markdown_text = frontmatter + text

    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(markdown_text, encoding="utf-8")

    metadata: dict[str, Any] = {
        "source_filename": file_path.name,
        "source_extension": file_path.suffix.lower(),
        "word_count": len(text.split()),
        "char_count": len(text),
    }
    return ConversionResult(success=True, markdown_text=markdown_text, metadata=metadata)


async def process_file(
    session: AsyncSession,
    file_id: UUID,
    file_path: Path,
    output_path: Path,
    *,
    on_progress: Callable[[int], None] | None = None,
) -> ProcessingResult:
    """Dispatch a File to the right conversion pipeline by extension (Task 2.7).

    Video/audio go to video_processor.process_video, which updates the File
    row itself. Everything else goes through convert_document (MarkItDown) or,
    for markdown/text, the lighter passthrough helper above; either way this
    function updates the File row via update_file_status since convert_document
    has no DB awareness. Never raises: failures are recorded on the File row,
    matching process_video contract.
    """
    file_type = classify_file_type(file_path.name)

    if file_type in (FileType.VIDEO, FileType.AUDIO):
        return await video_processor.process_video(
            session, file_id, file_path, output_path, on_progress=on_progress
        )

    convert = {
        FileType.MARKDOWN: _passthrough_markdown,
        FileType.IMAGE: _convert_image,
    }.get(file_type, convert_document)
    try:
        # In a thread: MarkItDown and pdfminer are synchronous and can take
        # minutes on a large PDF, which would stall every request meanwhile.
        result = await asyncio.to_thread(convert, file_path, output_path)
        if result.success:
            summary_text = generate_document_summary(
                result.markdown_text, result.metadata, file_path.name
            )
            await asyncio.to_thread(
                summary_path_for(output_path).write_text, summary_text, encoding="utf-8"
            )
    except Exception as exc:
        logger.exception("file_conversion_failed", file_id=str(file_id))
        result = ConversionResult(success=False, error=str(exc) or type(exc).__name__)

    if not result.success:
        await update_file_status(session, file_id, FileStatus.ERROR, error_message=result.error)
        return ProcessingResult(success=False, error=result.error)

    await update_file_status(session, file_id, FileStatus.READY, converted_path=str(output_path))
    return ProcessingResult(success=True, converted_path=output_path, metadata=result.metadata)
