"""Offline regressions. All shell scripts run in temporary directories."""
import asyncio
import hashlib
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import AsyncMock, Mock, patch

ROOT = Path(__file__).resolve().parents[1]


class ScriptTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = {"PATH": f"{self.root}:{os.environ['PATH']}"}
        for role in ("gateway", "gpu-node"):
            target = self.root / role
            (target / "scripts").mkdir(parents=True)
            (target / "data/pg").mkdir(parents=True)
            for name in (".env.example", "upgrade.sh", "scripts/lib.sh", "scripts/nodes-check.sh",
                         "scripts/check-idle.sh", "scripts/render-litellm-config.sh", "config/litellm.base.yaml"):
                source = ROOT / role / name
                if source.exists():
                    (target / name).parent.mkdir(exist_ok=True)
                    shutil.copy(source, target / name)
            shutil.copy(target / ".env.example", target / ".env")
        self.stub("docker", "exit 0")

    def stub(self, name, body):
        tool = self.root / name
        tool.write_text("#!/bin/sh\n" + body + "\n")
        tool.chmod(0o700)

    def invoke(self, script, **env):
        return subprocess.run(["bash", self.root / script], cwd=self.root, capture_output=True,
                              text=True, env={**self.env, **env})

    def test_plan_is_read_only(self):
        def snapshot():
            return {p: p.read_bytes() for p in self.root.rglob("*") if p.is_file()}
        for role in ("gateway", "gpu-node"):
            (self.root / role / "data/litellm.yaml").write_text("original")
            before = snapshot()
            result = self.invoke(role + "/upgrade.sh", PLAN_ONLY="1")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(before, snapshot())

    def test_offline_plan_does_not_pull(self):
        log = self.root / "docker-calls"
        self.stub("docker", """printf '%s\n' "$*" >> "$LOG"
exit 0""")
        result = self.invoke("gateway/upgrade.sh", PLAN_ONLY="1", OFFLINE_INSTALL="1", LOG=str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = log.read_text()
        self.assertIn("config --images", calls)
        self.assertNotIn("pull", calls)

    def test_proxy_base_url_follows_ui_tls_and_preserves_custom(self):
        env = self.root / "gateway/.env"
        env.write_text("TLS_ENABLED=true\nPUBLIC_HOST=llmgate.delta.local\nHTTPS_UI_PORT=9443\nPROXY_BASE_URL=http://127.0.0.1:8080\n")
        command = "source gateway/scripts/lib.sh; ensure_proxy_base_url; env_get PROXY_BASE_URL"
        result = subprocess.run(["bash", "-c", command], cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "https://llmgate.delta.local:9443")
        env.write_text(env.read_text() + "PROXY_BASE_URL=https://custom.example:9443\n")
        result = subprocess.run(["bash", "-c", command], cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "https://custom.example:9443")

    def test_nodes(self):
        self.stub("curl", """echo '{"data":[{"id":"qwen3.8"}]}'""")
        for urls in ("", " , , ", "bad", "http://host:8000/v1"):
            (self.root / "gateway/.env").write_text(f"GPU_NODES={urls}\nVLLM_API_KEY=test\n")
            result = self.invoke("gateway/scripts/nodes-check.sh")
            expected = not urls.strip(" ,") or urls.startswith("http:")
            self.assertEqual(result.returncode == 0, expected, result.stderr)

    def test_zero_nodes_need_no_key_and_do_not_call_curl(self):
        self.stub("curl", "exit 99")
        (self.root / "gateway/.env").write_text("GPU_NODES=\nFORM13_NODES=\nVLLM_API_KEY=\n")
        result = self.invoke("gateway/scripts/nodes-check.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("модели не настроены", result.stdout)

    def test_render_zero_models_is_atomic_and_accepts_first_node(self):
        env = self.root / "gateway/.env"
        out = self.root / "gateway/data/litellm.yaml"
        env.write_text("DATA_DIR=./data\nGPU_NODES=\nFORM13_NODES=\nVLLM_API_KEY=\n")
        result = self.invoke("gateway/scripts/render-litellm-config.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("model_list: []", out.read_text())
        self.assertNotIn("api_key: os.environ/VLLM_API_KEY", out.read_text())

        env.write_text("DATA_DIR=./data\nGPU_NODES=http://host:8000/v1\nFORM13_NODES=\nVLLM_API_KEY=synthetic-secret\n")
        result = self.invoke("gateway/scripts/render-litellm-config.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        rendered = out.read_text()
        self.assertIn("model_name: qwen3.8", rendered)
        self.assertIn("model_name: qwen3.8-thinking", rendered)
        self.assertNotIn("synthetic-secret", rendered)

        out.write_text("last-known-good")
        env.write_text("DATA_DIR=./data\nGPU_NODES=bad\nFORM13_NODES=\nVLLM_API_KEY=synthetic-secret\n")
        result = self.invoke("gateway/scripts/render-litellm-config.sh")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(out.read_text(), "last-known-good")

    def test_zero_models_are_the_default(self):
        example = (ROOT / "gateway/.env.example").read_text()
        self.assertIn("\nGPU_NODES=\n", example)
        self.assertIn("\nFORM13_NODES=\n", example)
        self.assertIn("\nVLLM_API_KEY=\n", example)

    def test_tool_calling_enabled_for_vllm_services(self):
        compose = (ROOT / "gpu-node/docker-compose.yml").read_text()
        qwen, form13 = compose.split("  vllm-form13:", 1)
        self.assertIn("--enable-auto-tool-choice --tool-call-parser qwen3_coder\n", qwen)
        self.assertIn("--enable-auto-tool-choice --tool-call-parser hermes\n", form13)
        self.assertIn("--reasoning-parser qwen3\n", qwen)
        gateway = (ROOT / "gateway/docker-compose.yml").read_text()
        self.assertIn('DEFAULT_MODEL_PARAMS: \'{"function_calling": "legacy"}\'', gateway)

    def test_drain(self):
        self.stub("docker", """
case "$*" in
    *" ps "*) echo vllm-qwen; echo vllm-form13 ;;
    *" exec "*)
        case "$*" in
           *vllm-qwen*) export METRICS=idle ;;
        esac
        python3 -c '
import io, os, sys, urllib.request
mode = os.environ["METRICS"]
data = "vllm:num_requests_running{model=\\"x\\"} 0.0\\n"
if mode != "missing":
    data += "vllm:num_requests_waiting " + ("1" if mode == "queued" else "0")
urllib.request.urlopen = lambda *a, **kw: io.BytesIO(data.encode())
exec(sys.stdin.read())'
        ;;
    *) exit 2 ;;
esac""")
        for drained, mode in (("0", "idle"), ("1", "missing"), ("1", "queued"), ("1", "idle")):
            result = self.invoke("gpu-node/scripts/check-idle.sh", NODE_DRAINED=drained, METRICS=mode)
            self.assertEqual(result.returncode == 0, drained == "1" and mode == "idle", result.stderr)

    def test_interrupted_revision_preserves_old_weights(self):
        repo = "test/model"
        old = self.root / repo / "weights"
        old.parent.mkdir(parents=True)
        old.write_bytes(b"old")
        sha = "a" * 40
        entry = SimpleNamespace(rfilename="weights", lfs={"sha256": hashlib.sha256(b"new").hexdigest()})
        info = SimpleNamespace(sha=sha, siblings=[entry])
        hub = Mock()
        hub.HfApi.return_value.model_info.return_value = info
        script = str(ROOT / "gpu-node/scripts/download_model.py")
        target = self.root / "revisions" / repo / sha
        with patch.dict(sys.modules, {"huggingface_hub": hub}), patch.object(sys, "argv", [script, repo, sha, str(self.root)]):
            hub.snapshot_download.side_effect = lambda **kw: (target / "weights").write_bytes(b"partial")
            with self.assertRaises(SystemExit) as failure:
                runpy.run_path(script)
            self.assertEqual(failure.exception.code, 2)
            self.assertFalse((target / ".verified.json").exists())
            hub.snapshot_download.side_effect = lambda **kw: (target / "weights").write_bytes(b"new")
            runpy.run_path(script)
            self.assertTrue((target / ".verified.json").exists())
            self.assertEqual(old.read_bytes(), b"old")


class FileAccessTests(unittest.TestCase):
    def test_read_permission_before_storage_and_render(self):
        access = AsyncMock(return_value=False)
        storage = Mock()
        files = SimpleNamespace(get_file_by_id=AsyncMock(return_value=SimpleNamespace(
            filename="fixture.pdf", path="fixture")))
        modules = {
            "pydantic": SimpleNamespace(BaseModel=object, Field=lambda default, **kw: default),
            "open_webui.models.files": SimpleNamespace(Files=files),
            "open_webui.storage.provider": SimpleNamespace(Storage=storage),
            "open_webui.utils.access_control.files": SimpleNamespace(has_access_to_file=access),
        }
        with patch.dict(sys.modules, modules):
            handler = runpy.run_path(str(ROOT / "gateway/config/functions/pdf_pages.py"))["Filter"]()
            render = Mock(return_value=(1, ["image"], [""]))
            handler.inlet.__globals__["_render"] = render
            body = {"files": [{"id": "foreign", "name": "a.pdf"}],
                    "messages": [{"role": "user", "content": "question"}]}
            with self.assertRaises(ValueError):
                asyncio.run(handler.inlet(body, {"id": "reader"}))
            self.assertEqual(access.await_args.args[2].id, "reader")
            storage.get_file.assert_not_called()
            render.assert_not_called()
            access.return_value = True
            response = asyncio.run(handler.inlet(body, {"id": "reader"}))
            self.assertEqual(response["messages"][0]["content"][-1]["type"], "image_url")
            render.assert_called_once()
