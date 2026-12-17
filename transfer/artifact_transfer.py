#!/usr/bin/env python3
import argparse
import getpass
import hashlib
import json
from pathlib import Path, PurePosixPath
import sys
import urllib.error
import urllib.request
from urllib.parse import quote, urlsplit

DEFAULT_GITHUB_REPOSITORY = "oleg-belyanin/delta-llmserver"
DEFAULT_AK_BASE_URL = "https://repo.delta.local"
DEFAULT_AK_REPOSITORY = "llmserver"
USER_AGENT = "delta-llmserver-transfer/1.0"


def fail(message):
    raise SystemExit(f"ОШИБКА: {message}")


def safe_name(value):
    if not value or value in (".", "..") or Path(value).name != value or "\\" in value:
        fail(f"небезопасное имя файла: {value!r}")
    return value


def safe_remote_path(value):
    path = PurePosixPath(value)
    if not value or path.is_absolute() or ".." in path.parts or "\\" in value:
        fail(f"небезопасный путь артефакта: {value!r}")
    return str(path)


def token_if_needed(auth, prompt):
    return getpass.getpass(prompt) if auth else ""


def request(url, token="", method="GET", data=None, accept=""):
    headers = {"User-Agent": USER_AGENT}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if accept:
        headers["Accept"] = accept
    if data is not None:
        headers["Content-Type"] = "application/octet-stream"
    return urllib.request.Request(url, data=data, method=method, headers=headers)


def open_url(req):
    try:
        if (urlsplit(req.full_url).hostname or "").lower() in ("localhost", "127.0.0.1", "::1"):
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            return opener.open(req, timeout=120)
        return urllib.request.urlopen(req, timeout=120)
    except urllib.error.HTTPError as exc:
        body = exc.read(300).decode("utf-8", errors="replace")
        fail(f"HTTP {exc.code}: {req.full_url}: {body}")
    except urllib.error.URLError as exc:
        fail(f"{req.full_url}: {exc.reason}")


def download(url, destination, token="", accept=""):
    destination = Path(destination)
    partial = destination.with_name(destination.name + ".part")
    with open_url(request(url, token=token, accept=accept)) as response, partial.open("wb") as output:
        while True:
            chunk = response.read(1024 * 1024)
            if not chunk:
                break
            output.write(chunk)
    partial.replace(destination)
    print(f"скачано: {destination} ({destination.stat().st_size} байт)")


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def github_release(args):
    token = token_if_needed(args.auth, "GitHub token (ввод скрыт): ")
    repository = args.repository
    tag = safe_name(args.tag)
    api_url = f"https://api.github.com/repos/{repository}/releases/tags/{quote(tag)}"
    with open_url(request(api_url, token=token, accept="application/vnd.github+json")) as response:
        release = json.load(response)
    assets = release.get("assets") or []
    if not assets:
        fail("в GitHub Release нет файлов")
    args.output.mkdir(parents=True, exist_ok=True)
    for asset in assets:
        name = safe_name(asset["name"])
        if token:
            url = asset["url"]
            accept = "application/octet-stream"
        else:
            url = asset["browser_download_url"]
            accept = ""
        download(url, args.output / name, token=token, accept=accept)


def ak_urls(args):
    base = args.base_url.rstrip("/")
    repository = quote(safe_name(args.repository))
    prefix = safe_remote_path(args.remote_path)
    return base, repository, prefix


def ak_upload(args):
    base, repository, prefix = ak_urls(args)
    token = getpass.getpass("Artifact Keeper publisher token (ввод скрыт): ")
    if not token:
        fail("publisher token не задан")
    files = sorted(path for path in args.input.iterdir() if path.is_file())
    if not files:
        fail(f"в {args.input} нет файлов")
    for path in files:
        name = safe_name(path.name)
        remote = f"{prefix}/{name}"
        url = f"{base}/api/v1/repositories/{repository}/artifacts/{quote(remote, safe='/')}"
        with open_url(request(url, token=token, method="PUT", data=path.read_bytes())) as response:
            response.read()
        print(f"загружено: {remote}")


def ak_download(args):
    base, repository, prefix = ak_urls(args)
    token = token_if_needed(args.auth, "Artifact Keeper reader token (ввод скрыт): ")
    args.output.mkdir(parents=True, exist_ok=True)
    archive = safe_name(args.archive)
    checksum = safe_name(archive + ".sha256")
    for name in (archive, checksum):
        remote = f"{prefix}/{name}"
        url = f"{base}/api/v1/repositories/{repository}/download/{quote(remote, safe='/')}"
        download(url, args.output / name, token=token)
    expected = (args.output / checksum).read_text(encoding="utf-8").split()[0].lower()
    actual = sha256(args.output / archive)
    if len(expected) != 64 or any(c not in "0123456789abcdef" for c in expected) or actual != expected:
        (args.output / archive).unlink(missing_ok=True)
        fail(f"SHA-256 не совпадает для {archive}")
    print(f"SHA-256 проверен: {archive}")


def verify(args):
    sums = args.directory / args.sums
    for line in sums.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        expected, name = line.split(maxsplit=1)
        name = safe_name(name.lstrip("*"))
        actual = sha256(args.directory / name)
        if actual != expected.lower():
            fail(f"SHA-256 не совпадает: {name}")
        print(f"ok: {name}")


def parser():
    result = argparse.ArgumentParser(description="Перенос релиза между GitHub, Artifact Keeper и закрытым контуром")
    sub = result.add_subparsers(dest="command", required=True)

    github = sub.add_parser("github-release")
    github.add_argument("--repository", default=DEFAULT_GITHUB_REPOSITORY)
    github.add_argument("--tag", required=True)
    github.add_argument("--output", type=Path, required=True)
    github.add_argument("--auth", action="store_true")
    github.set_defaults(func=github_release)

    upload = sub.add_parser("ak-upload")
    upload.add_argument("--base-url", default=DEFAULT_AK_BASE_URL)
    upload.add_argument("--repository", default=DEFAULT_AK_REPOSITORY)
    upload.add_argument("--remote-path", required=True)
    upload.add_argument("--input", type=Path, required=True)
    upload.set_defaults(func=ak_upload)

    fetch = sub.add_parser("ak-download")
    fetch.add_argument("--base-url", default=DEFAULT_AK_BASE_URL)
    fetch.add_argument("--repository", default=DEFAULT_AK_REPOSITORY)
    fetch.add_argument("--remote-path", required=True)
    fetch.add_argument("--archive", required=True)
    fetch.add_argument("--output", type=Path, required=True)
    fetch.add_argument("--auth", action="store_true")
    fetch.set_defaults(func=ak_download)

    check = sub.add_parser("verify")
    check.add_argument("--directory", type=Path, required=True)
    check.add_argument("--sums", default="SHA256SUMS")
    check.set_defaults(func=verify)
    return result


def main():
    args = parser().parse_args()
    if getattr(args, "input", None) is not None and not args.input.is_dir():
        fail(f"нет каталога {args.input}")
    args.func(args)


if __name__ == "__main__":
    main()
