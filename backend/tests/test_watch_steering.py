"""Fictional mail, real loopback feed and mock PipApp. No desktop or provider."""

import http.client
import json
import threading
from datetime import date
from unittest.mock import Mock

from backend.tests.test_watch import DEFINITE, PAID, WatchFeedFixture
from backend.watch.axtext import TextResult
from backend.watch.core import describe_event
from backend.watch.offers import NOTE_TIMEOUT_S


def proposal(offer):
    return offer["state"]["proposal"]


class DelayedModel:
    def __init__(self):
        self.started = threading.Event()
        self.release = threading.Event()

    def interpret(self, note, allowed, context):
        self.started.set()
        self.release.wait(5)
        return {"field": "date_shift_days", "value": 2}


class SteeringTests(WatchFeedFixture):
    def setUp(self):
        super().setUp()
        self.app.recall._today = lambda: date(2026, 12, 12)
        self.start({"Mail.rtf": DEFINITE}, cooldown_ms=20_000)
        self.first = self.offer_in("Mail.rtf")
        self.cancelled = []
        self.retired_late = threading.Event()

        def cancel(pid):
            self.cancel(pid)
            self.cancelled.append(pid)
            if pid != proposal(self.first)["proposal_id"]:
                self.retired_late.set()

        self.board.cancel = cancel

    def snapshot(self, after=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.feed.port, timeout=4)
        path = "/v1/offer" if after is None else f"/v1/offer?after={after}&wait=2"
        try:
            conn.request("GET", path)
            response = conn.getresponse()
            self.assertEqual(response.status, 200)
            snap = json.loads(response.read())
            if after is not None:
                self.assertGreater(snap["revision"], after)
            return snap
        finally:
            conn.close()

    def correct(self, original, note):
        before = self.snapshot()["revision"]
        status, response = self.act("note", original, user_note=note)
        self.assertEqual((status, response), (202, dict(mode="pending", offer_id=original["offer_id"],
                                                      revision=original["revision"])))
        # Reserving the offer wakes long polls. Wait for the next change, even for a fast local reply.
        current = self.snapshot(after=before + 1)["current"]
        if current:
            self.assertEqual(current["state"]["mode"], "offer")
            self.assertEqual(current["window"], original["window"])
            self.assertEqual(current["binding"], original["binding"])
            self.assertNotEqual(current["offer_id"], original["offer_id"])
            self.assertGreater(current["revision"], original["revision"])
            self.assertNotEqual(proposal(current)["proposal_id"], proposal(original)["proposal_id"])
            self.assertNotIn(note, json.dumps(current, ensure_ascii=False))
        return current

    def assert_date(self, offer, day):
        self.assertEqual(proposal(offer)["kind"], "offer")
        self.assertEqual([(g["field_id"], g["value"]) for g in proposal(offer)["ghost_fields"]],
                         [("followup-date", day)])

    def test_why_two_corrections_and_one_fresh_approval(self):
        monday = self.snapshot()["current"]
        self.assert_date(monday, "2026-12-14")
        self.assertIn("Fri 11 Dec", proposal(monday)["why"])
        for question in ("Why Monday?", "why Monday", "Wednesday?"):
            self.assertEqual(self.act("note", monday, user_note=question)[0], 400)
        self.assertEqual(self.current(), monday)
        self.assertEqual(self.notices, ["INV-204"])

        self.w.poster = Mock(wraps=self.w.poster)
        wednesday = self.correct(monday, "Make it Wednesday")
        self.assert_date(wednesday, "2026-12-16")
        self.assertEqual(self.act("accept", monday)[0], 409)
        self.assertEqual(self.act("note", monday, user_note="Make it Wednesday")[0], 409)
        thursday = self.correct(wednesday, "one day later")
        self.assert_date(thursday, "2026-12-17")
        self.assertEqual(self.act("accept", wednesday)[0], 409)
        self.assertEqual(self.act("accept", dict(thursday, revision=wednesday["revision"]))[0], 409)
        self.assertFalse(self.forwards)
        self.assertFalse(self.board.outcomes)
        self.assertEqual(self.w.poster.call_count, 2)
        for call, parent, note in zip(self.w.poster.call_args_list, (monday, wednesday),
                                      ("Make it Wednesday", "one day later")):
            event = call.args[0]
            self.assertEqual(event, dict(session_id=self.w.config.session_id, surface="desktop", app="TextEdit",
                                         case_id="INV-204", workflow_hint="unknown", routine_hint="invoice-follow-up",
                                         idle_ms=2100, user_typing=False, user_note=note,
                                         in_reply_to=proposal(parent)["proposal_id"]))
            self.assertNotIn(note, describe_event(event))
            self.assertNotIn(note, repr(self.logs + self.wlogs) + repr(self.board.offers))

        status, body = self.act("accept", thursday)
        pid = proposal(thursday)["proposal_id"]
        self.assertEqual((status, body["forwarded"], body["proposal_id"]), (200, True, pid))
        self.assertEqual(self.act("accept", thursday)[0], 409)
        self.assertEqual(self.act("note", thursday, user_note="one day later")[0], 409)
        self.assertEqual(self.forwards, [(self.w.config.session_id, "INV-204", pid, "accepted")])
        self.assertEqual(self.board.outcomes, [("INV-204", pid, "accepted")])
        self.assert_feedback_only()

    def test_unclear_keeps_old_date_in_recall_but_cannot_be_approved(self):
        hold = self.correct(self.first, "Some other time please")
        p = proposal(hold)
        raw = self.app.executor.offers[p["proposal_id"]]["proposal"]
        self.assertEqual(raw["ghost_fields"][0]["value"], "2026-12-14")
        self.assertEqual((p["kind"], p["ghost_fields"]), ("question", []))
        self.assertIn("?", p["why"])
        self.assertNotIn("2026-12-14", json.dumps(hold))
        self.assertEqual(self.act("accept", hold)[0], 409)
        self.assertEqual(self.current(), hold)
        self.assert_date(self.correct(hold, "Make it Wednesday"), "2026-12-16")
        self.assertFalse(self.forwards)
        self.assert_feedback_only()

    def test_rejects_bad_inputs_and_stale_bindings_without_consuming(self):
        for value in (None, 42, {}, "", "  ", "x" * 281, "\x00", "\ud800"):
            self.assertEqual(self.act("note", self.first, user_note=value)[0], 400)
        for key in ("in_reply_to", "case_id", "session_id", "screenshot_b64", "visible_text"):
            self.assertEqual(self.act("note", self.first, user_note="Wednesday", **{key: "x"})[0], 400)
        self.assertEqual(self.act("accept", self.first, user_note="yes")[0], 400)
        self.assertEqual(self.act("note", self.first, revision=True, user_note="Wednesday")[0], 400)
        self.assertEqual(self.act("note", self.first, revision=self.board.revision, user_note="Wednesday")[0], 409)
        self.assertEqual(self.current(), self.first)
        self.assertEqual(self.notices, ["INV-204"])
        self.assertFalse(self.forwards)

    def stall(self):
        self.model = DelayedModel()
        self.app.recall._note_override = self.model
        self.addCleanup(self.model.release.set)
        status, response = self.act("note", self.first, user_note="Adjust the timing please")
        self.assertEqual(status, 202)
        self.assertEqual(response, dict(mode="pending", offer_id=self.first["offer_id"],
                                        revision=self.first["revision"]))
        self.assertTrue(self.model.started.wait(2))

    def test_stop_during_inference_discards_late_replacement(self):
        self.stall()
        self.desk.key_idle = 100  # submit key, same message: Stop must remain addressable
        self.tick(idle=100)
        pending = self.snapshot()["current"]
        self.assertEqual(pending["state"], dict(mode="pending", proposal=None, watching=True, executes=False))
        self.assertLessEqual(pending["expires_in_s"], NOTE_TIMEOUT_S)
        self.assertEqual(self.act("note", pending, user_note="Adjust the timing please")[0], 409)
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.assertEqual(self.act("dismiss", pending, revision=999)[0], 409)
        self.assertEqual(self.notices, ["INV-204", "INV-204"])
        status, body = self.act("dismiss", self.first)
        self.assertEqual((status, body["stopped"], body["forwarded"]), (200, True, False))
        self.assertIsNone(self.current())
        self.assertFalse(self.model.release.is_set())
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.app.executor.current)
        self.tick()
        self.assertIsNone(self.current())
        self.assertFalse(self.board.offers)
        self.assertIn("INV-204", self.w.waved_off)
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.assertFalse(self.forwards)
        self.assertFalse(self.board.outcomes)
        self.assertNotIn("Adjust the timing", repr(self.logs + self.wlogs))
        self.assert_feedback_only()

    def test_same_window_message_switch_while_stalled_even_if_switched_back(self):
        self.stall()
        self.desk.text = PAID
        self.tick(idle=100)  # same title, inside cooldown, before the next pause
        self.assertIsNone(self.current())
        self.desk.text = DEFINITE
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.tick()
        self.assertFalse(self.board.offers)
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_switch_between_ticks_before_replacement(self):
        self.stall()
        self.desk.text = PAID
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.board.offers)
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.assert_feedback_only()

    def test_late_reply_cannot_replace_or_cancel_newer_mail_offer(self):
        returned, deliver = threading.Event(), threading.Event()
        self.addCleanup(deliver.set)

        def delayed_delivery(event):
            result = self.poster(event)
            if "user_note" in event:
                returned.set()
                deliver.wait(5)
            return result

        self.w.poster = delayed_delivery
        self.assertEqual(self.act("note", self.first, user_note="Wednesday")[0], 202)
        self.assertTrue(returned.wait(2))
        late = self.app.executor.current[self.w.config.session_id]
        self.w.detector.cooldown_ms = 0
        self.desk.text = DEFINITE.replace("INV-204", "INV-118")
        other = self.offer_in("Mail.rtf")
        self.assertEqual(proposal(other)["case_id"], "INV-118")
        deliver.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertIn(late, self.cancelled)
        self.assertTrue(self.api_has(proposal(other)["proposal_id"]))
        self.assertEqual(self.current(), other)
        self.assertEqual(self.act("note", self.first, user_note="one day later")[0], 409)
        self.assert_feedback_only()

    def test_approval_rechecks_source_between_ticks(self):
        wednesday = self.correct(self.first, "Make it Wednesday")
        self.desk.text = PAID
        self.assertEqual(self.act("accept", wednesday)[0], 409)
        self.assertFalse(self.forwards)
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_typing_hides_correction_until_same_source_is_verified_again(self):
        wednesday = self.correct(self.first, "Make it Wednesday")
        self.desk.key_idle = 100
        self.tick(idle=100)
        self.assertIsNone(self.current())
        self.assertEqual(self.act("accept", wednesday)[0], 409)
        self.assertEqual(self.act("note", wednesday, user_note="one day later")[0], 409)
        self.desk.key_idle = 1000
        self.tick()
        self.assertEqual(self.current()["offer_id"], wednesday["offer_id"])
        self.assert_date(self.correct(wednesday, "one day later"), "2026-12-17")
        self.assert_feedback_only()

    def test_focus_changes_case_with_unchanged_window_text(self):
        self.desk.focus = ("AXRow", "INV-118")
        self.assertEqual(self.act("note", self.first, user_note="Wednesday")[0], 409)
        self.assertEqual(self.notices, ["INV-204"])
        self.assertIsNone(self.current())
        self.assert_feedback_only()

    def test_wrong_case_response_is_discarded(self):
        self.w.poster = lambda event: dict(self.poster(event), case_id="INV-118")
        self.assertIsNone(self.correct(self.first, "Make it Wednesday"))
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_backend_already_revoked_parent_cannot_restore_an_offer(self):
        self.cancel(proposal(self.first)["proposal_id"])
        self.assertIsNone(self.correct(self.first, "Make it Wednesday"))
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_close_while_stalled_never_repopulates_the_board(self):
        self.stall()
        self.board.close()
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertTrue(self.snapshot()["closed"])
        self.assertFalse(self.board.offers)
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_missing_kind_cannot_promote_a_question_to_an_offer(self):
        self.w.poster = lambda event: dict(self.poster(event), kind=None)
        self.assertIsNone(self.correct(self.first, "Some other time please"))
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_late_transcript_after_message_change_is_never_posted(self):
        self.desk.text = PAID
        self.assertEqual(self.act("note", self.first, user_note="Make it Wednesday")[0], 409)
        self.assertEqual(self.notices, ["INV-204"])
        self.assertIsNone(self.current())
        self.assert_feedback_only()

    def test_unreadable_or_truncated_source_cannot_validate_reply(self):
        self.stall()
        self.w.read_text = Mock(return_value=TextResult(text=DEFINITE, stopped="time"))
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.board.offers)
        self.assert_feedback_only()

    def test_deadline_expires_without_waiting_for_inference(self):
        self.stall()
        self.clock.t += int(NOTE_TIMEOUT_S * 1000)
        self.tick()
        self.assertIsNone(self.current())
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.model.release.set()
        self.assertTrue(self.retired_late.wait(2))
        self.assertFalse(self.board.offers)
        self.assertFalse(self.app.executor.current)
        self.assert_feedback_only()

    def test_response_lost_after_api_replacement_fails_closed_locally(self):
        def lose_response(event):
            self.poster(event)
            raise TimeoutError("private time request and Fern Workshop")

        self.w.poster = lose_response
        self.assertIsNone(self.correct(self.first, "private time request Wednesday"))
        self.assertEqual(self.act("accept", self.first)[0], 409)
        self.assertNotIn("private time request", repr(self.logs + self.wlogs))
        # The response was lost. The watcher doesn't know the new id and cannot revoke it.
        unknown = self.app.executor.current[self.w.config.session_id]
        self.assertNotEqual(unknown, proposal(self.first)["proposal_id"])
        self.assertFalse(self.board.offers)
        self.assert_feedback_only()

    def test_no_local_only_success_for_unconfirmed_corrected_approval(self):
        wednesday = self.correct(self.first, "Make it Wednesday")
        self.w.outcome = lambda *args: None
        self.assertEqual(self.act("accept", wednesday)[0], 502)
        self.assertFalse(self.board.outcomes)
        self.assertEqual(self.act("accept", wednesday)[0], 409)
        self.assert_feedback_only()
