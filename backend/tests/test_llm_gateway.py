"""Model calls without a network: the policy table, the OpenAI request shapes, limits on what leaves and comes back."""
from __future__ import annotations

import io
import json
import os
import threading
import time
import unittest
import urllib.error
from datetime import date
from pathlib import Path
from unittest import mock

from backend.api.server import PipApp
from backend.executor.safety import SafetyGate, commits
from backend.llm import assist, client, policy
from backend.recall import diary as diary_mod
from backend.recall import learning as learning_mod
from backend.recall import llm
from backend.recall.cards import latest_reply
from backend.recall.checks import reminder_conflict
from backend.recall.engine import MODEL_ALONE_MIN, RecallEngine
from backend.recall.notes import BOUNDARY_RE
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient
from backend.tests import test_native_reminders as native
from backend.tests import test_teach_replay
from backend.tests import test_watch as watch
from backend.watch.core import HttpPoster
from backend.watch.offers import OfferBoard, reminder_approval

TODAY = date(2026, 12, 12)
CLOUD = {"MOCK_MODE": "true", "PIP_LLM_MODE": "cloud", "OPENAI_API_KEY": "test-key", "OPENAI_BASE_URL": "",
         "OPENAI_MODEL": "", "OPENAI_DECISION_MODEL": "", "OPENAI_UI_MODEL": "", "OPENAI_TABLE_MODEL": "",
         "LANGFUSE_PUBLIC_KEY": "",
         "LANGFUSE_SECRET_KEY": "", "PIP_DIARY_PATH": ":memory:", "PIP_LEARNED_PATH": ":memory:",
         "PIP_DB_PATH": ":memory:", "PIP_TODAY": TODAY.isoformat()}
RULES = {**CLOUD, "PIP_LLM_MODE": "", "OPENAI_API_KEY": ""}
NEW_WORDING = "Subject: INV-204 overdue invoice\n\nYour invoice is included in our run on 23 December. It gets paid then."


def notice(text=NEW_WORDING, **extra):
    return {"session_id": "s1", "case_id": "INV-204", "case_title": "Fern", "surface": "desktop", "app": "Mail",
            "window_title": "Re: INV-204 overdue invoice", "workflow_hint": "unknown", "visible_text": text,
            "idle_ms": 2000, "user_typing": False, **extra}


def decision(choice="promises_date", p=0.75):
    return {"answers": [{"type": "choice", "choice": choice, "confidence": p,
                         "probabilities": [{"value": choice, "probability": p}]}],
            "usage": {"input_tokens": 300, "output_tokens": 0}}


def answer(data):
    return {"status": "completed", "usage": {"input_tokens": 50, "output_tokens": 9}, "output": [
        {"type": "message", "content": [{"type": "output_text", "text": json.dumps(data)}]}]}


class Wire:
    """Stands in for the network below every client and keeps what would have been sent."""

    def __init__(self, *replies, delay=0.0):
        self.replies, self.sent, self.delay = list(replies), [], delay

    def __call__(self, request, timeout=None):
        self.sent.append({"url": request.full_url, "body": json.loads(request.data), "timeout": timeout})
        time.sleep(self.delay)
        reply = self.replies.pop(0) if len(self.replies) > 1 else self.replies[0]
        if isinstance(reply, Exception):
            raise reply
        return io.BytesIO(json.dumps(reply).encode())


class Gateway(unittest.TestCase):
    def use(self, env, *replies, **kw):
        wire = Wire(*replies, **kw)
        for patch in (mock.patch.dict(os.environ, env), mock.patch("urllib.request.urlopen", wire)):
            patch.start()
            self.addCleanup(patch.stop)
        diary_mod.reset_shared()
        learning_mod.reset_shared()
        client._calls.clear()
        llm.NO_DECISIONS.clear()
        return wire

    def engine(self):
        return RecallEngine(PlaybookStore(), TelemetryClient())

    # ------------------------------------------------------------ policy
    def test_every_job_has_a_budget_a_privacy_line_and_a_fallback(self):
        for task in policy.TASKS.values():
            self.assertIn(task.lane, ("autocomplete", "thinking"))
            self.assertLessEqual(task.timeout_s, 3 if task.lane == "autocomplete" else 8)
            self.assertTrue(task.sends and task.fallback)

    def test_rules_only_never_touches_the_network(self):
        wire = self.use(RULES, AssertionError("network"))
        app = PipApp()
        app.recall.evaluate_notice(notice())
        app.recall.prepare(notice())
        for path, body in (("table", self.table()), ("target", self.target())):
            self.assertEqual(app.handle("POST", "/api/v1/assist/" + path, body)[0], 503)
        self.assertEqual(wire.sent, [])

    # ------------------------------------------------------------ what leaves the Mac
    def test_prompt_has_no_other_case_and_no_card_number(self):
        wire = self.use(CLOUD, decision())
        engine = self.engine()
        engine._log("s1", "INV-999", "note", "Larkspur owes 40,000")
        engine.evaluate_notice(notice(NEW_WORDING + " Card 4111 1111 1111 1111. IBAN NL91 ABNA 0417 1643 00.",
                                      case_title="Fern DE89 3704 0044 0532 0130 00"))
        self.assertEqual(wire.sent[0]["url"], "https://api.openai.com/v1/decisions")
        sent = json.dumps(wire.sent)
        self.assertIn("23 December", sent)
        for private in ("INV-999", "Larkspur", "4111", "ABNA", "3704", "test-key"):
            self.assertNotIn(private, sent)

    def test_typed_answers_use_responses_without_storage_or_thinking_time(self):
        wire = self.use(CLOUD, answer({"understood": True, "keep": ["r1"], "date": None}))
        status, reply = PipApp().handle("POST", "/api/v1/assist/table", self.table())
        self.assertEqual((status, reply["keep"]), (200, ["INV-1"]))
        sent = wire.sent[-1]
        self.assertNotIn("INV-", json.dumps(sent["body"]["text"]), "the schema names rows, not ids")
        self.assertEqual(sent["url"], "https://api.openai.com/v1/responses")
        self.assertIs(sent["body"]["store"], False)
        self.assertEqual(sent["body"]["reasoning"], {"effort": "none"})
        self.assertIs(sent["body"]["text"]["format"]["strict"], True)
        self.assertEqual(sent["timeout"], policy.TASKS["table_change"].timeout_s)

    def test_the_call_log_keeps_numbers_only(self):
        self.use(CLOUD, decision())
        engine = self.engine()
        engine.evaluate_notice(notice())
        self.assertEqual(engine.last_meta["model_call"]["tokens_in"], 300)
        span = engine.telemetry.local_spans[-1]
        self.assertEqual((span["name"], span["metadata"]["observation_type"], span["metadata"]["model"]),
                         ("model_call", "generation", "gpt-6-luna"))
        status = json.dumps(engine.llm_status(probe=False))
        self.assertIn("median_ms", status)
        for private in ("December", "Fern", "test-key"):
            self.assertNotIn(private, status + json.dumps(client.recent()))

    # ------------------------------------------------------------ when the model fails
    def test_failures_fall_back_to_the_rules(self):
        http = lambda code: urllib.error.HTTPError("u", code, "x", {}, io.BytesIO())
        for failure, code in ((TimeoutError(), "timeout"), (http(401), "http_401"), (http(429), "http_429"),
                              ({"answers": []}, "bad_answer"), (decision("made_up"), "bad_answer")):
            with self.subTest(code):
                self.use(CLOUD, failure)
                engine = self.engine()
                self.assertEqual(engine.evaluate_notice(notice())["decision"], "stay_silent")
                clear = engine.evaluate_notice(notice("INV-204: we will pay on 23 December."))
                self.assertEqual(clear["decision"], "offer")
                self.assertEqual(client.recent()[0]["outcome"], code)

    def test_a_server_without_decisions_is_asked_only_once(self):
        chat = {"choices": [{"message": {"content": json.dumps({"option": "promises_date", "confidence": .8})}}]}
        missing = urllib.error.HTTPError("u", 404, "x", {}, io.BytesIO())
        wire = self.use({**CLOUD, "OPENAI_BASE_URL": "http://models.example/v1"}, missing, chat)
        for session in ("a", "b"):
            self.engine().evaluate_notice(notice(session_id=session))
        self.assertEqual([s["url"].rsplit("/", 1)[1] for s in wire.sent], ["decisions", "completions", "completions"])

    def test_one_bad_request_does_not_switch_decisions_off(self):
        """At OpenAI the rules answer that one question; a custom server may be asked by chat, but only this once."""
        chat = {"choices": [{"message": {"content": json.dumps({"option": "promises_date", "confidence": .8})}}]}
        for base, asked in (("", ["decisions", "decisions"]),
                            ("http://models.example/v1", ["decisions", "completions", "decisions"])):
            with self.subTest(base=base):
                bad = urllib.error.HTTPError("u", 400, "x", {}, io.BytesIO())
                wire = self.use({**CLOUD, "OPENAI_BASE_URL": base}, bad, *([chat] if base else []), decision())
                first, second = (self.engine().evaluate_notice(notice(session_id=s)) for s in "ab")
                self.assertEqual([s["url"].rsplit("/", 1)[1] for s in wire.sent], asked)
                self.assertEqual((first["decision"] == "offer", second["decision"]), (bool(base), "offer"))

    def test_openai_is_never_asked_by_chat_completions(self):
        missing = urllib.error.HTTPError("u", 404, "x", {}, io.BytesIO())
        wire = self.use(CLOUD, missing, decision())
        for session in "ab":
            self.engine().evaluate_notice(notice(session_id=session))
        self.assertEqual({s["url"] for s in wire.sent}, {"https://api.openai.com/v1/decisions"})

    def test_only_the_newest_reply_is_sent(self):
        for quote in ("From: CFO <cfo@bank.example>\nSent: Friday\nTo: Fern\nSubject: secret plan",
                      "Von: Anna <anna@bank.example>\nGesendet: Freitag, 11. Dezember 2026\nAn: Fern\nBetreff: secret plan",
                      "Am 10.12.2026 um 09:00 schrieb Anna:\nsecret plan",
                      "On Fri, 11 Dec 2026 at 09:00, Anna <anna@bank.example>\nwrote:\nsecret plan"):
            with self.subTest(quote=quote):
                wire = self.use(CLOUD, decision())
                self.engine().evaluate_notice(notice(NEW_WORDING + "\n" + quote))
                sent = json.dumps(wire.sent)
                self.assertIn("23 December", sent)
                for private in ("secret", "bank.example"):
                    self.assertNotIn(private, sent)

    def test_ordinary_sentences_and_the_mails_own_header_are_kept(self):
        for text in ("Am Montag schrieb ich Ihnen: die Zahlung kommt am 23.12.",
                     "Am 10.12. schrieb ich Ihnen:\nwir zahlen am 23.12.",
                     "From Monday we pay. I sent: the form to you.",
                     "We ship from: Berlin, sent: Friday, and pay on 23 December.",
                     "Subject: INV-204\nFrom: Fern\nSent: Friday\nTo: Mia\n\nWe will pay on 23 December.",
                     "Inbox\nFern\nFrom: Fern\nSubject: INV-204\nDate: Friday\nTo: Mia\nWe will pay on 23 December."):
            self.assertEqual(latest_reply(text), text)

    # ------------------------------------------------------------ reading ahead
    def test_read_ahead_answers_the_notice_with_one_call(self):
        wire = self.use(CLOUD, decision())
        app = PipApp()
        wire.sent.clear()
        status, ahead = app.handle("POST", "/api/v1/prepare", notice(idle_ms=600))
        self.assertEqual((status, ahead["decision_cache"]), (200, "stored"))
        offer = app.handle("POST", "/api/v1/notice", notice())[1]
        self.assertEqual((offer["pill_text"][:5], offer["model_read"]), ("Maybe", True))
        self.assertEqual(len(wire.sent), 1)

    def test_the_notice_traces_the_call_made_ahead_once(self):
        self.use(CLOUD, decision())
        engine = self.engine()
        engine.prepare(notice())
        for calls in (1, 1):  # a later notice reuses the answer, but no second call was made
            engine.evaluate_notice(notice())
            spans = [s for s in engine.telemetry.local_spans if s["name"] == "model_call"]
            self.assertEqual(len(spans), calls)
        self.assertIs(spans[0]["metadata"]["read_ahead"], True)
        self.assertEqual(spans[0]["metadata"]["tokens_in"], 300)
        self.assertNotIn("started_ms", spans[0]["metadata"])

    def test_a_notice_waits_for_the_read_ahead_in_flight(self):
        wire = self.use(CLOUD, decision(), delay=0.2)
        engine = self.engine()
        ahead = threading.Thread(target=engine.prepare, args=(notice(),))
        ahead.start()
        time.sleep(0.05)
        self.assertEqual(engine.evaluate_notice(notice())["decision"], "offer")
        ahead.join()
        self.assertEqual(len(wire.sent), 1)

    # ------------------------------------------------------------ code stays in charge
    def test_a_model_alone_must_be_surer(self):
        self.use(CLOUD, decision(p=MODEL_ALONE_MIN - .05))
        engine = self.engine()
        self.assertEqual(engine.evaluate_notice(notice())["decision"], "stay_silent")
        self.assertEqual(engine.last_meta["agreement"], "below_alone")

    def test_saving_a_maybe_repeats_the_checks(self):
        ok = dict(changed=False, model_read=True)
        self.assertIsNone(reminder_conflict("INV-204", NEW_WORDING, "2026-12-28", TODAY, **ok))
        for text, due, extra in (
                (NEW_WORDING, "2026-12-28", {"changed": False}),                          # a normal offer needs a rule
                (NEW_WORDING, "2026-12-28", {"changed": True, "model_read": True}),       # the mail changed
                (NEW_WORDING, "2026-12-29", ok),                                           # not the day after
                (NEW_WORDING + " Or on 29 December.", "2026-12-28", ok)):                  # two days named
            with self.subTest(due=due, extra=extra), self.assertRaises(ValueError):
                reminder_conflict("INV-204", text, due, TODAY, **extra)

    def test_a_day_that_only_limits_is_not_taken_as_the_new_day(self):
        for note in ("not before Thursday", "he's on holiday until Friday", "don't do it on Monday"):
            self.assertTrue(BOUNDARY_RE.search(note), note)
        for note in ("make it Wednesday", "Friday please", "push it by two days"):
            self.assertFalse(BOUNDARY_RE.search(note), note)

    @staticmethod
    def table():
        return {"said": "skip Birch", "today": "2026-12-12", "headers": ["Invoice", "Supplier"],
                "rows": [{"id": "INV-1", "values": ["INV-1", "Alder"]}, {"id": "INV-2", "values": ["INV-2", "Birch"]}]}

    @staticmethod
    def target():
        return {"step": {"app": "Desk", "window": "Invoice", "action": "click", "role": "AXButton", "label": "Save"},
                "controls": [{"id": "e1", "role": "AXButton", "name": "Save changes"}]}

    def test_table_answers_can_only_narrow_or_set_a_later_day(self):
        rows, headers = self.table()["rows"], ["Invoice", "Supplier"]
        good = {"understood": True, "keep": ["INV-1"], "date": "2026-12-20"}
        self.assertEqual(assist.checked_change(good, rows, headers, TODAY), good)
        for bad in ({"keep": []}, {"keep": ["INV-9"]}, {"date": "2026-12-12"}, {"date": "2031-01-01"},
                    {"date": "soon"}, {"understood": False}, {"keep": ["INV-1", "INV-2"], "date": None}):
            self.assertFalse(assist.checked_change({**good, **bad}, rows, headers, TODAY)["understood"], bad)

    def test_malformed_questions_are_refused_before_any_call(self):
        wire = self.use(CLOUD, AssertionError("network"))
        app = PipApp()
        wire.sent.clear()
        two = self.table()["rows"][:1] * 2
        for path, body in (("table", {**self.table(), "rows": two}), ("table", {**self.table(), "said": "x" * 281}),
                           ("table", {**self.table(), "today": "now"}), ("target", {**self.target(), "controls": []})):
            self.assertEqual(app.handle("POST", "/api/v1/assist/" + path, body)[0], 400)
        self.assertEqual(wire.sent, [])


class RenamedControl(test_teach_replay.Replay):
    """A recorded button got a new label. The model may name one listed control; the person still confirms it."""

    def rename(self, to="Save changes"):
        desc = self.prepare([self.step("type", "Amount"), self.step("click", "Save")])
        self.driver._layout = [(i, r, to if n == "Save" else n, b) for i, r, n, b in self.driver._layout]
        self.asked = []
        return desc

    def replay(self, desc, pick, approve=lambda: True):
        def find(step, controls):
            self.asked.append((step, controls))
            return pick(controls)

        def confirm(title, detail):
            self.prompts.append((title, detail))
            return approve()
        return test_teach_replay.run(self.root, self.apps, desc, {desc["inputs"][0]["id"]: "35"}, confirm,
                                     lambda **e: None, lambda: False, driver_factory=lambda **kw: self.driver,
                                     wait=lambda *a: None, find=find)

    @staticmethod
    def named(name):
        return lambda controls: next(c["id"] for c in controls if c["name"] == name)

    def test_finds_the_renamed_button_and_says_so(self):
        result = self.replay(self.rename(), self.named("Save changes"))
        self.assertIn("1 renamed control found", result["summary"])
        self.assertIn("Click Save changes (recorded as Save)", self.prompts[-1][0])
        names = [c["name"] for c in self.asked[0][1]]
        self.assertNotIn("Send to customer", names)  # never offered to the model
        self.assertNotIn("35", json.dumps(self.asked))  # no field values

    def test_nothing_is_clicked_without_a_clear_choice_and_a_yes(self):
        for pick, approve in ((lambda c: None, lambda: True), (lambda c: "invented", lambda: True),
                              (self.named("Save changes"), lambda: len(self.prompts) < 2)):
            self.driver = test_teach_replay.LiveMock()
            self.driver.app_name = "Custom Desk"
            self.prompts = []
            with self.assertRaises(ValueError):
                self.replay(self.rename(), pick, approve)
            self.assertFalse(self.driver.saved)

    def test_a_risky_new_label_is_never_a_candidate(self):
        with self.assertRaises(ValueError):
            self.replay(self.rename("Delete invoice"), lambda controls: "e4")
        self.assertNotIn("Delete invoice", json.dumps(self.asked))
        self.assertFalse(self.driver.saved)

    def test_no_button_that_commits_something_is_a_candidate(self):
        for label in ("Release payment", "Approve claim", "Reject", "Confirm", "Wire funds", "Issue refund", "Authorise",
                      "Accept", "Cancel policy", "Close case", "Archive", "OK", "Freigeben", "Genehmigen", "Ablehnen",
                      "Auszahlen", "Besta\u0308tigen", "Stornieren", "U\u0308berweisung ausfu\u0308hren", "Schließen"):
            self.assertTrue(commits(label), label)
        for label in ("Save changes", "Save draft", "Speichern", "Next", "Open details", "Update record"):
            self.assertFalse(commits(label), label)

    def test_the_gate_for_recorded_steps_is_unchanged(self):
        gate = SafetyGate()
        self.assertEqual(gate.risky_label("Send now"), "send")
        self.assertIsNone(gate.risky_label("Approve"))


class UnknownWordingOnTheMac(unittest.TestCase):
    """Mail window -> read-ahead -> pause -> pill -> yes, through the real watcher, API and feed.
    ETC_LIVE_OPENAI=1 with OPENAI_API_KEY runs the same steps against OpenAI (one fictional mail)."""

    TITLE = "Re: Invoice INV-204"
    TEXT = "Hello,\nyou'll get yours for INV-204 on 23 December. Full amount, no instalments.\nFern"

    def setUp(self):
        self.live = os.environ.get("ETC_LIVE_OPENAI") == "1"
        key = os.environ.get("OPENAI_API_KEY", "") if self.live else "test-key"
        self.api = native.ReminderTests()
        self.addCleanup(self.api.doCleanups)
        self.api.setUp()
        env = mock.patch.dict(os.environ, {"OPENAI_API_KEY": key, "OPENAI_BASE_URL": ""})
        env.start()
        self.addCleanup(env.stop)
        self.calls = []
        post = llm.OpenAIDecisionClassifier._post

        def counted(client_self, url, body, headers):
            self.calls.append(body)
            return post(client_self, url, body, headers) if self.live else decision()
        wire = mock.patch.object(llm.OpenAIDecisionClassifier, "_post", counted)
        wire.start()
        self.addCleanup(wire.stop)
        self.api.app.recall.set_llm_mode("cloud")
        self.desk, self.clock = watch.Desk({self.TITLE: self.TEXT}), watch.FakeClock(1_000)
        poster = HttpPoster(self.api.base, token=self.api.key)
        self.board = OfferBoard(cancel=poster.cancel, log=lambda _: None)
        self.watcher, self.logs, _ = watch.make_watcher(self.desk, self.clock, apps=("Mail",), board=self.board,
                                                        poster=poster, cooldown_ms=0, no_screenshots=True)
        self.watcher.prepare = poster.prepare
        self.desk.focus = ("AXWebArea", "")  # reading: no cursor in a text control
        self.board.approve_reminder = reminder_approval(self.api.base, self.api.key, self.watcher.config.session_id)

    def read_mail(self):
        self.desk.show(self.TITLE, app="Mail")
        return watch.drive(self.watcher, self.desk, self.clock, watch.pause_after_typing(2))

    def accept(self):
        offer = self.board.snapshot()["current"]
        return self.board.act("accept", offer["offer_id"], offer["revision"], self.watcher.verify_source)[0]

    def test_asked_while_reading_shown_after_the_pause_and_saved_on_yes(self):
        self.desk.show(self.TITLE, app="Mail")
        watch.drive(self.watcher, self.desk, self.clock, [100, 100, 400, 700, 1000])
        self.assertEqual(len(self.calls), 1, "asked while the person still reads")
        self.assertIsNone(self.board.snapshot()["current"], "and nothing is shown yet")
        self.assertEqual(len(watch.drive(self.watcher, self.desk, self.clock, range(1300, 3400, 300))), 1)
        self.assertEqual(len(self.calls), 1, "the notice reuses that answer")
        proposal = self.board.snapshot()["current"]["state"]["proposal"]
        self.assertEqual((proposal["kind"], proposal["model_read"]), ("question", True))
        self.assertEqual(proposal["ghost_fields"][0]["value"], "2026-12-28")
        self.assertEqual(self.accept(), 200)

    def test_a_changed_mail_cannot_be_saved_with_the_old_answer(self):
        self.read_mail()
        self.desk.text = self.TEXT.replace("23", "30")
        self.assertEqual(self.accept(), 409)

    def test_a_draft_is_not_read_ahead(self):
        for focus, key_idle in ((("AXTextArea", "Message"), 60_000), (("AXTextField", "Subject"), 60_000),
                                (("AXWebArea", ""), 100)):  # Mail's message body: a key was pressed in this window
            with self.subTest(focus=focus):
                self.desk.focus, self.desk.key_idle = focus, key_idle
                self.desk.show("Other", app="Safari")
                watch.drive(self.watcher, self.desk, self.clock, [100])
                self.desk.show(self.TITLE, app="Mail")
                watch.drive(self.watcher, self.desk, self.clock, [100, 100, 400, 700, 1000])
                self.assertEqual(self.calls, [])

    def test_no_read_ahead_unless_switched_on(self):
        self.watcher.prepare = None
        self.desk.show(self.TITLE, app="Mail")
        watch.drive(self.watcher, self.desk, self.clock, [100, 100, 400, 700, 1000])
        self.assertEqual(self.calls, [])


for _name in [n for n in dir(test_teach_replay.Replay) if n.startswith("test_")]:
    setattr(RenamedControl, _name, None)  # only the setup is shared; those tests run in their own module


if __name__ == "__main__":
    unittest.main()
