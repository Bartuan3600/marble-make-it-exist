"""Fictional integer IDs only. Workers receive an ID and a cancellation check."""
import threading
import time
import unittest

from backend.recall.background import Background


class WorkerTests(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.work = Background(workers=2, capacity=2, clock=lambda: self.now)
        self.addCleanup(self.work.close)
        self.task = self.work.begin("mail", 1, allowed=True, expires=10)

    def settle(self):
        stop = time.monotonic() + 3
        while self.work.stats()["pending"]:
            self.assertLess(time.monotonic(), stop)
            time.sleep(.001)

    def test_duplicates_collapse_disagreements_survive_either_order(self):
        for revision, first, second in [(2, "wed", "wed"), (3, "wed", "mon"), (4, "mon", "wed")]:
            task = self.work.begin("mail", revision, allowed=True, expires=10)
            both = threading.Barrier(2, timeout=2)

            def propose(value):
                def analyze(evidence, cancelled):
                    both.wait()
                    return value
                return analyze

            self.assertTrue(self.work.submit(task, 7, "a", propose(first)))
            self.assertFalse(self.work.submit(task, 7, "a", propose(second)))
            self.assertTrue(self.work.submit(task, 7, "b", propose(second)))
            self.settle()
            self.assertEqual(self.work.results(task), {7: tuple(sorted({first, second}))})
            self.assertFalse(self.work.submit(task, 7, "b", propose(first)))
        self.assertEqual(self.work.stats()["duplicates"], 6)

    def test_busy_pool_cannot_delay_lookup_or_return_a_partial_choice(self):
        release = threading.Event()
        self.addCleanup(release.set)
        started = threading.Event()

        def slow(evidence, cancelled):
            started.set()
            release.wait(3)
            return "mon"

        self.assertTrue(self.work.submit(self.task, 1, "fast", lambda *_: "wed"))
        self.settle()
        self.assertTrue(self.work.submit(self.task, 1, "second", slow))
        self.assertTrue(started.wait(1))
        self.assertTrue(self.work.submit(self.task, 2, "second", slow))
        self.assertFalse(self.work.submit(self.task, 3, "third", slow))
        self.assertEqual(self.work.results(self.task), {})
        self.assertEqual(self.work.stats()["pending"], 2)
        self.assertEqual(self.work.stats()["dropped"], 1)
        release.set()
        self.settle()
        self.assertEqual(self.work.results(self.task), {1: ("mon", "wed"), 2: ("mon",)})

    def test_stale_result_discarded_after_switch_and_revoke(self):
        gate, entered, stopped = threading.Event(), threading.Event(), threading.Event()
        self.addCleanup(gate.set)

        def stale(evidence, cancelled):
            entered.set()
            gate.wait(2)
            if cancelled():
                stopped.set()
            return "old"

        self.work.submit(self.task, 1, "slow", stale)
        self.assertTrue(entered.wait(1))
        other = self.work.begin("sheet", 2, allowed=True, expires=10)
        self.assertFalse(self.work.submit(self.task, 2, "late", stale))
        self.assertIsNone(self.work.begin("mail", 1, allowed=True, expires=10))
        self.work.submit(other, 1, "new", lambda *_: "wed")
        gate.set()
        self.settle()
        self.assertTrue(stopped.is_set())
        self.assertEqual(self.work.results(other), {1: ("wed",)})
        self.assertFalse(self.work.results(self.task))
        self.assertIsNone(self.work.begin("sheet", 3, allowed=False, expires=10))
        self.assertFalse(self.work.results(other))
        self.assertFalse(self.work.submit(None, 1, "new", stale))

    def test_expired_decisions_errors_and_counts_contain_no_content(self):
        def broken(*_):
            raise ValueError("fixture-only")

        self.work.submit(self.task, 92, "reader", broken)
        self.work.submit(self.task, 93, "reader", lambda *_: "wed")
        self.settle()
        self.assertEqual(self.work.results(self.task), {93: ("wed",)})
        self.assertEqual(self.work.stats()["dropped"], 1)
        self.assertTrue(all(type(v) is int for v in self.work.stats().values()))
        self.now = 10
        self.assertFalse(self.work.results(self.task))
        self.assertFalse(self.work.submit(self.task, 1, "reader", broken))
        self.assertIsNone(self.work.begin("mail", 2, allowed=True, expires=10))

    def test_default_single_worker_revocation_skips_queued_job(self):
        work = Background(capacity=2)
        self.addCleanup(work.close)
        started, release, ran = threading.Event(), threading.Event(), threading.Event()
        self.addCleanup(release.set)

        def slow(*_):
            started.set()
            release.wait(2)
            return "wed"

        task = work.begin("mail", 1, allowed=True, expires=time.monotonic() + 10)
        work.submit(task, 1, "a", slow)
        self.assertTrue(started.wait(1))
        work.submit(task, 2, "a", lambda *_: ran.set())
        work.cancel()
        release.set()
        work.close()
        self.assertFalse(ran.is_set())
        self.assertFalse(work.results(task))
        self.assertIsNone(work.begin("mail", 2, allowed=True, expires=time.monotonic() + 10))
        self.assertFalse(work.submit(task, 3, "a", slow))
        self.assertEqual(work.stats()["pending"], 0)

    def test_expiry_during_analysis_and_repeated_switches_cannot_flood_the_queue(self):
        release, started = threading.Event(), threading.Event()
        self.addCleanup(release.set)

        def delayed(*_):
            started.set()
            release.wait(2)
            return "wed"

        self.work.submit(self.task, 1, "a", delayed)
        self.assertTrue(started.wait(1))
        self.now = 10
        self.assertFalse(self.work.results(self.task))
        started.clear()
        second = self.work.begin("sheet", 2, allowed=True, expires=20)
        self.assertTrue(self.work.submit(second, 1, "a", delayed))
        self.assertTrue(started.wait(1))
        for revision in range(3, 103):
            task = self.work.begin("sheet", revision, allowed=True, expires=20)
            self.assertFalse(self.work.submit(task, 1, "a", delayed))
            self.assertEqual(self.work.stats()["pending"], 2)
        self.assertEqual(self.work.stats()["dropped"], 100)
        release.set()
        self.settle()
        self.assertFalse(self.work.results(self.task))
        self.assertFalse(self.work.results(task))
