"""Task 10.13a: OCR of photos and scanned PDF pages.

The engine tests read text rendered at test time with Pillow's bundled font,
so they need no fixture files and run the real RapidOCR models.
"""

from __future__ import annotations

from pathlib import Path

import pytest
from PIL import Image, ImageDraw, ImageFont

from app.services import file_converter, ocr

_LINES = ["Mitochondria produce ATP", "through cellular respiration"]


def _page(lines: list[str] = _LINES, size: tuple[int, int] = (900, 260)) -> Image.Image:
    image = Image.new("RGB", size, "white")
    draw = ImageDraw.Draw(image)
    font = ImageFont.load_default(size=44)
    for i, line in enumerate(lines):
        draw.text((40, 40 + i * 80), line, fill="black", font=font)
    return image


def _words(text: str) -> set[str]:
    return set(text.lower().split())


def _box(top: float, bottom: float, left: float = 0, right: float = 100) -> list[list[float]]:
    return [[left, top], [right, top], [right, bottom], [left, bottom]]


def test_layout_joins_rows_and_breaks_paragraphs() -> None:
    text = ocr._layout(
        [
            (_box(0, 20), "Kinetic"),
            (_box(2, 21, 120, 200), "energy"),  # same row
            (_box(26, 46), "is energy of motion."),  # next line
            (_box(90, 110), "Potential energy"),  # after a gap: new paragraph
        ]
    )
    assert text == "Kinetic energy\nis energy of motion.\n\nPotential energy"
    assert ocr._layout([]) == ""


def test_prepare_image_applies_exif_rotation_and_downscales(tmp_path: Path) -> None:
    exif = Image.Exif()
    exif[0x0112] = 6  # stored sideways: rotate 90 degrees to show it
    path = tmp_path / "phone.jpg"
    Image.new("RGB", (6000, 3000), "white").save(path, exif=exif)

    image = ocr.prepare_image(path)
    assert image.size == (ocr.MAX_EDGE // 2, ocr.MAX_EDGE)
    assert image.mode == "RGB"


def test_prepare_image_takes_a_gifs_first_frame(tmp_path: Path) -> None:
    path = tmp_path / "board.gif"
    frames = [Image.new("P", (40, 30), i) for i in range(2)]
    frames[0].save(path, save_all=True, append_images=frames[1:])
    assert ocr.prepare_image(path).size == (40, 30)


def test_reads_printed_text() -> None:
    found = ocr.read_image(_page())
    assert {"mitochondria", "atp", "respiration"} <= _words(found.text)
    assert len(found.text.splitlines()) == 2
    assert found.confidence > 0.8
    assert not found.rotated


def test_an_upside_down_page_is_turned_and_read() -> None:
    found = ocr.read_image(_page().rotate(180))
    assert found.rotated
    assert {"mitochondria", "respiration"} <= _words(found.text)


def test_image_converts_to_markdown_with_an_ocr_note(tmp_path: Path) -> None:
    source = tmp_path / "Photo 2026-11-27.jpg"
    _page().save(source)
    output = tmp_path / "converted" / "photo.md"

    result = file_converter._convert_image(source, output)

    assert result.success, result.error
    assert result.markdown_text.startswith("*Text read from this image by OCR.")
    assert "Mitochondria" in output.read_text(encoding="utf-8")
    assert result.metadata["ocr"]["lines"] == 2
    assert result.metadata["word_count"] == 6


def test_image_without_text_fails_with_the_reason(tmp_path: Path) -> None:
    source = tmp_path / "blank.png"
    Image.new("RGB", (400, 300), "white").save(source)
    output = tmp_path / "out.md"

    result = file_converter._convert_image(source, output)

    assert not result.success
    assert result.error is not None and "No text could be read" in result.error
    assert not output.exists()


def test_unreadable_image_fails(tmp_path: Path) -> None:
    source = tmp_path / "broken.jpg"
    source.write_bytes(b"not an image")
    result = file_converter._convert_image(source, tmp_path / "out.md")
    assert not result.success
    assert result.error is not None and "couldn't be opened" in result.error


def test_without_ocr_images_fail_and_pdfs_keep_their_text_layer(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(ocr, "OCR_AVAILABLE", False)
    monkeypatch.setattr(ocr, "_engine", None)
    source = tmp_path / "photo.png"
    _page().save(source)
    result = file_converter._convert_image(source, tmp_path / "out.md")
    assert not result.success
    assert result.error is not None and "isn't installed" in result.error

    scan = tmp_path / "scan.pdf"
    _page().save(scan)
    converted = file_converter.convert_document(scan, tmp_path / "scan.md")
    assert converted.success
    assert "ocr_pages" not in converted.metadata


def test_scanned_pdf_pages_are_read_by_ocr(tmp_path: Path) -> None:
    scan = tmp_path / "scan.pdf"
    first = _page()
    second = _page(["Photosynthesis happens", "in chloroplasts"])
    first.save(scan, save_all=True, append_images=[second])
    output = tmp_path / "scan.md"

    result = file_converter.convert_document(scan, output)

    assert result.success, result.error
    assert result.metadata["ocr_pages"] == [1, 2]
    text = result.markdown_text
    assert text.index("**[Page 1]**") < text.index("Mitochondria")
    assert text.index("**[Page 2]**") < text.index("chloroplasts")
    assert "\n\n**[Page 2]**" in text
    assert text.count("read by OCR") == 2
