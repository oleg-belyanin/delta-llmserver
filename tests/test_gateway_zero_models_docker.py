import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest
import urllib.error
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
IMAGE = "ghcr.io/berriai/litellm-database:v1.108.3"
MASTER_KEY = "sk-synthetic-test-master"


@unittest.skipUnless(os.environ.get("RUN_DOCKER_TESTS") == "1", "set RUN_DOCKER_TESTS=1 to run Docker probes")
class LiteLLMZeroModelsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.config = Path(self.tmp.name) / "config.yaml"
        self.name = f"llmserver-zero-models-{os.getpid()}-{time.time_ns()}"
        self.addCleanup(self._remove_container)
        self.port = None

    def _remove_container(self):
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True)

    def _start(self, config, proxy_base_url=None):
        if self.port is not None:
            self._remove_container()
        self.config.write_text(config, encoding="utf-8")
        environment = []
        if proxy_base_url is not None:
            environment = ["-e", f"PROXY_BASE_URL={proxy_base_url}"]
        subprocess.run([
            "docker", "run", "-d", "--name", self.name,
            "-e", f"LITELLM_MASTER_KEY={MASTER_KEY}",
            "-e", "LITELLM_TELEMETRY=False",
            "-e", "LITELLM_MODE=PRODUCTION",
            *environment,
            "-p", "127.0.0.1::4000",
            "-v", f"{self.config}:/app/config.yaml:ro",
            "-v", f"{ROOT / 'gateway/config/litellm_callbacks.py'}:/app/litellm_callbacks.py:ro",
            IMAGE, "--config", "/app/config.yaml", "--port", "4000", "--num_workers", "1",
        ], check=True, capture_output=True, text=True)
        self.port = subprocess.check_output(["docker", "port", self.name, "4000/tcp"], text=True).strip().rsplit(":", 1)[1]
        for _ in range(180):
            try:
                if self._request("GET", "/health/liveliness", authenticated=False)[0] == 200:
                    return
            except OSError:
                pass
            time.sleep(1)
        logs = subprocess.run(["docker", "logs", self.name], capture_output=True, text=True).stdout
        self.fail(f"LiteLLM did not become ready: {logs[-2000:]}")

    def _request(self, method, path, model=None, authenticated=True):
        headers = {}
        data = None
        if authenticated:
            headers["Authorization"] = f"Bearer {MASTER_KEY}"
        if model is not None:
            data = json.dumps({
                "model": model,
                "messages": [{"role": "user", "content": "synthetic"}],
                "max_tokens": 1,
            }).encode()
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(
            f"http://127.0.0.1:{self.port}{path}", data=data, headers=headers, method=method,
        )
        try:
            response = urllib.request.urlopen(request, timeout=15)
        except urllib.error.HTTPError as error:
            response = error
        body = response.read().decode()
        try:
            parsed = json.loads(body) if body else {}
        except json.JSONDecodeError:
            parsed = body
        return response.status, {key.lower(): value for key, value in response.headers.items()}, parsed

    def test_empty_catalog_rejects_generation_without_provider_passthrough(self):
        self._start("""model_list: []
litellm_settings:
  callbacks: litellm_callbacks.proxy_handler_instance
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
""", proxy_base_url="https://llmgate.delta.local:9443")
        status, _, body = self._request("GET", "/v1/models")
        self.assertEqual(status, 200)
        self.assertEqual(body["data"], [])
        for model in ("qwen3.8", "openai/gpt-4o"):
            status, headers, body = self._request("POST", "/v1/chat/completions", model)
            self.assertEqual(status, 503)
            self.assertEqual(body["error"]["code"], "no_models_configured")
            self.assertTrue(headers["x-request-id"])
        status, _, body = self._request("GET", "/sso/get/ui_settings")
        self.assertEqual(status, 200)
        self.assertEqual(body["PROXY_BASE_URL"], "https://llmgate.delta.local:9443")

    def test_unknown_model_is_404_and_dead_node_is_safe_503(self):
        self._start("""model_list:
  - model_name: qwen3.8
    litellm_params:
      model: openai/qwen3.8
      api_base: http://127.0.0.1:9/v1
      api_key: synthetic
litellm_settings:
  callbacks: litellm_callbacks.proxy_handler_instance
  request_timeout: 2
router_settings:
  num_retries: 0
  allowed_fails: 1
  cooldown_time: 60
general_settings:
  master_key: os.environ/LITELLM_MASTER_KEY
""")
        status, _, body = self._request("POST", "/v1/chat/completions", "unknown-model")
        self.assertEqual(status, 404)
        self.assertEqual(body["error"]["code"], "model_not_found")

        status, _, body = self._request("POST", "/v1/chat/completions", "qwen3.8")
        self.assertEqual(status, 503)
        self.assertEqual(body["error"]["code"], "model_unavailable")
        self.assertNotIn("127.0.0.1", body["error"]["message"])
        self.assertNotIn("model group", body["error"]["message"])
