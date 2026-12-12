"""Replay fictional messages through the watcher and API. No Mail, EventKit or desktop access."""
import plistlib
import sys
import unittest
from email import policy
from email.parser import BytesParser
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE.parent))
from backend.tests import test_native_reminders as native
from backend.tests.test_watch import Desk, FakeClock, drive, make_watcher, pause_after_typing
from backend.watch.core import HttpPoster
from backend.watch.offers import FeedServer, OfferBoard, reminder_approval


class BundleMetadata(unittest.TestCase):
    def test_display_name_and_stable_runtime(self):
        info = plistlib.loads((HERE / "Resources/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleDisplayName"], "Etc.")
        self.assertEqual(info["CFBundleName"], "Etc.")
        self.assertEqual(info["CFBundleExecutable"], "Pip")
        self.assertEqual(info["CFBundleIdentifier"], "dev.pip.native")
        for key in ("NSMicrophoneUsageDescription", "NSSpeechRecognitionUsageDescription"):
            self.assertTrue(info[key].strip(), key)
        build = (HERE / "build.sh").read_text(encoding="utf-8")
        self.assertIn("dist/Etc.app", build)
        self.assertIn("Resources/Info.plist", build)


class MailReplay(unittest.TestCase):
    def setUp(self):
        # Reuse the backend's isolated SQLite diary, mock-mode API and temporary launch token.
        self.api = native.ReminderTests()
        self.addCleanup(self.api.doCleanups)
        self.api.setUp()
        self.messages = {}
        for file in sorted((HERE / "fixtures").glob("*.eml")):
            msg = BytesParser(policy=policy.default).parsebytes(file.read_bytes())
            self.assertFalse(msg.defects)
            self.assertTrue(msg["From"].addresses[0].domain == "example.invalid")
            self.messages[str(msg["Subject"])] = msg.get_content().strip()
        self.assertEqual(len(self.messages), 6)
        self.desk = Desk(self.messages)
        self.clock = FakeClock(1_000)
        poster = HttpPoster(self.api.base, token=self.api.key)
        self.board = OfferBoard(cancel=poster.cancel, log=lambda _: None)
        self.watcher, _, _ = make_watcher(
            self.desk, self.clock, apps=("Mail",), board=self.board,
            poster=poster, cooldown_ms=0, no_screenshots=True)
        self.board.approve_reminder = reminder_approval(
            self.api.base, self.api.key, self.watcher.config.session_id)

    def open_message(self, case):
        title = f"Re: Invoice {case}"
        self.desk.show(title, app="Mail")
        drive(self.watcher, self.desk, self.clock, [100, 100, 100])
        self.assertIsNone(self.board.snapshot()["current"], "Do not interrupt typing")
        fired = drive(self.watcher, self.desk, self.clock, pause_after_typing(0))
        self.assertEqual(len(fired), 1, "Silent fixtures must actually reach the backend")
        self.assertEqual(fired[0][1]["case_id"], case)
        return self.board.snapshot()["current"]

    def test_no_reminder_for_paid_withdrawn_quoted_mismatched_or_vague_mail(self):
        for case in ("INV-205", "INV-206", "INV-207", "INV-208", "INV-209"):
            with self.subTest(case=case):
                offer = self.open_message(case)
                if offer:  # an unsent draft is distinct from a dated Reminder
                    proposal = offer["state"]["proposal"]
                    self.assertTrue(proposal["requires_send_confirmation"])
                    self.assertEqual([g["field_id"] for g in proposal["ghost_fields"]], ["reminder-draft"])

    def start_feed(self):
        hooks = {}
        if hasattr(self.watcher, "verify_source"):
            hooks = dict(verify=self.watcher.verify_source, on_note=self.watcher.on_feed_note)
        feed = FeedServer(self.board, 0, self.watcher.on_feed_action, log=lambda _: None, **hooks).start()
        self.addCleanup(feed.stop)
        return feed

    def test_correction_needs_a_fresh_approval_on_the_same_message(self):
        if not hasattr(self.watcher, "on_feed_note"):
            self.skipTest("Needs the correction service from #120")
        feed = self.start_feed()
        before = self.open_message("INV-204")
        rev = self.board.revision

        def submit(action, item, **fields):
            request = dict(action=action, offer_id=item["offer_id"], revision=item["revision"], **fields)
            return self.api.post(request, "/v1/act", port=feed.port)

        self.assertEqual(submit("note", before, user_note="Make it Friday")[0], 202)
        revised = self.board.wait(rev + 1, 3)["current"]
        self.assertIsNotNone(revised)
        self.assertEqual(revised["binding"], before["binding"])
        self.assertNotEqual(revised["offer_id"], before["offer_id"])
        self.assertEqual(revised["state"]["proposal"]["ghost_fields"][0]["value"], "2026-12-18")
        self.assert_spoken_reminder(revised)
        self.assertEqual(submit("accept", before)[0], 409)
        self.assertEqual(self.api.diary.verified_reminders(), 0)
        code, result = submit("accept", revised)
        self.assertEqual(code, 200)
        self.assertTrue(result["forwarded"])
        self.assertEqual(result["proposal_id"], revised["state"]["proposal"]["proposal_id"])
        self.assertEqual(submit("accept", revised)[0], 409)
        self.assertEqual(self.api.diary.verified_reminders(), 0, "Approval alone is not a verified receipt")

    def assert_spoken_reminder(self, offer):
        # These fields opt a live Reminder into the native voice path.
        p = offer["state"]["proposal"]
        self.assertGreater(offer["expires_in_s"], 0)
        self.assertEqual((p["workflow_id"], p["action_type"]), ("invoice-follow-up", "schedule_followup"))
        self.assertFalse(p["requires_send_confirmation"])

    def test_one_accept_switch_retry_and_undo(self):
        feed = self.start_feed()
        offer = self.open_message("INV-204")
        self.assertIsNotNone(offer)
        p = offer["state"]["proposal"]
        self.assertEqual((p["kind"], p["decision"], p["case_id"]), ("offer", "offer", "INV-204"))
        self.assert_spoken_reminder(offer)
        self.assertEqual([(g["field_id"], g["value"]) for g in p["ghost_fields"]],
                         [("followup-date", "2026-12-16")])
        binding = dict(offer_id=offer["offer_id"], revision=offer["revision"])
        act = dict(binding, action="accept")
        status, reply = self.api.post(act, "/v1/act", port=feed.port)
        self.assertEqual(status, 200)
        self.assertTrue(reply["ok"] and reply["forwarded"])
        self.assertEqual(reply["mode"], "accepted")
        self.assertEqual((reply["offer_id"], reply["proposal_id"], reply["case_id"]),
                         (offer["offer_id"], p["proposal_id"], p["case_id"]))
        self.assertEqual(self.api.post(act, "/v1/act", port=feed.port)[0], 409)
        self.assertEqual(self.api.diary.verified_reminders(), 0)
        receipt = dict(binding, proposal_id=p["proposal_id"], case_id=p["case_id"],
                       item_id="fictional-item", due_date="2026-12-16", verified=True)
        for _ in range(2):
            self.assertEqual(self.api.post(dict(receipt, kind="finished", elapsed_ms=418)),
                             (200, dict(ok=True, kind="finished", verified_count=1, elapsed_ms=418)))
        self.open_message("INV-205")
        self.assertEqual(self.api.post(dict(receipt, kind="undone")),
                         (200, dict(ok=True, kind="undone", verified_count=0)))


if __name__ == "__main__":
    unittest.main(verbosity=2)
