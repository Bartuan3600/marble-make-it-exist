"""One study per opted-in routine. Only subsequent manual actions are evidence."""
from datetime import date
import unittest

from backend.recall.clarify import FollowUps

FRI, MON, TUE, WED, NEXT = [date(2026, 12, day) for day in (11, 14, 15, 16, 21)]


class ClarificationTests(unittest.TestCase):
    def setUp(self):
        self.study = FollowUps()

    def train(self):
        first = self.study.begin("a", 1, FRI)
        self.assertTrue(self.study.observe(first, MON, source="manual", verified=True))

    def test_only_different_outcomes_in_an_open_review_warrant_a_question(self):
        self.train()
        same = self.study.begin("b", 2, FRI)
        self.assertEqual(same.dates, (MON,))
        self.assertIsNone(self.study.ask(same, reviewing=True))
        self.assertTrue(self.study.observe(same, MON, source="manual", verified=True))
        different = self.study.begin("c", 3, TUE)
        self.assertEqual(different.dates, (WED, NEXT))
        self.assertIn("manual", different.wait_for)
        self.assertIsNone(self.study.ask(different, reviewing=False))
        self.assertIsNone(self.study.ask(different, reviewing=True, typing=True))
        self.assertIsNone(self.study.ask(different, reviewing=True, outcome_pending=True))
        q = self.study.ask(different, reviewing=True)
        self.assertEqual(q.text, "Follow up Wed 16 Dec or Mon 21 Dec?")
        self.assertIsNone(self.study.ask(different, reviewing=True))
        self.assertIsNone(self.study.answer(q, FRI))
        self.assertEqual(self.study.answer(q, WED), WED)
        self.assertIsNone(self.study.answer(q, NEXT))
        self.assertEqual(self.study.evidence, 2)
        self.assertFalse(self.study.observe(different, WED, source="manual", verified=True))
        self.assertEqual(self.study.begin("d", 4, TUE).dates, (WED, NEXT))

    def test_no_evidence_no_credit_for_replays_or_assisted_outcomes(self):
        cold = self.study.begin("a", 1, TUE)
        self.assertIsNone(self.study.ask(cold, reviewing=True))
        self.assertFalse(self.study.observe(cold, None, source="manual", verified=True))
        self.assertFalse(self.study.observe(cold, NEXT, source="manual", verified=False))
        self.assertFalse(self.study.observe(cold, WED, source="agent", verified=True))
        self.assertTrue(self.study.observe(cold, NEXT, source="manual", verified=True))
        replay = self.study.begin("a", 2, TUE)
        self.assertFalse(self.study.observe(replay, NEXT, source="manual", verified=True))
        self.assertEqual(self.study.evidence, 1)
        self.assertEqual(self.study.begin("b", 3, TUE).dates, (NEXT,))

    def test_hold_after_conflicting_manual_observation(self):
        self.train()
        tuesday = self.study.begin("b", 2, TUE)
        self.assertTrue(self.study.observe(tuesday, WED, source="manual", verified=True))
        fresh = self.study.begin("c", 3, TUE)
        self.assertEqual(fresh.dates, (WED,))
        self.assertTrue(self.study.observe(fresh, NEXT, source="manual", verified=True))
        self.assertEqual((self.study.hits, self.study.misses), (0, 1))
        self.assertTrue(self.study.on_hold)
        held = self.study.begin("d", 4, TUE)
        self.assertEqual(held.dates, ())
        self.assertIsNone(self.study.ask(held, reviewing=True))

    def test_a_real_prediction_can_score_once(self):
        self.train()
        fresh = self.study.begin("b", 2, FRI)
        for expected in [True, False]:
            self.assertEqual(self.study.observe(fresh, MON, source="manual", verified=True), expected)
        self.assertEqual((self.study.hits, self.study.misses), (1, 0))

    def test_old_foreign_skipped_or_changed_questions_are_inert(self):
        self.train()
        original = self.study.begin("b", 2, TUE)
        question = self.study.ask(original, reviewing=True)
        other = FollowUps()
        self.assertIsNone(other.answer(question, WED))
        self.assertFalse(other.observe(original, WED, source="manual", verified=True))
        revised = self.study.begin("b", 3, TUE)
        self.assertIsNone(self.study.answer(question, WED))
        self.assertIsNone(self.study.ask(revised, reviewing=True))
        self.assertIsNone(self.study.begin("b", 2, TUE))
        fresh = self.study.begin("c", 4, TUE)
        swap = self.study.ask(fresh, reviewing=True)
        self.assertIsNotNone(swap)
        self.assertIsNone(self.study.answer(swap, None))
        self.assertIsNone(self.study.answer(swap, WED))
        self.assertIsNone(self.study.ask(fresh, reviewing=True))
        self.assertEqual(other.evidence, 0)
        self.assertEqual(self.study.evidence, 1)

    def test_dismiss_before_review_and_invalidate_on_pause(self):
        self.train()
        b = self.study.begin("b", 2, TUE)
        self.study.dismiss(b)
        self.assertIsNone(self.study.ask(self.study.begin("b", 3, TUE), reviewing=True))
        c = self.study.begin("c", 4, TUE)
        q = self.study.ask(c, reviewing=True)
        self.study.cancel()
        self.assertIsNone(self.study.answer(q, WED))
        self.assertIsNone(self.study.ask(c, reviewing=True))
        self.assertIsNone(self.study.begin("", 5, TUE))
        self.assertEqual(self.study.evidence, 1)
