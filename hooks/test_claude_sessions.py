import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch
from uuid import UUID, uuid4

import claude_sessions as reporter


FIRST = UUID(int=1)
SECOND = UUID(int=2)
DIALOG = {"status": "waiting", "waitingFor": "dialog open"}


class ClaudeSessionTests(unittest.TestCase):
    def test_only_explicit_human_requests_trigger_approval(self):
        for reason in ("permission prompt", "input needed", "sandbox request", "worker request",
                       "  Permission   Prompt "):
            with self.subTest(reason=reason):
                row = {"status": "waiting", "waitingFor": reason}
                self.assertEqual(reporter.status_for(row), "waiting_approval")

    def test_passive_and_unspecified_waits_do_not_trigger_approval(self):
        for reason in ("dialog open", "server listening", "waiting for process", "", None, 42):
            with self.subTest(reason=reason):
                row = {"status": "waiting", "waitingFor": reason}
                self.assertEqual(reporter.status_for(row), "idle")
        self.assertEqual(reporter.status_for({"status": "waiting"}), "idle")

    @patch.object(reporter, "post", return_value=True)
    def test_passive_waits_clear_once_across_sessions_and_new_ids(self, post):
        sent = {}
        new_id = uuid4()
        for t in (0, 2, 601):
            rows = [(FIRST, DIALOG), (SECOND, DIALOG)]
            if t > 0:
                rows.append((new_id, DIALOG))
            reporter.poll(rows, sent, t)
        self.assertCountEqual(post.call_args_list, [
            call(FIRST, "idle"), call(SECOND, "idle"), call(new_id, "idle")
        ])

    @patch.object(reporter, "post", return_value=True)
    def test_same_title_can_wait_for_input_while_a_service_is_running(self, post):
        sent = {}
        rows = [(FIRST, dict(DIALOG, name="local server")),
                (SECOND, dict(DIALOG, name="local server", waitingFor="input needed"))]
        for t in (0, 2, 601):
            reporter.poll(rows, sent, t)
        self.assertEqual(post.call_args_list.count(call(FIRST, "idle")), 1)
        self.assertEqual(post.call_args_list.count(call(SECOND, "waiting_approval")), 2)
        self.assertEqual(post.call_count, 3)

    @patch.object(reporter, "post", return_value=True)
    def test_dialog_clears_active_without_completion_and_can_prompt_again(self, post):
        sent = {}
        rows = [{"status": "busy"}, DIALOG, DIALOG,
                {"status": "waiting", "waitingFor": "permission prompt"}, {"status": "error"}]
        for t, row in enumerate(rows):
            reporter.poll([(FIRST, row)], sent, t)
        self.assertEqual(post.call_args_list, [
            call(FIRST, "running"), call(FIRST, "idle"),
            call(FIRST, "waiting_approval"), call(FIRST, "error"),
        ])

    @patch.object(reporter, "post", return_value=True)
    def test_ordinary_idle_does_not_create_an_event(self, post):
        reporter.poll([(FIRST, {"status": "idle"})], {}, 0)
        post.assert_not_called()

    @patch.object(reporter, "post", side_effect=[True, False, True])
    def test_failed_clear_retries_and_stops_after_exit(self, post):
        sent = {}
        reporter.poll([(FIRST, dict(DIALOG, waitingFor="permission prompt"))], sent, 0)
        for t in (1, 2, 3):
            reporter.poll([], sent, t)
        self.assertEqual(post.call_args_list, [
            call(FIRST, "waiting_approval"), call(FIRST, "idle"), call(FIRST, "idle")
        ])
        self.assertFalse(sent)

    @patch.object(reporter.http.client, "HTTPConnection")
    @patch.object(reporter.subprocess, "run")
    def test_registry_to_loopback_only_sends_status_metadata(self, ps, connection):
        stamp = "Mon Jan  1 00:00:00 2024"
        ps.return_value.stdout = (
            f"10 10 10 {stamp} claude\n11 11 11 {stamp} unrelated\n12 12 12 {stamp} claude\n"
            f"13 13 13 {stamp} claude\n14 14 15 {stamp} claude\n"
        )
        connection.return_value.getresponse.return_value.status = 200
        with TemporaryDirectory() as directory:
            root = Path(directory)
            for pid in (10, 11, 13, 14):
                row = dict(DIALOG, waitingFor="input needed", pid=pid, sessionId=str(UUID(int=pid)), name="private title")
                row["procStart"] = "older process" if pid == 13 else stamp
                (root / f"{pid}.json").write_text(json.dumps(row))
            (root / "12.json").write_text("{")
            reporter.poll(reporter.sessions(root), {}, 0)
        connection.assert_called_once_with("127.0.0.1", 47821, timeout=0.4)
        method, path, body, _ = connection.return_value.request.call_args.args
        self.assertEqual((method, path), ("POST", "/v1/event"))
        self.assertEqual(json.loads(body), {
            "source": "claude", "sessionId": f"claude-{UUID(int=10)}",
            "title": "Claude · 00000000", "status": "waiting_approval",
        })
