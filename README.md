# SessionOrb

**English** · [简体中文](README.zh-CN.md)

A floating macOS indicator for **Codex, Antigravity and DeepSeek Harness (DSH)**. Hover over a session to see what the agent has been doing without leaving your current window.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/preview-dark.png">
  <img src="docs/preview-light.png" width="868" alt="A hovered Codex session shows a timeline of file reads, an edit, a test run and a progress message">
</picture>

The example uses synthetic sessions. [Light appearance](docs/preview-light.png) · [Dark appearance](docs/preview-dark.png)

## Using the orb

- **Hover over the orb** to open the list. Click the orb or pin to keep it open. Drag the orb to move it. The menu bar item can hide, restore or reposition it.
- **Hover over a session or a side chat** for about 360 ms. Up to five recent actions appear in chronological order, with the newest at the bottom. The preview checks for changes about every 2.5 seconds and closes when the pointer leaves. Hovering preserves focus and unread state.
- **Click a row** to open its client. Use the row actions or context menu to mark a session read or hide it. Hidden sessions are excluded from the count and can be restored from the `…` menu.
- **Filter by client or active work.** The recent list normally shows up to eight groups from the last 24 hours. Quiet lists can include a few entries up to 72 hours old. Approval requests, running tasks, unread completions and errors remain eligible beyond the usual cap.

The number on the orb counts the highest-priority category. Amber indicates a request for input, blue indicates running work, and green indicates unread results. A red exclamation point signals an error, a muted green checkmark signals completion, and a gray ring indicates idle.

### Activity preview

The preview is enabled by default. To hide it during a presentation, turn off **悬停预览最近活动** under `…` or in the menu bar. This setting is independent of Accessibility.

| Panel heading | Available information |
| --- | --- |
| 最近活动 · Recent activity | File actions, searches, test runs, confirmation requests and excerpts of visible agent messages. When available, a turn boundary limits the timeline to the latest turn. |
| 会话摘要 · Summary | DSH tasks and available response summaries when the detailed log cannot be decoded. |
| 状态记录 · Status history | Local lifecycle events such as start, waiting and completion. A remote session may have no steps recorded on this Mac. |

The preview reads on demand. It omits user input events, reasoning fields, raw shell commands and terminal output. Session titles, file names and visible replies can still contain project information. The preview cache is in memory. SessionOrb does not save a separate transcript or send session data to a model.

## Clients and permissions

| Client | Local sources | Opening a session |
| --- | --- | --- |
| Codex | Catalog, SQLite and JSONL under `~/.codex/`, plus incremental lifecycle events under `~/Library/Logs/com.openai.codex/`. Supports local and remote sessions and side chats. | macOS opens `codex://threads/<id>` with the registered handler. Remote links include `hostId`. No Accessibility permission is needed. |
| Antigravity | `conversation_summaries.db`, `annotations/*.pbtxt`, `transcript.jsonl` and optional local hooks. An open sidebar may supply extra remote sessions. | With Accessibility, matches the sidebar, a side chat or an empty conversation search field. Otherwise opens the app. |
| DSH | Projection JSON under `~/.dsh/storages/session_projcache/sessions/` and archive metadata. A locally installed `zstd` can decode the v4 session stream on hover. | With Accessibility, tries to select a matching sidebar entry. Otherwise opens the app. |

All three local session readers and the preview work with **使用辅助功能** switched off. With the switch on and macOS permission granted, background interface scanning is restricted to the Antigravity sidebar. Scans are at least ten seconds apart. When a Space change temporarily yields an empty sidebar, existing entries are kept for up to about 90 seconds. Duplicate titles, collapsed projects or client UI changes can affect navigation.

Use **授权辅助功能…** or **System Settings → Privacy & Security → Accessibility** to grant permission when desired. SessionOrb leaves the system setting up to you and does not simulate global keystrokes or use your clipboard.

## Build and run

Requires macOS 14 or later and Swift 5.9+ from Xcode or the Command Line Tools. The app uses SwiftUI, AppKit and system SQLite, with no Swift package dependencies.

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
open dist/SessionOrb.app
```

The script builds the release binary, renders the icon and verifies the bundle signature. It uses a local Apple Development identity when available and falls back to ad-hoc signing. Set `SESSION_ORB_SIGN_IDENTITY` or `SESSION_ORB_BUNDLE_ID` to override those defaults. You can move the bundle to Applications. Quit the running copy before replacing it.

DSH activity decoding checks `/opt/homebrew/bin/zstd`, `/usr/local/bin/zstd` and `/usr/bin/zstd`. When the decoder is unavailable, the log is corrupt or the read limit is exceeded, SessionOrb falls back to the local summary.

## Optional local events

The HTTP service listens on `127.0.0.1:47821` only. `GET /health` returns `{"ok":true}`. `POST /v1/event` accepts length-delimited JSON requests up to 64 KiB including headers. Events merge by source and session ID, including nested sessions, and expire after 15 minutes.

```json
{
  "source": "antigravity",
  "sessionId": "demo-42",
  "title": "Review the release process",
  "status": "waiting_approval",
  "detail": "Waiting for approval"
}
```

Typical sources include `codex`, `antigravity` and `deepseek_harness`. Valid statuses are `waiting_approval`, `running`, `unread`, `done`, `error` and `idle`. The optional `timestamp` is in Unix seconds and defaults to the receive time.

The [Antigravity reporter](hooks/antigravity_hook.sh) needs Bash and Python 3. To use it, update the path in the [example configuration](hooks/hooks.antigravity.example.json) and merge it into the client's hook settings. The app does not install hooks automatically.

`GET /debug` returns 404 by default. Use `SESSION_ORB_DEBUG=1` only for local diagnosis. The response can contain titles and session IDs. See [CONTRIBUTING.md](CONTRIBUTING.md) for test commands and development notes.

## License

[MIT](LICENSE)
