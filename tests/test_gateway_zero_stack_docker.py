import json
import os
from pathlib import Path
import shutil
import ssl
import subprocess
import tempfile
import time
import unittest
import urllib.error
import urllib.request


ROOT = Path(__file__).resolve().parents[1]
RUN_STACK_TESTS = os.environ.get("RUN_STACK_TESTS") == "1"


@unittest.skipUnless(RUN_STACK_TESTS, "set RUN_STACK_TESTS=1 to run the full gateway stack")
class GatewayZeroStackTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.tmp.cleanup)
        cls.work = Path(cls.tmp.name)
        cls.project = f"llmserver-zero-stack-{os.getpid()}-{time.time_ns()}"
        cls.net = cls.project
        cls.pg = cls.project + "-pg"
        cls.redis = cls.project + "-redis"
        cls.litellm = cls.project + "-litellm"
        cls.owui = cls.project + "-owui"
        cls.nginx = cls.project + "-nginx"
        cls.master = "sk-synthetic-master-" + os.urandom(8).hex()
        cls.service = "sk-synthetic-service-" + os.urandom(8).hex()
        cls.admin = "synthetic-admin-" + os.urandom(4).hex()
        cls.ui_password = "synthetic-ui-" + os.urandom(8).hex()
        cls.secret = os.urandom(24).hex()
        cls.tls_context = ssl._create_unverified_context()
        cls.containers = [cls.nginx, cls.owui, cls.litellm, cls.redis, cls.pg]
        cls.addClassCleanup(cls._cleanup)
        cls.gateway = cls.work / "gateway"
        shutil.copytree(ROOT / "gateway/scripts", cls.gateway / "scripts")
        shutil.copytree(ROOT / "gateway/config", cls.gateway / "config")
        (cls.gateway / "data").mkdir()
        cls._start()
        cls._configure_chat()
        cls._point_smoke_test_to_nginx()

    @classmethod
    def _run(cls, *args, **kwargs):
        if len(args) > 1:
            args = (list(args),)
        kwargs.pop("check", None)
        kwargs.setdefault("stdout", subprocess.PIPE)
        kwargs.setdefault("stderr", subprocess.PIPE)
        kwargs.setdefault("text", True)
        result = subprocess.run(*args, **kwargs)
        if result.returncode != 0:
            raise RuntimeError(f"command failed ({result.returncode}): {args}\n{result.stdout}\n{result.stderr}")
        return result

    @classmethod
    def _cleanup(cls):
        for name in cls.containers:
            subprocess.run(["docker", "rm", "-f", name], capture_output=True)
        subprocess.run(["docker", "network", "rm", cls.net], capture_output=True)

    @classmethod
    def _start(cls):
        cls._run("docker", "network", "create", cls.net)
        cls._run("docker", "run", "-d", "--name", cls.pg, "--network", cls.net,
                 "-e", "POSTGRES_USER=llm", "-e", "POSTGRES_PASSWORD=synthetic-pg", "-e", "POSTGRES_DB=litellm",
                 "postgres:16-alpine")
        cls._wait_container(cls.pg, ["psql", "-U", "llm", "-d", "litellm", "-c", "SELECT 1"])
        cls._run("docker", "exec", cls.pg, "psql", "-U", "llm", "-d", "litellm", "-c", "CREATE DATABASE openwebui")

        cls._run("docker", "run", "-d", "--name", cls.redis, "--network", cls.net,
                 "-e", "REDIS_PASSWORD=synthetic-redis", "redis:7.4-alpine",
                 "redis-server", "--requirepass", "synthetic-redis", "--save", "", "--appendonly", "no")
        cls._wait_container(cls.redis, ["redis-cli", "-a", "synthetic-redis", "--no-auth-warning", "ping"])

        cls._run("docker", "run", "-d", "--name", cls.litellm, "--network", cls.net,
                 "--network-alias", "litellm",
                 "-e", "DATABASE_URL=postgresql://llm:synthetic-pg@" + cls.pg + ":5432/litellm",
                 "-e", "LITELLM_MASTER_KEY=" + cls.master,
                 "-e", "LITELLM_SALT_KEY=synthetic-salt",
                 "-e", "REDIS_PASSWORD=synthetic-redis",
                 "-e", "LITELLM_TELEMETRY=False",
                 "-e", "LITELLM_MODE=PRODUCTION",
                 "-e", "UI_USERNAME=admin",
                 "-e", "UI_PASSWORD=" + cls.ui_password,
                 "-p", "127.0.0.1::4000",
                 "-v", f"{ROOT / 'gateway/config/litellm.base.yaml'}:/app/config.yaml:ro",
                 "-v", f"{ROOT / 'gateway/config/litellm_callbacks.py'}:/app/litellm_callbacks.py:ro",
                 "ghcr.io/berriai/litellm-database:v1.108.3",
                 "--config", "/app/config.yaml", "--port", "4000", "--num_workers", "1")
        cls.api_port = cls._host_port(cls.litellm, "4000")
        cls._wait_url(f"http://127.0.0.1:{cls.api_port}/health/liveliness")

        body = json.dumps({"key": cls.service, "key_alias": "open-webui",
                           "metadata": {"purpose": "zero-mode integration test"}})
        cls._request("POST", cls.api_port, "/key/generate", body, cls.master)

        cls._run("docker", "run", "-d", "--name", cls.owui, "--network", cls.net,
                 "--network-alias", "open-webui",
                 "--entrypoint", "/owui-entrypoint.sh",
                 "-v", f"{ROOT / 'gateway/config/owui-entrypoint.sh'}:/owui-entrypoint.sh:ro",
                 "-v", f"{ROOT / 'gateway/config/pdf_worker.py'}:/pdf_worker.py:ro",
                 "-e", "WEBUI_SECRET_KEY=" + cls.secret,
                 "-e", "DATABASE_URL=postgresql://llm:synthetic-pg@" + cls.pg + ":5432/openwebui",
                 "-e", "OFFLINE_MODE=true",
                 "-e", "ENABLE_OLLAMA_API=false",
                 "-e", "OPENAI_API_BASE_URL=http://" + cls.litellm + ":4000/v1",
                 "-e", "OPENAI_API_KEY=" + cls.service,
                 "-e", "ENABLE_FORWARD_USER_INFO_HEADERS=true",
                 "-e", "DEFAULT_MODELS=", "-e", "TASK_MODEL_EXTERNAL=", "-e", "ENABLE_TITLE_GENERATION=false",
                 "-e", "ENABLE_SIGNUP=false", "-e", "DEFAULT_USER_ROLE=pending",
                 "-e", "WEBUI_ADMIN_EMAIL=admin@example.local",
                 "-e", "WEBUI_ADMIN_NAME=Администратор",
                 "-e", "WEBUI_ADMIN_PASSWORD=" + cls.admin,
                 "-e", "ENABLE_COMMUNITY_SHARING=false", "-e", "ENABLE_VERSION_UPDATE_CHECK=false",
                 "-e", "DO_NOT_TRACK=true", "-e", "ANONYMIZED_TELEMETRY=false",
                 "-p", "127.0.0.1::8080",
                 "llm-platform/open-webui:pdf")
        cls.chat_port = cls._host_port(cls.owui, "8080")
        cls._wait_url(f"http://127.0.0.1:{cls.chat_port}/health")

        certs = cls.work / "certs"
        certs.mkdir()
        cls._run("openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                 "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost,IP:127.0.0.1",
                 "-keyout", str(certs / "privkey.pem"), "-out", str(certs / "fullchain.pem"))
        cls._run("docker", "run", "-d", "--name", cls.nginx, "--network", cls.net,
                 "--entrypoint", "/start-nginx.sh",
                 "-e", "TLS_ENABLED=true",
                 "-p", "127.0.0.1::80",
                 "-p", "127.0.0.1::8080",
                 "-p", "127.0.0.1::8443",
                 "-p", "127.0.0.1::9443",
                 "-v", f"{ROOT / 'gateway/config/start-nginx.sh'}:/start-nginx.sh:ro",
                 "-v", f"{ROOT / 'gateway/config/nginx.conf'}:/etc/nginx/nginx.conf:ro",
                 "-v", f"{ROOT / 'gateway/branding'}:/branding:ro",
                 "-v", f"{certs}:/certs:ro",
                 "nginx:1.30-alpine")
        cls.nginx_chat_port = cls._host_port(cls.nginx, "80")
        cls.nginx_api_port = cls._host_port(cls.nginx, "8080")
        cls.nginx_public_api_port = cls._host_port(cls.nginx, "8443")
        cls.nginx_ui_port = cls._host_port(cls.nginx, "9443")
        cls._wait_url(f"http://127.0.0.1:{cls.nginx_api_port}/nginx-health")

    @classmethod
    def _wait_container(cls, name, command):
        for _ in range(90):
            result = subprocess.run(["docker", "exec", name, *command], capture_output=True, text=True)
            if result.returncode == 0:
                return
            time.sleep(1)
        raise RuntimeError(f"{name} did not become ready: {result.stderr}")

    @staticmethod
    def _host_port(name, container_port):
        output = subprocess.check_output(["docker", "port", name, f"{container_port}/tcp"], text=True)
        return output.strip().rsplit(":", 1)[1]

    @classmethod
    def _wait_url(cls, url):
        for _ in range(180):
            try:
                urllib.request.urlopen(url, timeout=2).close()
                return
            except (OSError, urllib.error.URLError):
                time.sleep(1)
        raise RuntimeError(f"URL did not become ready: {url}")

    @classmethod
    def _request(cls, method, port, path, body=None, key=None, scheme="http"):
        data = body.encode() if isinstance(body, str) else body
        headers = {}
        if key:
            headers["Authorization"] = "Bearer " + key
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(f"{scheme}://127.0.0.1:{port}{path}", data=data, headers=headers, method=method)
        context = cls.tls_context if scheme == "https" else None
        try:
            response = urllib.request.urlopen(request, timeout=30, context=context)
        except urllib.error.HTTPError as error:
            response = error
        text = response.read().decode()
        try:
            payload = json.loads(text) if text else {}
        except json.JSONDecodeError:
            payload = {"raw": text}
        return response.status, dict(response.headers), payload

    @classmethod
    def _configure_chat(cls):
        (cls.gateway / ".env").write_text(
            f"CHAT_PORT={cls.chat_port}\nAPI_PORT={cls.api_port}\nOPENWEBUI_LITELLM_KEY={cls.service}\n"
            f"WEBUI_ADMIN_EMAIL=admin@example.local\nWEBUI_ADMIN_NAME=Администратор\nWEBUI_ADMIN_PASSWORD={cls.admin}\n"
            "WEBUI_ALLOW_SIGNUP=false\nCHAT_DOC_EXTENSIONS=pdf,docx,txt,md\nCHAT_DOC_MAX_MB=25\n"
            "CHAT_DOC_MAX_COUNT=5\nCHAT_IMAGE_EXTENSIONS=png,jpg,jpeg\n",
            encoding="utf-8")
        cls._run("bash", "scripts/configure-chat.sh", cwd=cls.gateway)

    @classmethod
    def _point_smoke_test_to_nginx(cls):
        env_path = cls.gateway / ".env"
        lines = []
        for line in env_path.read_text(encoding="utf-8").splitlines():
            if line.startswith("CHAT_PORT="):
                line = f"CHAT_PORT={cls.nginx_chat_port}"
            elif line.startswith("API_PORT="):
                line = f"API_PORT={cls.nginx_api_port}"
            lines.append(line)
        env_path.write_text("\n".join(lines) + "\n", encoding="utf-8")

    def test_zero_mode_api_keys_and_chat_settings(self):
        status, _, body = self._request("GET", self.nginx_api_port, "/v1/models", key=self.service)
        self.assertEqual(status, 200)
        self.assertEqual(body["data"], [])
        self.assertTrue(self.service)

        status, _, _ = self._request("GET", self.nginx_api_port, "/v1/models", key="sk-synthetic-invalid")
        self.assertEqual(status, 401)

        generation = json.dumps({"model": "qwen3.8", "messages": [{"role": "user", "content": "synthetic"}],
                                 "max_tokens": 1})
        status, _, body = self._request("POST", self.nginx_api_port, "/v1/chat/completions", generation, self.service)
        self.assertEqual(status, 503)
        self.assertEqual(body["error"]["code"], "no_models_configured")

        personal = json.dumps({"key_alias": "zero-stack-user", "user_id": "zero-stack-user", "duration": "1d",
                               "rpm_limit": 30, "tpm_limit": 100000, "max_parallel_requests": 2})
        status, _, body = self._request("POST", self.api_port, "/key/generate", personal, self.master)
        self.assertEqual(status, 200)
        personal_key = body["key"]
        status, _, body = self._request("GET", self.nginx_api_port, "/v1/models", key=personal_key)
        self.assertEqual(status, 200)
        self.assertEqual(body["data"], [])
        revoke = json.dumps({"keys": [personal_key]})
        status, _, _ = self._request("POST", self.api_port, "/key/delete", revoke, self.master)
        self.assertEqual(status, 200)
        status, _, _ = self._request("GET", self.nginx_api_port, "/v1/models", key=personal_key)
        self.assertEqual(status, 401)

        body = json.dumps({"email": "admin@example.local", "password": self.admin})
        status, _, auth = self._request("POST", self.chat_port, "/api/v1/auths/signin", body)
        self.assertEqual(status, 200)
        token = auth["token"]
        status, _, models_cfg = self._request("GET", self.chat_port, "/api/v1/configs/models", key=token)
        self.assertEqual(status, 200)
        self.assertEqual(models_cfg.get("DEFAULT_MODELS"), "")
        status, _, tasks = self._request("GET", self.chat_port, "/api/v1/tasks/config", key=token)
        self.assertEqual(status, 200)
        self.assertEqual(tasks.get("TASK_MODEL_EXTERNAL"), None)
        self.assertFalse(tasks.get("ENABLE_TITLE_GENERATION"))
        status, _, admin_cfg = self._request("GET", self.chat_port, "/api/v1/auths/admin/config", key=token)
        self.assertEqual(status, 200)
        ru = (admin_cfg.get("I18N") or {}).get("ru-RU") or {}
        self.assertEqual(ru.get("No models found"), "Модели пока не подключены")

    def test_litellm_ui_listener_and_public_api_separation(self):
        with urllib.request.urlopen(f"https://127.0.0.1:{self.nginx_ui_port}/ui/", timeout=30,
                                    context=self.tls_context) as response:
            self.assertEqual(response.status, 200)
            self.assertIn("text/html", response.headers.get("Content-Type", ""))

        personal = json.dumps({"key_alias": "ui-listener-user", "user_id": "ui-listener-user", "duration": "1d"})
        status, _, body = self._request("POST", self.nginx_ui_port, "/key/generate", personal, self.master, scheme="https")
        self.assertEqual(status, 200)
        personal_key = body["key"]
        revoke = json.dumps({"keys": [personal_key]})
        status, _, _ = self._request("POST", self.nginx_ui_port, "/key/delete", revoke, self.master, scheme="https")
        self.assertEqual(status, 200)

        status, _, _ = self._request("POST", self.nginx_ui_port, "/key/generate", personal,
                                     "sk-synthetic-invalid", scheme="https")
        self.assertEqual(status, 401)
        status, _, _ = self._request("POST", self.nginx_public_api_port, "/key/generate", personal,
                                     self.master, scheme="https")
        self.assertEqual(status, 404)

        status, _, body = self._request("GET", self.nginx_public_api_port, "/v1/models",
                                        key=self.service, scheme="https")
        self.assertEqual(status, 200)
        self.assertEqual(body["data"], [])
        generation = json.dumps({"model": "qwen3.8", "messages": [{"role": "user", "content": "synthetic"}]})
        status, _, _ = self._request("POST", self.nginx_ui_port, "/v1/chat/completions", generation,
                                     self.service, scheme="https")
        self.assertEqual(status, 404)

    def test_smoke_test_passes_without_models(self):
        env = {**os.environ, "PATH": os.environ["PATH"]}
        result = subprocess.run(["bash", "scripts/smoke-test.sh"], cwd=self.gateway, env=env,
                                capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=240)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("проверка пройдена", result.stdout)



@unittest.skipUnless(RUN_STACK_TESTS, "set RUN_STACK_TESTS=1 to run the full gateway stack")
class NginxUnavailableTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        certs = Path(self.tmp.name) / "certs"
        certs.mkdir()
        self.name = f"llmserver-nginx-unavailable-{os.getpid()}-{time.time_ns()}"
        self.addCleanup(self._remove)
        subprocess.run([
            "docker", "run", "-d", "--name", self.name,
            "--entrypoint", "/start-nginx.sh",
            "-e", "TLS_ENABLED=false",
            "-p", "127.0.0.1::8080",
            "-v", f"{ROOT / 'gateway/config/start-nginx.sh'}:/start-nginx.sh:ro",
            "-v", f"{ROOT / 'gateway/config/nginx.conf'}:/etc/nginx/nginx.conf:ro",
            "-v", f"{ROOT / 'gateway/branding'}:/branding:ro",
            "-v", f"{certs}:/certs:ro",
            "nginx:1.30-alpine",
        ], check=True, capture_output=True, text=True)
        self.port = subprocess.check_output(
            ["docker", "port", self.name, "8080/tcp"], text=True).strip().rsplit(":", 1)[1]
        for _ in range(120):
            try:
                urllib.request.urlopen(f"http://127.0.0.1:{self.port}/nginx-health", timeout=2).close()
                return
            except (OSError, urllib.error.URLError):
                time.sleep(1)
        self.fail("nginx did not become ready")

    def _remove(self):
        subprocess.run(["docker", "rm", "-f", self.name], capture_output=True)

    def test_safe_503_has_request_id(self):
        started = time.monotonic()
        request = urllib.request.Request(f"http://127.0.0.1:{self.port}/v1/models")
        try:
            response = urllib.request.urlopen(request, timeout=10)
        except urllib.error.HTTPError as error:
            response = error
        elapsed = time.monotonic() - started
        self.assertEqual(response.status, 503)
        self.assertLess(elapsed, 5)
        body = json.loads(response.read().decode())
        self.assertEqual(body["error"]["code"], "gateway_unavailable")
        self.assertTrue(response.headers.get("X-Request-ID"))
