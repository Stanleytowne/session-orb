#!/usr/bin/env bash
# Lightweight non-blocking hook reporter for Antigravity -> SessionOrb (127.0.0.1:47821)
set -euo pipefail

PAYLOAD="$(cat)"

# Keep prompts out of process arguments, including very large hook inputs.
python3 - 3<<<"$PAYLOAD" <<'PY' >/dev/null 2>&1 &
import http.client, json, os, sys, time

try:
    with os.fdopen(3, encoding="utf-8") as payload:
        data = json.load(payload)
except Exception:
    sys.exit(0)

conv_id = data.get("conversationId") or ""
if not conv_id:
    sys.exit(0)

event = data.get("hookEventName") or ""
tool_call = data.get("toolCall") or {}
tool_name = tool_call.get("name") or ""
cwd = data.get("cwd") or ""
if not cwd and isinstance(data.get("workspacePaths"), list) and data["workspacePaths"]:
    cwd = data["workspacePaths"][0]

title = data.get("conversationTitle") or ""
# Describe the event structurally so the app can localize its own labels.
status = "running"
if event == "PreToolUse" and tool_name == "ask_question":
    status = "waiting_approval"
elif event == "Stop":
    status = "error" if data.get("terminationReason") == "ERROR" else "done"

body = json.dumps({
    "source": "antigravity",
    "sessionId": conv_id,
    "title": title[:80] if title else None,
    "workspace": cwd or None,
    "status": status,
    "hookEvent": event,
    "toolName": tool_name[:80] if event == "PreToolUse" and isinstance(tool_name, str) else None,
    "timestamp": time.time(),
}).encode("utf-8")

client = http.client.HTTPConnection("127.0.0.1", 47821, timeout=0.4)
try:
    client.request("POST", "/v1/event", body=body, headers={"Content-Type": "application/json"})
    client.getresponse().read(1024)
except Exception:
    pass
finally:
    client.close()
PY

# Always return empty valid protojson so Antigravity continues immediately
echo '{}'
