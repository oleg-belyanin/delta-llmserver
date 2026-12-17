import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest
from types import SimpleNamespace
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("artifact_transfer", ROOT / "transfer/artifact_transfer.py")
transfer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(transfer)


class ArtifactTransferTests(unittest.TestCase):
    def test_active_transfer_scripts_do_not_use_artifact_keeper(self):
        import_script = (ROOT / "transfer/import-internal.sh").read_text(encoding="utf-8")
        download_script = (ROOT / "transfer/download-internal.sh").read_text(encoding="utf-8")
        self.assertNotIn("ak-upload", import_script)
        self.assertNotIn("ak-download", download_script)
        self.assertNotIn("repo.delta.local", import_script + download_script)
        self.assertIn("github-release", download_script)
        self.assertIn("verify --directory", download_script)

    def test_ghcr_login_uses_environment_and_password_stdin(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            calls = root / "calls"
            docker = root / "docker"
            docker.write_text("""#!/bin/bash
printf '%s\n' "$*" >> "$CALLS"
case "$*" in
  "login ghcr.io"*) sha256sum >> "$CALLS" ;;
  "image inspect "*) echo amd64 ;;
esac
exit 0
""", encoding="utf-8")
            docker.chmod(0o700)
            env = {
                **os.environ,
                "PATH": f"{root}:{os.environ['PATH']}",
                "CALLS": str(calls),
                "VERSION": "v-test",
                "GH_USER": "synthetic-user",
                "GH_PAT": "synthetic-pat",
            }
            result = subprocess.run(
                ["bash", "transfer/import-internal.sh"], cwd=ROOT, env=env,
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            logged = calls.read_text(encoding="utf-8")
            self.assertIn("login ghcr.io --username synthetic-user --password-stdin", logged)
            self.assertNotIn("synthetic-pat", logged)
            self.assertIn(hashlib.sha256(b"synthetic-pat").hexdigest(), logged)
            self.assertEqual(logged.count("Harbor"), 0)
            self.assertEqual(logged.count("push reg.delta.local/ai/"), 5)

            calls.unlink()
            env.pop("GH_PAT")
            result = subprocess.run(
                ["bash", "transfer/import-internal.sh"], cwd=ROOT, env=env,
                capture_output=True, text=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("GH_USER и GH_PAT", result.stderr)
            self.assertNotIn("pull --platform", calls.read_text(encoding="utf-8"))

    def test_safe_names_and_remote_paths(self):
        for name in ("", ".", "..", "../secret", "dir/file", "dir\\file"):
            with self.subTest(name=name), self.assertRaises(SystemExit):
                transfer.safe_name(name)
        self.assertEqual(transfer.safe_name("release.tar.gz"), "release.tar.gz")
        for path in ("", "/etc", "../secret", "v1/../../secret", "v1\\secret"):
            with self.subTest(path=path), self.assertRaises(SystemExit):
                transfer.safe_remote_path(path)
        self.assertEqual(transfer.safe_remote_path("v1/release.tar.gz"), "v1/release.tar.gz")

    def test_verify_checksums(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            payload = root / "artifact.tar.gz"
            payload.write_bytes(b"synthetic-release")
            digest = hashlib.sha256(payload.read_bytes()).hexdigest()
            (root / "SHA256SUMS").write_text(f"{digest}  artifact.tar.gz\n", encoding="utf-8")
            args = type("Args", (), {"directory": root, "sums": "SHA256SUMS"})
            transfer.verify(args)
            payload.write_bytes(b"changed")
            with self.assertRaises(SystemExit):
                transfer.verify(args)

    def test_artifact_keeper_upload_download_and_auth(self):
        artifacts = {}
        requests = []

        class Handler(BaseHTTPRequestHandler):
            def do_PUT(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                requests.append((self.command, self.path, self.headers.get("Authorization")))
                artifacts[self.path.rsplit("/", 1)[-1]] = body
                self.send_response(201)
                self.end_headers()

            def do_GET(self):
                requests.append((self.command, self.path, self.headers.get("Authorization")))
                name = self.path.rsplit("/", 1)[-1]
                if name not in artifacts:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.end_headers()
                self.wfile.write(artifacts[name])

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "source"
            output = root / "output"
            source.mkdir()
            payload = b"synthetic-offline-bundle"
            (source / "bundle.tar.gz").write_bytes(payload)
            digest = hashlib.sha256(payload).hexdigest()
            (source / "bundle.tar.gz.sha256").write_text(f"{digest}  bundle.tar.gz\n", encoding="utf-8")
            base_url = f"http://127.0.0.1:{server.server_port}"
            with patch("getpass.getpass", return_value="synthetic-token"), patch.dict(
                os.environ,
                {"http_proxy": "http://127.0.0.1:9", "HTTP_PROXY": "http://127.0.0.1:9"},
            ):
                transfer.ak_upload(SimpleNamespace(
                    base_url=base_url, repository="llmserver", remote_path="v1", input=source,
                ))
                transfer.ak_download(SimpleNamespace(
                    base_url=base_url, repository="llmserver", remote_path="v1",
                    archive="bundle.tar.gz", output=output, auth=True,
                ))
            self.assertEqual((output / "bundle.tar.gz").read_bytes(), payload)

        for method, path, authorization in requests:
            self.assertEqual(authorization, "Bearer synthetic-token")
            self.assertIn("/api/v1/repositories/llmserver/", path)
        self.assertEqual({method for method, _, _ in requests}, {"PUT", "GET"})


if __name__ == "__main__":
    unittest.main()
