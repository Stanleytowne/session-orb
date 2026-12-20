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
status = "running"
detail = None

if event == "SessionStart":
    status = "running"
    detail = "新会话启动"
elif event == "PreInvocation":
    status = "running"
    detail = "思考中"
elif event == "PreToolUse":
    if tool_name == "ask_question":
        status = "waiting_approval"
        detail = "等待你的回答"
    else:
        status = "running"
        detail = f"执行 {tool_name}" if tool_name else "执行工具中"
elif event == "PostToolUse":
    status = "running"
    detail = "处理结果中"
elif event == "Stop":
    reason = data.get("terminationReason") or ""
    if reason == "ERROR":
        status = "error"
        detail = "执行出错"
    else:
        status = "done"
        detail = "已完成"

body = json.dumps({
    "source": "antigravity",
    "sessionId": conv_id,
    "title": title[:80] if title else None,
    "workspace": cwd or None,
    "status": status,
    "detail": detail,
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
