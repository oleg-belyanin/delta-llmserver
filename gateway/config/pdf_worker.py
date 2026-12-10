"""Изолированный процесс для одного PDF. Вход и выход — JSON."""
import base64
import io
import json
import math
import resource
import sys


def _render(path: str, name: str, max_pages: int, dpi: int, with_text: bool, max_chars: int):
    """Возвращает (число страниц, список png в base64, список текстов слоя по страницам)."""
    import pypdfium2 as pdfium  # ставится в образ чата (docker/openwebui/Dockerfile)

    pdf = pdfium.PdfDocument(path)
    try:
        total = len(pdf)
        if total > max_pages:
            raise ValueError(
                f"В файле «{name}» {total} стр., допустимо не более {max_pages}. "
                f"Разделите файл или загрузите нужные страницы."
            )
        images, texts = [], []
        for i in range(total):
            page = pdf[i]
            try:
                width, height = page.get_size()
                pixels = math.ceil(width * dpi / 72) * math.ceil(height * dpi / 72)
                if pixels <= 0 or pixels > 8_000_000:
                    raise ValueError("Слишком большой размер страницы PDF")
                bitmap = page.render(scale=dpi / 72)
                buf = io.BytesIO()
                bitmap.to_pil().convert("RGB").save(buf, format="PNG", optimize=False)
                images.append(base64.b64encode(buf.getvalue()).decode("ascii"))
                bitmap.close()
                text = ""
                if with_text:
                    tp = page.get_textpage()
                    try:
                        text = (tp.get_text_bounded() or "").strip()
                    finally:
                        tp.close()
                texts.append(text[:max_chars])
            finally:
                page.close()
        return total, images, texts
    finally:
        pdf.close()


if __name__ == "__main__":
    resource.setrlimit(resource.RLIMIT_AS, (768 << 20, 768 << 20))
    resource.setrlimit(resource.RLIMIT_CPU, (20, 20))
    try:
        json.dump(_render(*json.load(sys.stdin)), sys.stdout)
    except ValueError as exc:
        json.dump({"error": str(exc)}, sys.stdout)
