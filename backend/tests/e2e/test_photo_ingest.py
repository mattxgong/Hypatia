"""E2E (Task 10.13a): a photographed page goes through OCR into the wiki."""

from __future__ import annotations

import io
import uuid

import pytest
from httpx import AsyncClient
from PIL import Image, ImageDraw, ImageFont
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from app.models.db_models import File, FileStatus
from app.services import wiki_engine
from app.services.prompts.ingest_prompt import INGEST_SYSTEM_PROMPT
from tests.e2e.conftest import MockLLMProvider

pytestmark = pytest.mark.asyncio

_PAGE = (
    '<wiki-page path="pages/concept/enzymes.md">\n---\ntitle: "Enzymes"\ntype: concept\n'
    "sources: []\ntags: []\n---\n\n## Definition\n\nEnzymes lower the activation energy "
    "of a reaction.\n</wiki-page>"
)


class _IngestMock(MockLLMProvider):
    async def complete(
        self, system_prompt: str, user_prompt: str, *, max_tokens: int = 8192
    ) -> str:
        if system_prompt == INGEST_SYSTEM_PROMPT:
            self.call_log.append({"system": system_prompt, "user": user_prompt})
            return _PAGE
        return await super().complete(system_prompt, user_prompt, max_tokens=max_tokens)


@pytest.fixture
def mock_llm() -> MockLLMProvider:
    return _IngestMock()


def _photo(lines: list[str]) -> bytes:
    image = Image.new("RGB", (900, 100 + 80 * len(lines)), "white")
    draw = ImageDraw.Draw(image)
    font = ImageFont.load_default(size=44)
    for i, line in enumerate(lines):
        draw.text((40, 40 + i * 80), line, fill="black", font=font)
    out = io.BytesIO()
    image.save(out, format="JPEG", quality=90)
    return out.getvalue()


async def _upload(client: AsyncClient, class_id: str, name: str, data: bytes) -> uuid.UUID:
    resp = await client.post(
        f"/api/classes/{class_id}/files",
        files={"files": (name, io.BytesIO(data), "image/jpeg")},
    )
    assert resp.status_code == 202
    return uuid.UUID(resp.json()[0]["id"])


async def test_photo_text_reaches_ingestion(
    e2e_client: AsyncClient,
    e2e_class: dict,
    e2e_session_factory: async_sessionmaker[AsyncSession],
    mock_llm: MockLLMProvider,
) -> None:
    class_id = e2e_class["id"]
    file_id = await _upload(
        e2e_client,
        class_id,
        "Photo 2026-11-27 14.03.05.jpg",
        _photo(["Enzymes lower the", "activation energy"]),
    )

    async with e2e_session_factory() as session:
        file_ = await session.get(File, file_id)
        assert file_ is not None
        assert file_.status == FileStatus.READY, file_.error_message
        result = await wiki_engine.ingest_source(session, uuid.UUID(class_id), file_id)

    assert result.success, result.error
    assert result.pages_created == ["pages/concept/enzymes.md"]
    prompts = "\n".join(call["user"] for call in mock_llm.call_log)
    assert "Enzymes lower the" in prompts
    assert "activation energy" in prompts


async def test_photo_without_text_is_kept_with_the_reason(
    e2e_client: AsyncClient,
    e2e_class: dict,
    e2e_session_factory: async_sessionmaker[AsyncSession],
) -> None:
    file_id = await _upload(e2e_client, e2e_class["id"], "blank.jpg", _photo([]))

    async with e2e_session_factory() as session:
        file_ = await session.get(File, file_id)
        assert file_ is not None
        assert file_.status == FileStatus.ERROR
        assert file_.error_message is not None
        assert "No text could be read" in file_.error_message
        assert file_.raw_path and file_.converted_path is None
