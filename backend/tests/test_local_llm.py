"""Opt-in local LLM (Ollama) mode: loopback guard, probe, runtime mode switch, end-to-end local classifier."""
from __future__ import annotations

import json
import os
import socket
import threading
import unittest
from datetime import date
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, List
from unittest import mock

from backend.api.server import PipApp
from backend.recall import diary as diary_mod
from backend.recall import learning as learning_mod
from backend.recall.diary import SessionDiary
from backend.recall.engine import RecallEngine
from backend.recall.learning import LearningOverlay
from backend.recall.llm import (LOCAL_BASE_URL, LOCAL_DEFAULT_MODEL, is_loopback_url, probe_local_llm,
                                recommend_model)
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

TODAY = date(2026, 12, 11)
INV204_REPLY = "Thanks for checking on INV-204. We will pay this Friday, 11 December. Best, Fern Workshop"
ENV = {
    "MOCK_MODE": "true", "LANGFUSE_PUBLIC_KEY": "", "LANGFUSE_SECRET_KEY": "", "OPENAI_API_KEY": "",
    "OPENAI_BASE_URL": "", "OPENAI_MODEL": "", "OPENAI_DECISION_MODEL": "", "PIP_TODAY": "",
    "PIP_DIARY_PATH": ":memory:", "PIP_LEARNED_PATH": ":memory:", "PIP_DB_PATH": ":memory:",
    "PIP_RULES_FAST": "0", "PIP_LLM_MODE": "", "OLLAMA_MODEL": "",
}


class FakeOllama:
    """A real HTTP server on 127.0.0.1 that speaks the parts of Ollama Pip uses."""

    def __init__(self, models: List[str], chat_status: int = 200) -> None:
        self.models, self.chat_status = models, chat_status
        self.requests: List[dict] = []
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def _send(self, status: int, payload: Any) -> None:
                data = json.dumps(payload).encode()
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self) -> None:
                outer.requests.append({"method": "GET", "path": self.path})
                if self.path == "/api/tags":
                    self._send(200, {"models": [{"name": m} for m in outer.models]})
                elif self.path == "/v1/models":
                    self._send(200, {"data": [{"id": m} for m in outer.models]})
                else:
                    self._send(404, {})

            def do_POST(self) -> None:
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                outer.requests.append({"method": "POST", "path": self.path, "body": body,
                                       "auth": self.headers.get("Authorization")})
                if self.path != "/v1/chat/completions" or outer.chat_status != 200:
                    return self._send(outer.chat_status if self.path == "/v1/chat/completions" else 404, {})
                enum = body["response_format"]["json_schema"]["schema"]["properties"]["option"]["enum"]
                option = "promises_date" if "promises_date" in enum else enum[0]
                content = json.dumps({"option": option, "confidence": 0.95})
                self._send(200, {"choices": [{"message": {"content": content}}]})

            def log_message(self, *args: Any) -> None:
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.base_url = f"http://127.0.0.1:{self.server.server_port}/v1"

    def close(self) -> None:
        self.server.shutdown()
        self.server.server_close()


def closed_port_url() -> str:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return f"http://127.0.0.1:{s.getsockname()[1]}/v1"


class LocalLLMTestCase(unittest.TestCase):
    def setUp(self) -> None:
        patcher = mock.patch.dict(os.environ, ENV)
        patcher.start()
        self.addCleanup(patcher.stop)
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        self.addCleanup(diary_mod.reset_shared)
        self.addCleanup(learning_mod.reset_shared)

    def ollama(self, *args: Any, **kwargs: Any) -> FakeOllama:
        fake = FakeOllama(*args, **kwargs)
        self.addCleanup(fake.close)
        return fake


class LoopbackAndProbeTests(LocalLLMTestCase):
    def test_is_loopback_url(self) -> None:
        for ok in ("http://127.0.0.1:11434/v1", "http://localhost:11434/v1", "http://[::1]:11434/v1",
                   "https://localhost/v1", "http://127.0.0.1/v1"):
            self.assertTrue(is_loopback_url(ok), ok)
        for bad in ("http://evil.example/v1", "https://api.openai.com/v1", "http://127.0.0.1.evil.example/v1",
                    "http://localhost.evil.example/v1", "http://user@127.0.0.1/v1", "http://10.0.0.5:11434/v1",
                    "http://192.168.1.2/v1", "ftp://127.0.0.1/v1", "file:///etc/passwd", "127.0.0.1:11434", "",
                    None, "http://127.0.0.1:notaport/v1"):
            self.assertFalse(is_loopback_url(bad), bad)

    def test_probe_reads_ollama_tags(self) -> None:
        fake = self.ollama(["llama3.2:3b", "nomic-embed-text:latest", "qwen2.5:7b"])
        found = probe_local_llm(fake.base_url)
        self.assertEqual(found, {"available": True, "base_url": fake.base_url,
                                 "models": ["llama3.2:3b", "nomic-embed-text:latest", "qwen2.5:7b"],
                                 "recommended_model": "qwen2.5:7b"})
        self.assertEqual(fake.requests[0]["path"], "/api/tags")

    def test_probe_recommends_best_installed_chat_model(self) -> None:
        self.assertEqual(recommend_model(["nomic-embed-text", "llama3.2:3b"]), "llama3.2:3b")
        self.assertEqual(recommend_model(["nomic-embed-text", "phi4"]), "phi4")
        self.assertEqual(recommend_model([]), LOCAL_DEFAULT_MODEL)

    def test_probe_offline_never_raises(self) -> None:
        found = probe_local_llm(closed_port_url(), timeout=0.5)
        self.assertFalse(found["available"])
        self.assertEqual((found["models"], found["recommended_model"]), ([], LOCAL_DEFAULT_MODEL))

    def test_probe_refuses_remote_hosts_without_a_request(self) -> None:
        with mock.patch("backend.recall.llm._get_json", side_effect=AssertionError("network used")):
            found = probe_local_llm("http://evil.example/v1")
        self.assertFalse(found["available"])


class ApiTests(LocalLLMTestCase):
    def setUp(self) -> None:
        super().setUp()
        self.app = PipApp()
        self.app.recall.diary = SessionDiary(":memory:")
        self.app.recall.learning = LearningOverlay(":memory:")

    def test_default_is_offline_rules_and_never_leaks_the_key(self) -> None:
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-secret-123"}):
            status, body = self.app.handle("GET", "/v1/llm/status")
        self.assertEqual(status, 200)
        self.assertEqual((body["mode"], body["active_model"], body["cloud_configured"]), ("mock", "rules", True))
        self.assertEqual(body["local"]["default_model"], "qwen2.5:7b")
        self.assertEqual(body["local"]["base_url"], LOCAL_BASE_URL)
        self.assertNotIn("sk-secret", json.dumps(body))
        self.assertEqual(self.app.handle("GET", "/api/v1/llm/status")[0], 200)

    def test_switch_between_mock_local_and_cloud(self) -> None:
        fake = self.ollama(["qwen2.5:7b", "llama3.2:3b"])
        status, body = self.app.handle("POST", "/v1/llm/mode",
                                       {"mode": "local", "base_url": fake.base_url, "model": "llama3.2:3b"})
        self.assertEqual(status, 200)
        self.assertEqual((body["mode"], body["active_model"]), ("local", "llama3.2:3b"))
        self.assertTrue(body["local"]["available"])
        self.assertEqual(body["local"]["models"], ["qwen2.5:7b", "llama3.2:3b"])
        self.assertEqual(self.app.handle("GET", "/v1/llm/status")[1]["mode"], "local")

        status, body = self.app.handle("POST", "/v1/llm/mode", {"mode": "cloud"})
        self.assertEqual((status, body["mode"], body["cloud_configured"]), (200, "cloud", False))
        with mock.patch.dict(os.environ, {"OPENAI_API_KEY": "sk-test"}):
            body = self.app.handle("POST", "/v1/llm/mode", {"mode": "cloud"})[1]
        self.assertEqual((body["mode"], body["active_model"], body["cloud_configured"]),
                         ("cloud", "gpt-6-luna", True))

        status, body = self.app.handle("POST", "/v1/llm/mode", {"mode": "mock"})
        self.assertEqual((status, body["mode"], body["active_model"]), (200, "mock", "rules"))

    def test_local_without_model_picks_default_or_best_installed(self) -> None:
        fake = self.ollama(["llama3.2:3b"])
        body = self.app.handle("POST", "/v1/llm/mode", {"mode": "local", "base_url": fake.base_url})[1]
        self.assertEqual(body["active_model"], "llama3.2:3b")
        # A later model change without a URL keeps the chosen server.
        body = self.app.handle("POST", "/v1/llm/mode", {"mode": "local", "model": "llama3.2:3b"})[1]
        self.assertEqual((body["local"]["base_url"], body["local"]["available"]), (fake.base_url, True))
        offline = self.app.handle("POST", "/v1/llm/mode", {"mode": "local", "base_url": closed_port_url()})[1]
        self.assertEqual((offline["active_model"], offline["local"]["available"]), ("qwen2.5:7b", False))

    def test_rejects_bad_input_with_400_and_keeps_the_mode(self) -> None:
        for bad in ({"mode": "turbo"}, {"mode": 3}, {}, {"mode": "local", "base_url": "http://evil.example/v1"},
                    {"mode": "local", "base_url": "http://169.254.169.254/v1"}, {"mode": "local", "base_url": 7},
                    {"mode": "local", "model": ""}, {"mode": "local", "model": ["x"]}):
            with mock.patch("backend.recall.llm._get_json", side_effect=AssertionError("network used")):
                status, body = self.app.handle("POST", "/v1/llm/mode", bad)
            self.assertEqual(status, 400, bad)
            self.assertIn("error", body)
        self.assertEqual(self.app.handle("GET", "/v1/llm/status")[1]["mode"], "mock")


class EngineTests(LocalLLMTestCase):
    def engine(self) -> RecallEngine:
        return RecallEngine(PlaybookStore(), TelemetryClient(), today=lambda: TODAY)

    def notice(self, engine: RecallEngine) -> dict:
        return engine.evaluate_notice({
            "session_id": "local-llm", "surface": "browser", "workflow_hint": "invoice-follow-up",
            "case_id": "INV-204", "case_title": "Fern Workshop", "visible_text": INV204_REPLY,
            "reply_visible": True, "idle_ms": 900, "user_typing": False})

    def spans(self, engine: RecallEngine) -> List[dict]:
        return [s for s in engine.telemetry.local_spans if s.get("name") == "notice_recall"]

    def test_mock_stays_the_default_and_never_touches_the_network(self) -> None:
        engine = self.engine()
        with mock.patch("urllib.request.urlopen", side_effect=AssertionError("network used")):
            proposal = self.notice(engine)
        self.assertEqual((engine.llm_mode, engine._classifier()), ("mock", None))
        self.assertNotEqual(proposal["decision"], "error")
        self.assertFalse(self.spans(engine)[-1]["metadata"]["llm_used"])

    def test_local_mode_calls_chat_completions_without_key(self) -> None:
        fake = self.ollama(["qwen2.5:7b"])
        engine = self.engine()
        engine.set_llm_mode("local", base_url=fake.base_url)
        proposal = self.notice(engine)
        self.assertEqual(proposal["action_type"], "schedule_followup")
        posts = [r for r in fake.requests if r["method"] == "POST"]
        self.assertEqual([p["path"] for p in posts], ["/v1/chat/completions"])  # no wasted /decisions round-trip
        self.assertIsNone(posts[0]["auth"])
        self.assertEqual((posts[0]["body"]["model"], posts[0]["body"]["temperature"]), ("qwen2.5:7b", 0))
        meta = self.spans(engine)[-1]["metadata"]
        self.assertTrue(meta["llm_used"])
        self.assertEqual(meta["llm_model"], "qwen2.5:7b")
        # Back to the rules: no further model calls.
        engine.set_llm_mode("mock")
        before = len(fake.requests)
        self.notice(engine)
        self.assertEqual(len(fake.requests), before)

    def test_env_startup_selects_local_model(self) -> None:
        fake = self.ollama(["qwen2.5:7b", "phi4"])
        env = {"PIP_LLM_MODE": "local", "OLLAMA_MODEL": "phi4", "OPENAI_BASE_URL": fake.base_url}
        with mock.patch.dict(os.environ, env):
            engine = self.engine()
        self.assertEqual((engine.llm_mode, engine.llm_status(probe=False)["active_model"]), ("local", "phi4"))
        self.notice(engine)
        self.assertEqual(fake.requests[-1]["body"]["model"], "phi4")

    def test_failing_local_server_falls_back_to_rules(self) -> None:
        fake = self.ollama(["qwen2.5:7b"], chat_status=500)
        engine = self.engine()
        engine.set_llm_mode("local", base_url=fake.base_url)
        proposal = self.notice(engine)
        self.assertEqual(proposal["action_type"], "schedule_followup")  # the offline rules still answered
        meta = self.spans(engine)[-1]["metadata"]
        self.assertTrue(meta["llm_fallback"])
        self.assertFalse(meta["llm_used"])

    def test_offline_local_server_falls_back_to_rules(self) -> None:
        engine = self.engine()
        engine.set_llm_mode("local", base_url=closed_port_url())
        proposal = self.notice(engine)
        self.assertEqual(proposal["action_type"], "schedule_followup")
        self.assertTrue(self.spans(engine)[-1]["metadata"]["llm_fallback"])

    def test_local_mode_has_no_screen_reader(self) -> None:
        engine = self.engine()
        engine.set_llm_mode("local")
        self.assertIsNone(engine._screen_reader())
        self.assertIsNotNone(engine._mistake_pointer())


if __name__ == "__main__":
    unittest.main()
