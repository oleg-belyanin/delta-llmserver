"""
title: PDF в картинки страниц
author: DeltaChat
version: 1.1
description: Каждая страница прикреплённого pdf превращается в картинку и передаётся модели вместе с текстовым слоем (если он есть). Распознавание текста (OCR) не используется: сканы модель читает как изображение.
"""

import asyncio
import json
import os
import subprocess
import sys
from types import SimpleNamespace
from typing import Optional

from pydantic import BaseModel, Field


def _is_pdf(item: dict) -> bool:
    if not isinstance(item, dict) or item.get("type") not in (None, "file"):
        return False
    f = item.get("file") or {}
    name = (item.get("name") or f.get("filename") or "").lower()
    ctype = ((f.get("meta") or {}).get("content_type") or "").lower()
    return name.endswith(".pdf") or ctype == "application/pdf"


def _file_id(item: dict) -> Optional[str]:
    return item.get("id") or (item.get("file") or {}).get("id")


def _render(*args):
    try:
        result = subprocess.run(
            [sys.executable, "-I", "/pdf_worker.py"], input=json.dumps(args),
            capture_output=True, text=True, timeout=30, check=True, env={},
        )
        data = json.loads(result.stdout)
    except (subprocess.SubprocessError, json.JSONDecodeError) as exc:
        raise ValueError("Не удалось безопасно обработать PDF") from exc
    if isinstance(data, dict):
        raise ValueError(data["error"])
    return data


class Filter:
    class Valves(BaseModel):
        priority: int = Field(default=0, description="Порядок среди фильтров")
        max_pages: int = Field(default=10, description="Не больше стольких страниц в одном pdf")
        dpi: int = Field(default=150, description="Разрешение страниц (150 ≈ 1240×1754 для A4)")
        include_text_layer: bool = Field(default=True, description="Прикладывать текст, вшитый в pdf, для сверки цифр")
        max_text_chars_per_page: int = Field(default=6000, description="Обрезать текстовый слой страницы")
        max_images_total: int = Field(default=0, description="Предел картинок в запросе; 0 = взять QWEN_MAX_IMAGES_PER_PROMPT")

    _slots = asyncio.Semaphore(2)

    def __init__(self):
        self.valves = self.Valves()

    async def inlet(self, body: dict, __user__: Optional[dict] = None, __metadata__: Optional[dict] = None) -> dict:
        from open_webui.models.files import Files
        from open_webui.storage.provider import Storage
        from open_webui.utils.access_control.files import has_access_to_file

        v = self.valves
        meta_files = (body.get("metadata") or {}).get("files") or []
        body_files = body.get("files") or []
        pdfs, seen = [], set()
        for item in list(body_files) + list(meta_files):
            fid = _file_id(item) if _is_pdf(item) else None
            if fid and fid not in seen:
                seen.add(fid)
                pdfs.append(fid)
        if not pdfs:
            return body

        messages = body.get("messages") or []
        idx = next((i for i in range(len(messages) - 1, -1, -1) if messages[i].get("role") == "user"), None)
        if idx is None:
            return body

        content = messages[idx].get("content") or ""
        parts = [{"type": "text", "text": content}] if isinstance(content, str) else list(content)
        existing = sum(1 for p in parts if isinstance(p, dict) and p.get("type") == "image_url")

        limit = v.max_images_total or int(os.environ.get("QWEN_MAX_IMAGES_PER_PROMPT", "10") or 10)
        added_text, added_images = [], []
        user_id = (__user__ or {}).get("id")
        if not user_id:
            raise ValueError("Для доступа к PDF требуется авторизация")
        user = SimpleNamespace(id=user_id, role=__user__.get("role"))
        for fid in pdfs:
            if not await has_access_to_file(fid, "read", user):
                raise ValueError("Нет доступа к PDF")
            record = await Files.get_file_by_id(fid)
            if not record or not (record.filename or "").lower().endswith(".pdf"):
                raise ValueError("PDF недоступен")
            remaining = limit - existing - len(added_images)
            if remaining <= 0:
                raise ValueError("Превышен лимит изображений")
            name = record.filename
            local = await asyncio.to_thread(Storage.get_file, record.path)
            async with self._slots:
                total, images, texts = await asyncio.to_thread(
                    _render, local, name, min(v.max_pages, remaining), v.dpi, v.include_text_layer, v.max_text_chars_per_page
                )
            if existing + len(added_images) + len(images) > limit:
                raise ValueError(
                    f"В запросе слишком много страниц и картинок: допустимо не более {limit} в сумме. "
                    f"Файл «{name}»: {total} стр."
                )
            added_images.extend(images)
            block = [
                f"[Вложен pdf «{name}», страниц: {total}. Страницы приложены как картинки по порядку. "
                f"Текст, вшитый в файл, может быть неполным или с перепутанным порядком слов: при расхождении с картинкой верь картинке.]"
            ]
            for n, t in enumerate(texts, 1):
                if len(t) >= 30:
                    block.append(f"Текст, вшитый в файл, страница {n}:\n{t}")
            added_text.append("\n\n".join(block))

        if not added_images:
            return body

        text_idx = next((i for i, p in enumerate(parts) if isinstance(p, dict) and p.get("type") == "text"), None)
        extra = "\n\n".join(added_text)
        if text_idx is None:
            parts.insert(0, {"type": "text", "text": extra})
        else:
            parts[text_idx] = {"type": "text", "text": (parts[text_idx].get("text") or "") + "\n\n" + extra}
        for b64 in added_images:
            parts.append({"type": "image_url", "image_url": {"url": f"data:image/png;base64,{b64}"}})
        messages[idx]["content"] = parts

        # pdf уже переданы картинками: убираем их из списка файлов, чтобы чат не разбирал их повторно
        def _strip(lst):
            return [it for it in lst if not (_is_pdf(it) and _file_id(it) in seen)]

        if "files" in body:
            body["files"] = _strip(body["files"])
        if isinstance(body.get("metadata"), dict) and "files" in body["metadata"]:
            body["metadata"]["files"] = _strip(body["metadata"]["files"])
        return body
