import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch
from uuid import UUID

import claude_sessions as reporter


FIRST = UUID(int=1)
SECOND = UUID(int=2)
DIALOG = {"status": "waiting", "waitingFor": "dialog open"}


class ClaudeSessionTests(unittest.TestCase):
    def test_only_selected_generic_dialog_is_muted(self):
        self.assertEqual(reporter.status_for(DIALOG, False), "waiting_approval")
        self.assertEqual(reporter.status_for(DIALOG, True), "idle")
        for reason in ("permission prompt", "input needed", "sandbox request", "worker request", None):
            with self.subTest(reason=reason):
                row = {"status": "waiting", "waitingFor": reason}
                self.assertEqual(reporter.status_for(row, True), "waiting_approval")

    @patch.object(reporter, "post", return_value=True)
    def test_restarting_with_filter_clears_stale_badge_once(self, post):
        sent = {}
        for t in (0, 2, 601):
            reporter.poll([(FIRST, DIALOG), (SECOND, DIALOG)], {FIRST}, sent, t)
        self.assertEqual(post.call_args_list.count(call(FIRST, "idle")), 1)
        self.assertEqual(post.call_args_list.count(call(SECOND, "waiting_approval")), 2)
        self.assertEqual(post.call_count, 3)

    @patch.object(reporter, "post", return_value=True)
    def test_dialog_clears_active_without_completion_and_can_prompt_again(self, post):
        sent = {}
        rows = [{"status": "busy"}, DIALOG, DIALOG,
                {"status": "waiting", "waitingFor": "permission prompt"}, {"status": "error"}]
        for t, row in enumerate(rows):
            reporter.poll([(FIRST, row)], {FIRST}, sent, t)
        self.assertEqual(post.call_args_list, [
            call(FIRST, "running"), call(FIRST, "idle"),
            call(FIRST, "waiting_approval"), call(FIRST, "error"),
        ])

    @patch.object(reporter, "post", return_value=True)
    def test_ordinary_idle_does_not_create_an_event(self, post):
        reporter.poll([(FIRST, {"status": "idle"})], {FIRST}, {}, 0)
        post.assert_not_called()

    @patch.object(reporter, "post", side_effect=[True, False, True])
    def test_failed_clear_retries_and_stops_after_exit(self, post):
        sent = {}
        reporter.poll([(FIRST, DIALOG)], set(), sent, 0)
        for t in (1, 2, 3):
            reporter.poll([], set(), sent, t)
        self.assertEqual(post.call_args_list, [
            call(FIRST, "waiting_approval"), call(FIRST, "idle"), call(FIRST, "idle")
        ])
        self.assertFalse(sent)

    @patch.object(reporter.http.client, "HTTPConnection")
    @patch.object(reporter.subprocess, "run")
    def test_registry_to_loopback_only_sends_status_metadata(self, ps, connection):
        ps.return_value.stdout = "10 claude\n11 unrelated\n12 claude\n"
        connection.return_value.getresponse.return_value.status = 200
        with TemporaryDirectory() as directory:
            root = Path(directory)
            for pid in (10, 11):
                row = dict(DIALOG, pid=pid, sessionId=str(UUID(int=pid)), name="private title")
                (root / f"{pid}.json").write_text(json.dumps(row))
            (root / "12.json").write_text("{")
            reporter.poll(reporter.sessions(root), set(), {}, 0)
        connection.assert_called_once_with("127.0.0.1", 47821, timeout=0.4)
        method, path, body, _ = connection.return_value.request.call_args.args
        self.assertEqual((method, path), ("POST", "/v1/event"))
        self.assertEqual(json.loads(body), {
            "source": "claude", "sessionId": f"claude-{UUID(int=10)}",
            "title": "Claude · 00000000", "status": "waiting_approval",
        })
