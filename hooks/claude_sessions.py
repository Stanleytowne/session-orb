"""Optional, read-only Claude Code session reporter for SessionOrb."""

import argparse
import http.client
import json
import os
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
        ["/bin/ps", "-p", ",".join(pids), "-o", "pid=,pgid=,tpgid=,lstart=,comm="],
        env=dict(os.environ, TZ="UTC", LC_ALL="C"),
        capture_output=True, text=True, errors="replace",
    )
    for line in result.stdout.splitlines():
        fields = line.split(None, 8)
        if len(fields) != 9 or fields[1] != fields[2] or Path(fields[8]).name != "claude":
            continue
        pid = int(fields[0])
        try:
            row = json.loads((directory / f"{pid}.json").read_bytes())
            if isinstance(row, dict) and row.get("pid") == pid:
                stamp = row.get("procStart")
                if stamp is not None and str(stamp).split() != fields[3:8]:
                    continue
                yield UUID(str(row.get("sessionId"))), row
        except (OSError, ValueError):
            # The process may have exited or be replacing its registry entry.
            continue


# A process waiting for its environment does not need the user's approval.
HUMAN_WAITS = {"permission prompt", "input needed", "sandbox request", "worker request"}


def status_for(row):
    status = row.get("status")
    if status == "waiting":
        reason = row.get("waitingFor")
        if isinstance(reason, str) and " ".join(reason.lower().split()) in HUMAN_WAITS:
            return "waiting_approval"
        return "idle"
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


def poll(rows, sent, now):
    current = {sid: status_for(row) for sid, row in rows}
    for sid in current.keys() | sent.keys():
        status = current.get(sid)
        previous, last_sent = sent.get(sid, (None, 0))
        # A passive wait sends one explicit idle event even after a restart,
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
    parser.add_argument("--list", action="store_true", help="List local session IDs and exit")
    args = parser.parse_args()
    directory = Path.home() / ".claude" / "sessions"
    if args.list:
        for sid, row in sessions(directory):
            print(sid, row.get("status"), row.get("waitingFor") or "")
        return
    sent = {}
    while True:
        poll(sessions(directory), sent, time.monotonic())
        time.sleep(2)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
