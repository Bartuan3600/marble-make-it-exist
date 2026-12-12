"""Only fictional task data. No app, screen, microphone or model calls."""
from pathlib import Path
import tempfile
import threading
import unittest
from unittest.mock import patch

from backend.recall.context import MAX_MARKS, RecentContext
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

    def test_invalidation_cannot_resurrect_a_superseded_screen_or_crop(self):
        for flag in ("complete", "relevant", "allowed"):
            with self.subTest(flag=flag):
                self.now = 10
                first = self.put(flag, "promise", captured=0, fragment=b"fictional pixels")
                self.assertIsNotNone(first)
                self.assertIsNotNone(self.put(flag, "cleared", captured=3))
                self.assertIsNone(self.put(flag, "loading", captured=5, **{flag: False}))
                for stamp in (0, 3, 5):
                    self.assertIsNone(self.put(flag, "promise", captured=stamp, fragment=b"old"))
                self.assertIsNone(self.cache.get("s", flag))
                self.assertIsNone(self.cache.fragment("s", flag, first))
                self.assertFalse(self.cache.retain("s", flag, first, "selection"))
                self.assertIsNotNone(self.put(flag, "fresh", captured=6))
                self.assertIsNone(self.put(flag, "stale", captured=4, complete=False))
                self.assertEqual(self.cache.get("s", flag)["text"], "fresh")

    def test_repeated_text_advances_order_without_extending_lifetime(self):
        self.put(text="cleared")
        self.now = 29
        self.assertIsNone(self.put(text="cleared"))
        self.assertIsNone(self.put(text="promise", captured=20))
        self.now = 30
        self.assertIsNone(self.cache.get("s", "a"))
        self.assertIsNone(self.put(text="promise", captured=20))
        self.assertIsNotNone(self.put(text="fresh"))

    def test_invalidation_order_is_bounded_and_expires(self):
        for i in range(MAX_MARKS + 2):
            self.now = i / 100
            self.assertIsNone(self.put(str(i), complete=False))
        self.assertLessEqual(len(self.cache._seen), MAX_MARKS)
        self.assertIsNone(self.put("0", captured=0))
        self.assertFalse(self.cache._items)
        self.now += 30.1
        self.cache.expire()
        self.assertFalse(self.cache._seen)
        self.assertIsNotNone(self.put("0"))
        self.cache.suspend("lock")
        self.assertFalse(self.cache._seen)

    def test_same_millisecond_replay_cannot_win_by_arriving_later(self):
        diary = SessionDiary(":memory:")
        diary.context = self.cache
        try:
            with patch("backend.recall.diary.time.time", return_value=100):
                self.now = 10
                self.assertIsNotNone(diary.remember_screen("s", "a", dict(text="promise", ts_ms=91000)))
                diary.remember_screen("s", "a", dict(text="loading", ts_ms=95000, relevant=False))
                self.now += .0004
                self.assertIsNone(diary.remember_screen("s", "a", dict(text="old", ts_ms=95000)))
                self.assertIsNone(diary.screen("s", "a"))
                self.assertIsNotNone(diary.remember_screen("s", "b", dict(text="other", ts_ms=91000)))
                self.assertIsNotNone(diary.remember_screen("s", "a", dict(text="new", ts_ms=95001)))
        finally:
            diary._conn.close()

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
