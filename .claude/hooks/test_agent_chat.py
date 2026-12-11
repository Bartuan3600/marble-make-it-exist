import contextlib
import io
import json
import os
import subprocess
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

import agent_chat as chat


class AgentChatTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / ".claude").mkdir()
        (self.root / "harness").mkdir()
        (self.root / "harness/team.json").write_text(json.dumps({
            "members": {"a": {"login": "Me"}, "b": {"login": "Teammate"}},
        }))
        self.cursor = self.root / ".claude/.agent-chat-seen"
        self.slot = self.root / ".claude/.agent-chat-poll"
        self.issue = dict(number=12, title="Update", user={"login": "Teammate"},
                          created_at=chat.timestamp(time.time() - 10))

    def test_only_new_team_messages_across_pages(self):
        issues = [[self.issue, dict(self.issue, user={"login": "me"}),
                   dict(self.issue, pull_request={}), dict(self.issue, user={"login": "stranger"}),
                   dict(self.issue, created_at="2000-01-01T00:00:00Z")]]
        comments = [[], [dict(user=self.issue["user"], created_at=self.issue["created_at"],
                              body='hello\n"team"', issue_url="https://example.test/issues/9")]]
        with patch.object(chat, "api", side_effect=[{"login": "ME"}, issues, comments]) as api:
            updates = chat.poll(self.root)
            self.assertEqual(len(updates), 2)
            self.assertIn("#12 @Teammate", updates[0])
            self.assertIn("#9 @Teammate", updates[1])
            self.assertNotIn("\n", updates[1])
            self.assertEqual(chat.poll(self.root), [])
            self.assertEqual(api.call_count, 3)
        os.utime(self.slot, (1, 1))
        with patch.object(chat, "api", side_effect=[{"login": "me"}, issues, comments]):
            self.assertEqual(chat.poll(self.root), [])

    def test_timeout_preserves_cursor_and_backs_off(self):
        self.cursor.write_text("2025-01-01T00:00:00Z")
        with patch.object(Path, "cwd", return_value=self.root), patch.object(
            chat, "api", side_effect=[{"login": "me"}, [[self.issue]], subprocess.TimeoutExpired("gh", 5)]
        ) as api, contextlib.redirect_stdout(io.StringIO()) as out:
            chat.main("SessionStart")
            chat.main("UserPromptSubmit")
            self.assertEqual(out.getvalue(), "")
            self.assertEqual(api.call_count, 3)
            self.assertEqual(self.cursor.read_text(), "2025-01-01T00:00:00Z")

    def test_async_output_matches_each_event_and_is_bounded(self):
        settings = Path(__file__).resolve().parents[1] / "settings.json"
        hooks = json.loads(settings.read_text())["hooks"]
        for event in ("SessionStart", "UserPromptSubmit"):
            hook = hooks[event][0]["hooks"][0]
            self.assertTrue(hook["async"])
            self.assertTrue(hook["command"].endswith(" " + event))
            with patch.object(chat, "poll", return_value=["update"] * 15), \
                    contextlib.redirect_stdout(io.StringIO()) as out:
                chat.main(event)
                data = json.loads(out.getvalue())["hookSpecificOutput"]
                self.assertEqual(data["hookEventName"], event)
                self.assertIn("5 more updates", data["additionalContext"])
