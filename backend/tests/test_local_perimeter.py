"""Who may ask the local API and the offer feed, and which way local calls travel. Loopback only, fictional data."""
from __future__ import annotations

import http.client
import json
import os
import threading
import unittest
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

from backend import loopback
from backend.api.server import create_server
from backend.recall import llm
from backend.tests import test_native_reminders as native
from backend.watch.core import HttpPoster
from backend.watch.offers import FeedServer, OfferBoard, OutcomePoster
from backend.watch.teach_host import finder

JSON = {"Content-Type": "application/json"}
WRITES = ("llm/mode", "assist/table", "assist/target", "prepare", "observe", "outcome", "notice", "execute",
          "confirm-send", "undo", "cancel")
READS = ("llm/status", "playbooks", "routines", "learned", "progress/x", "progress/x?since=0", "runs/x")


def ask(port, method, path, body=None, **headers):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request(method, path, None if body is None else json.dumps(body), {**JSON, **headers})
        reply = conn.getresponse()
        return reply.status, json.loads(reply.read() or b"{}")
    finally:
        conn.close()


class LaunchToken(unittest.TestCase):
    def setUp(self):
        self.api = native.ReminderTests()
        self.addCleanup(self.api.doCleanups)
        self.api.setUp()
        self.bearer = {"Authorization": "Bearer " + self.api.key}

    def test_every_route_but_health_needs_it(self):
        with mock.patch.object(self.api.app, "handle", return_value=(200, {"reached": True})) as handle:
            for method, paths in (("POST", WRITES), ("GET", READS)):
                for path in paths:
                    body = {"x": 1} if method == "POST" else None
                    for headers in ({}, {"Authorization": "Bearer " + "0" * 64}, {"Authorization": self.api.key}):
                        self.assertEqual(ask(self.api.port, method, "/api/v1/" + path, body, **headers)[0], 403, path)
            self.assertEqual(handle.call_count, 0)
            self.assertEqual(ask(self.api.port, "POST", "/api/v1/notice", {"x": 1}, **self.bearer)[0], 200)
            self.assertEqual(ask(self.api.port, "GET", "/api/v1/routines", **self.bearer)[0], 200)
        self.assertEqual(ask(self.api.port, "GET", "/api/v1/health")[1]["status"], "ok")

    def test_the_model_cannot_be_switched_over_http(self):
        with mock.patch.object(self.api.app.recall, "set_llm_mode") as switch:
            for path in ("/v1/llm/mode", "/api/v1/llm/mode"):
                self.assertEqual(ask(self.api.port, "POST", path, {"mode": "cloud"}, **self.bearer)[0], 403)
            switch.assert_not_called()

    def test_another_dev_server_is_not_an_allowed_origin(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.api.port, timeout=5)
        self.addCleanup(conn.close)
        conn.request("GET", "/api/v1/health", headers={"Origin": "http://localhost:3000"})
        reply = conn.getresponse()
        self.assertEqual((reply.status, reply.getheader("Access-Control-Allow-Origin")), (403, None))

    def test_without_a_token_nothing_changes(self):
        self.api.app.executor.reminder_token = ""
        self.assertEqual(ask(self.api.port, "GET", "/api/v1/routines")[0], 200)
        self.assertEqual(ask(self.api.port, "POST", "/api/v1/llm/mode", {"mode": "mock"})[0], 200)
        self.assertEqual(ask(self.api.port, "GET", "/api/v1/health", Origin="http://localhost:3000")[0], 200)

    def test_the_practice_desk_never_asks_for_it(self):
        desk = create_server(port=0, app=self.api.app, web=True)
        threading.Thread(target=desk.serve_forever, kwargs={"poll_interval": .01}, daemon=True).start()
        self.addCleanup(desk.server_close)
        self.addCleanup(desk.shutdown)
        self.assertEqual(ask(desk.server_port, "GET", "/api/v1/routines")[0], 200)

    def test_the_feed_and_its_answers_need_it(self):
        board = OfferBoard(log=lambda _: None)
        feed = FeedServer(board, 0, log=lambda _: None, token=self.api.key).start()
        self.addCleanup(feed.stop)
        act = {"action": "accept", "offer_id": "offer-x", "revision": 1}
        self.assertEqual(ask(feed.port, "GET", "/v1/offer")[0], 403)
        self.assertEqual(ask(feed.port, "POST", "/v1/act", act)[0], 403)
        self.assertEqual(ask(feed.port, "GET", "/v1/offer", **self.bearer)[0], 200)
        self.assertEqual(ask(feed.port, "POST", "/v1/act", act, **self.bearer)[0], 409)

    def test_the_helpers_send_it(self):
        with self.assertRaises(urllib.error.HTTPError) as refused:
            HttpPoster(self.api.base)(self.api.event)
        self.assertEqual(refused.exception.code, 403)
        poster = HttpPoster(self.api.base, token=self.api.key)
        offer = poster(self.api.event)
        self.assertEqual(offer["decision"], "offer")
        poster.prepare(self.api.event)
        outcome = OutcomePoster(self.api.base, log=lambda _: None, token=self.api.key)
        self.assertEqual(outcome("test-mail", offer["case_id"], offer["proposal_id"], "dismissed"), 200)
        poster.cancel("gone")
        access = {"url": self.api.base, "token": self.api.key}
        with mock.patch.object(self.api.app, "handle", return_value=(200, {"id": "e1"})):
            self.assertEqual(finder(access)({}, []), "e1")
            self.assertIsNone(finder({**access, "token": ""})({}, []))
        for off in (None, {}, {"url": "", "token": ""}, {"url": "https://evil.example", "token": "x"}):
            self.assertIsNone(finder(off))

    def test_the_token_stays_on_this_mac(self):
        self.assertNotIn("Authorization", loopback.headers("https://desk.example", self.api.key))
        self.assertFalse(loopback.authorized(None, self.api.key))
        self.assertFalse(loopback.authorized("Bearer ", ""))
        self.assertFalse(loopback.authorized("Bearer é", self.api.key))


class Recorder:
    """A small local server that answers every request with one status and remembers what arrived."""

    def __init__(self, test, status=200, **extra):
        self.seen = seen = []

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                seen.append((self.path, self.rfile.read(int(self.headers["Content-Length"]))))
                self.send_response(status)
                for name, value in extra.items():
                    self.send_header(name, value)
                self.send_header("Content-Length", "2")
                self.end_headers()
                self.wfile.write(b"{}")

            def log_message(self, *args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": .01}, daemon=True).start()
        test.addCleanup(server.server_close)
        test.addCleanup(server.shutdown)
        self.base = f"http://127.0.0.1:{server.server_port}"


class NoProxyForLocalCalls(unittest.TestCase):
    def test_a_system_proxy_never_sees_local_calls(self):
        proxy, api = Recorder(self, 502), Recorder(self)
        env = {k: v for k, v in os.environ.items() if not k.lower().endswith("_proxy")}
        env["http_proxy"] = proxy.base
        with mock.patch.dict(os.environ, env, clear=True), mock.patch.object(urllib.request, "_opener", None):
            poster = HttpPoster(api.base)
            poster({"visible_text": "MAIL"})
            poster.prepare({"visible_text": "MAIL"})
            poster.cancel("p")
            OutcomePoster(api.base, log=lambda _: None)("s", "INV-1", "p", "accepted")
            finder({"url": api.base})({"label": "Save"}, [])
            llm.OpenAIDecisionClassifier(api_key="", model="m", base_url=api.base + "/v1")._post(
                api.base + "/v1/decisions", {"input": "MAIL"}, dict(JSON))
            self.assertEqual((len(api.seen), proxy.seen), (6, []))
            with self.assertRaises(urllib.error.HTTPError):  # other hosts still follow the system setting
                loopback.open_url(urllib.request.Request("http://models.example/v1", b"{}", JSON), 5)
            self.assertEqual(len(proxy.seen), 1)

    def test_a_local_call_is_never_redirected(self):
        away = Recorder(self)
        with self.assertRaises(urllib.error.HTTPError):
            HttpPoster(Recorder(self, 302, Location=away.base).base, token="t")({"visible_text": "MAIL"})
        self.assertEqual(away.seen, [])


if __name__ == "__main__":
    unittest.main()
