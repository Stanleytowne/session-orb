"""Optional, read-only Claude Code session reporter for SessionOrb."""

import argparse
import http.client
import json
from pathlib import Path
import subprocess
import time
from uuid import UUID


def sessions(directory):
    # Restrict reads to live Claude processes. Stale registry files can outlive a PID.
    pids = [p.stem for p in directory.glob("*.json") if p.stem.isdecimal()]
    if not pids:
        return
    result = subprocess.run(
        ["/bin/ps", "-p", ",".join(pids), "-o", "pid=,comm="],
        capture_output=True, text=True, errors="replace",
    )
    for line in result.stdout.splitlines():
        fields = line.split(None, 1)
        if len(fields) != 2 or Path(fields[1]).name != "claude":
            continue
        pid = int(fields[0])
        try:
            row = json.loads((directory / f"{pid}.json").read_bytes())
            if isinstance(row, dict) and row.get("pid") == pid:
                yield UUID(str(row.get("sessionId"))), row
        except (OSError, ValueError):
            # The process may have exited or be replacing its registry entry.
            continue


def status_for(row, ignore_dialog):
    status = row.get("status")
    if status == "waiting":
        if ignore_dialog and row.get("waitingFor") == "dialog open":
            return "idle"
        return "waiting_approval"
    if status in ("busy", "working", "running"):
        return "running"
    if status in ("failed", "error"):
        return "error"
    if status in ("completed", "done"):
        return "done"
    return None


def post(session_id, status):
    body = json.dumps({
        "source": "claude",
        "sessionId": f"claude-{session_id}",
        "title": f"Claude · {str(session_id)[:8]}",
        "status": status,
    })
    client = http.client.HTTPConnection("127.0.0.1", 47821, timeout=0.4)
    try:
        client.request("POST", "/v1/event", body, {"Content-Type": "application/json"})
        return client.getresponse().status == 200
    except (OSError, http.client.HTTPException):
        return False
    finally:
        client.close()


ACTIVE = ("running", "waiting_approval")


def poll(rows, ignored, sent, now):
    current = {sid: status_for(row, sid in ignored) for sid, row in rows}
    for sid in current.keys() | sent.keys():
        status = current.get(sid)
        previous, last_sent = sent.get(sid, (None, 0))
        # A muted dialog sends one explicit idle event even after a restart,
        # clearing any old approval badge without creating an unread completion.
        # Ordinary idle or missing rows only need to clear an active transition.
        if status is None:
            if previous not in ACTIVE:
                sent.pop(sid, None)
                continue
            status = "idle"
        # SessionOrb expires events after 15 minutes. Only refresh active work.
        if status == previous and (status not in ACTIVE or now - last_sent < 600):
            continue
        if post(sid, status):
            sent[sid] = status, now


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ignore-dialog", type=UUID, action="append", default=[],
                        help="Suppress only 'dialog open' for this session UUID (repeatable)")
    parser.add_argument("--list", action="store_true", help="List local session IDs and exit")
    args = parser.parse_args()
    directory = Path.home() / ".claude" / "sessions"
    if args.list:
        for sid, row in sessions(directory):
            print(sid, row.get("status"), row.get("waitingFor") or "")
        return
    sent = {}
    while True:
        poll(sessions(directory), args.ignore_dialog, sent, time.monotonic())
        time.sleep(2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
