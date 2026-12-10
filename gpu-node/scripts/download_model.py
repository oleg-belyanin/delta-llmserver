"""Скачивает модель с Hugging Face и сверяет контрольные суммы файлов.

Запускается внутри образа vLLM (там уже есть huggingface_hub):
  python3 download_model.py <репозиторий> <ревизия|-> <каталог_моделей>

Файлы кладутся в <каталог_моделей>/revisions/<репозиторий>/<коммит>. Последняя строка вывода: REVISION=<коммит>.
Повторный запуск с той же ревизией проверку пропускает (VERIFY_MODEL=1 — принудительно).
"""
import hashlib
import json
import os
import sys

from huggingface_hub import HfApi, snapshot_download

repo, rev, root = sys.argv[1], sys.argv[2], sys.argv[3]
rev = None if rev in ("", "-") else rev

token = os.environ.get("HF_TOKEN") or None

api = HfApi(token=token)
info = api.model_info(repo, revision=rev, files_metadata=True)
sha = info.sha
if not sha or not all(c in "0123456789abcdef" for c in sha) or len(sha) != 40:
    sys.exit("Неверная ревизия модели")
target = os.path.join(root, "revisions", repo, sha)
marker = os.path.join(target, ".verified.json")
print(f"репозиторий {repo}, ревизия {sha}", flush=True)

if os.path.exists(marker) and os.environ.get("VERIFY_MODEL") != "1":
    try:
        if json.load(open(marker))["revision"] == sha:
            print("файлы уже скачаны и проверены ранее — пропускаю", flush=True)
            print(f"REVISION={sha}")
            sys.exit(0)
    except Exception:
        pass

os.makedirs(target, exist_ok=True)
if not os.path.exists(marker):
    snapshot_download(
        repo_id=repo, revision=sha, local_dir=target, token=token,
        ignore_patterns=["*.gguf", "original/*", "*.msgpack", "*.h5", "*.onnx"],
    )

bad = []
for f in info.siblings:
    lfs = getattr(f, "lfs", None)
    if not lfs:
        continue
    want = lfs["sha256"] if isinstance(lfs, dict) else lfs.sha256
    path = os.path.join(target, f.rfilename)
    if not os.path.exists(path):
        if f.rfilename.endswith((".gguf", ".msgpack", ".h5", ".onnx")) or f.rfilename.startswith("original/"):
            continue
        bad.append(f"{f.rfilename}: файла нет")
        continue
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(16 * 1024 * 1024), b""):
            h.update(chunk)
    if h.hexdigest() != want:
        bad.append(f"{f.rfilename}: контрольная сумма не совпала")
    else:
        print(f"  sha256 ок: {f.rfilename}", flush=True)

if bad:
    print("ОШИБКА проверки:\n  " + "\n  ".join(bad), file=sys.stderr)
    sys.exit(2)

if not os.path.exists(marker):
    temp = marker + f".{os.getpid()}"
    with open(temp, "w") as fp:
        json.dump({"revision": sha, "repo": repo}, fp)
    os.replace(temp, marker)
print(f"REVISION={sha}")
