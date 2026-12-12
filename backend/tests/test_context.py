"""Only fictional task data. No app, screen, microphone or model calls."""
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from backend.recall.context import RecentContext
from backend.recall.diary import SessionDiary


class ContextTests(unittest.TestCase):
    def setUp(self):
        self.now = 0.0
        self.cache = RecentContext(clock=lambda: self.now, capacity=2)

    def put(self, case="a", text="Order 11", session="s", **kwargs):
        options = dict(allowed=True, complete=True, relevant=True, captured=self.now)
        options.update(kwargs)
        return self.cache.put(session, case, {"text": text}, **options)

    def test_from_capture_not_last_lookup_or_duplicate(self):
        self.put()
        self.now = 29
        self.assertIsNone(self.put())
        self.assertEqual(self.cache.get("s", "a"), {"text": "Order 11"})
        self.now = 30
        self.assertIsNone(self.cache.get("s", "a"))
        self.assertIsNone(self.put(captured=0))
        self.assertIsNone(self.put(captured=31))
        for value in (float("nan"), float("inf")):
            self.assertIsNone(self.put(captured=value))

    def test_promote_current_evidence_only(self):
        old = self.put()
        self.now = 1
        new = self.put(text="Order 12")
        self.assertIsNone(self.put(text="late", captured=0))
        self.assertFalse(self.cache.retain("s", "a", old, "selection"))
        self.assertFalse(self.cache.retain("t", "a", new, "selection"))
        self.assertFalse(self.cache.retain("s", "a", new, "scroll"))
        self.now = 29
        self.assertTrue(self.cache.retain("s", "a", new, "selection"))
        self.now = 900
        self.assertEqual(self.cache.get("s", "a")["text"], "Order 12")
        self.cache.retain("s", "a", new, "verified_change")
        self.now = 901
        self.assertFalse(self.cache.retain("s", "a", new, "verified_change"))
        self.assertIsNone(self.cache.get("s", "a"))

    def test_default_deny_missing_scope_secrets_and_incomplete_inputs(self):
        for case in (dict(allowed=False), dict(complete=False), dict(relevant=False),
                     dict(allowed=None), dict(text="Password: fictional"),
                     dict(text="x" * 2001 + " token: fictional"), dict(case=""), dict(session=""),
                     dict(text=""), dict(fragment=b"x" * 32769)):
            with self.subTest(case=list(case)):
                self.put()
                self.assertIsNone(self.put(**case))
                self.assertIsNone(self.cache.get(case.get("session", "s"), case.get("case", "a")))

    def test_isolation_eviction_and_defensive_copy(self):
        self.put()
        self.put("a", "Order 12", session="another")
        self.assertIsNone(self.cache.get("another", "b"))
        self.cache.get("s", "a")["text"] = "other"
        self.assertEqual(self.cache.get("s", "a")["text"], "Order 11")
        self.put("b")
        self.assertIsNone(self.cache.get("s", "a"))
        self.assertEqual(self.cache.get("another", "a")["text"], "Order 12")

    def test_synthetic_crop_and_lifecycle(self):
        for event in ("pause", "lock", "revoke"):
            self.now += 1
            ticket = self.put(fragment=b"fictional pixels")
            self.assertTrue(self.cache.retain("s", "a", ticket, "verified_change"))
            self.assertFalse(self.cache.get("s", "a").get("fragment"))
            self.assertIsNone(self.cache.fragment("other", "a", ticket))
            self.assertEqual(self.cache.fragment("s", "a", ticket), b"fictional pixels")
            self.cache.suspend(event)
            self.assertIsNone(self.cache.fragment("s", "a", ticket))
            self.assertIsNone(self.put())
            self.now += 1
            self.cache.resume()
            self.assertIsNone(self.put(captured=self.now - 1))
            self.assertIsNone(self.cache.get("s", "a"))

    def test_idle_expiry_without_any_lookup(self):
        expired = threading.Event()

        class TestCache(RecentContext):
            def expire(self):
                had_entries = bool(self._items)
                super().expire()
                if had_entries and not self._items:
                    expired.set()

        with patch("backend.recall.context.ORDINARY", 0.03):
            cache = TestCache()
            cache.put("s", "a", {"text": "synthetic"}, allowed=True, relevant=True, complete=True,
                      captured=cache.clock())
            self.assertTrue(expired.wait(2))
            self.assertFalse(cache._items)

    def test_diary_only_allows_screen_fields_and_no_database_content(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "empty.db"
            diary = SessionDiary(str(path))
            try:
                for stamp in ("125", 1, 10**20):
                    self.assertIsNone(diary.remember_screen("s", "a", {"text": "old", "ts_ms": stamp}))
                self.assertIsNone(diary.screen("s", "a"))
                diary.remember_screen("s", "a", {"text": "fictional-marker", "extra": "unwanted",
                                                 "screenshot_b64": "never"})
                self.assertEqual(diary.screen("s", "a"), {"text": "fictional-marker"})
                self.assertFalse(any("fictional-marker" in row for row in diary._conn.iterdump()))
                self.assertNotIn(b"fictional-marker", path.read_bytes())
                diary.context.suspend("lock")
                self.assertIsNone(diary.screen("s", "a"))
            finally:
                diary._conn.close()
