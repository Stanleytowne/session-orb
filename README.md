<p align="center">
  <img src="docs/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">SessionOrb</h1>

<p align="center">
  <strong>Track Codex, Antigravity and DeepSeek Harness in one floating orb on macOS.</strong><br>
  See who needs your input. Hover over a session to follow the agent’s latest steps.
</p>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#clients-and-permissions">Clients and permissions</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="docs/preview-dark.png">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/preview-light.png">
    <img src="docs/demo-en.gif" width="868" alt="Hovering over the orb opens the session list. One agent needs approval to publish a beta. Another is editing SearchIndex.swift and running tests.">
  </picture>
  <br>
  <sub>12-second demo with fictional sessions · The app UI is in Simplified Chinese · <a href="docs/preview-light.png">Light screenshot</a> · <a href="docs/preview-dark.png">Dark screenshot</a></sub>
</p>

## Reading the orb

The **orange 1** in the demo means one agent is waiting for your approval to publish a beta. Two other tasks are running. The orb counts only sessions in the highest-priority state. Hover to see the full breakdown.

| <img src="docs/states/waiting.png" width="68" alt="Amber 1"> | <img src="docs/states/running.png" width="68" alt="Blue 2"> | <img src="docs/states/unread.png" width="68" alt="Green 3"> | <img src="docs/states/error.png" width="68" alt="Red exclamation mark"> | <img src="docs/states/done.png" width="68" alt="Teal checkmark"> | <img src="docs/states/idle.png" width="68" alt="Gray ring"> |
| :---: | :---: | :---: | :---: | :---: | :---: |
| Needs input | Running | Unread | Error | Done | Idle |

1. **Hover over the orb** to see recent sessions across clients. Side chats appear under their parent. Filter by client or choose **进行中** for active work.
2. **Rest the pointer on a row** for about 0.36 seconds. Up to five recent actions appear beside the list, newest at the bottom. The preview updates while you hover, without switching windows or marking the session as read.
3. **Click a session** to return to its app. Click the orb or the pin to keep the list open, or drag the orb to a different spot on your screen.

Right-click a row to mark it read or hide it. Hidden sessions are excluded from counts. Restore them from the `…` menu.

## Quick start

Requires **macOS 14+** and **Swift 5.9+** from Xcode or the Command Line Tools. SessionOrb uses SwiftUI, AppKit and system SQLite with no Swift package dependencies.

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
open dist/SessionOrb.app
```

The orb appears near the right edge of your desktop. If you lose it, open the SessionOrb menu bar item and choose **重置悬浮球位置** to reset its position. You can move the app to Applications. Quit any running copy before replacing it.

## Clients and permissions

All three clients support local session lists and activity previews **without Accessibility permission**. You can turn off **使用辅助功能** in the `…` menu.

| Client | What SessionOrb reads | When you click a session |
| --- | --- | --- |
| **Codex** | Local and remote session metadata, JSONL activity and desktop events | Opens a `codex://threads/…` link with the remote host ID when applicable. |
| **Antigravity** | Local session summaries, side chat annotations, transcripts and optional hook events | With Accessibility, tries to locate the conversation or side chat. Otherwise opens the app. |
| **DeepSeek Harness (DSH)** | Local JSON projections and, when `zstd` is available, compressed v4 logs | With Accessibility, tries to select the sidebar entry. Otherwise opens the app. |

For Antigravity remote sessions missing from the local database, SessionOrb can check the visible sidebar. Enable **使用辅助功能** and choose **授权辅助功能…** to grant access. Duplicate titles, collapsed projects or client UI changes can limit navigation.

## Activity and privacy

The preview can show file reads, edits, searches, test runs, requests for input and excerpts from visible agent replies. It checks for changes about every 2.5 seconds while open. If detailed logs are unavailable, it shows a DSH summary or the status events available on this Mac. Remote sessions may have no local steps.

SessionOrb reads activity on demand and keeps the preview in memory. It excludes user input events, internal reasoning, raw commands and terminal output. It does not send sessions to an external model.

**Sharing your screen?** Turn off **悬停预览最近活动** in the `…` menu to hide previews. Session titles are still visible in the list. You can hide the orb from the menu bar.

<details>
<summary>Local files, limits and signing</summary>

- **Codex** reads SQLite and JSONL under `~/.codex/` and incremental desktop events under `~/Library/Logs/com.openai.codex/`.
- **Antigravity** uses `conversation_summaries.db`, `annotations/*.pbtxt` and `transcript.jsonl`. Optional sidebar scans are at least ten seconds apart. An empty sidebar after a Space change can retain cached entries for about 90 seconds.
- **DSH** reads `~/.dsh/storages/session_projcache/sessions/`. The optional decoder is looked up at `/opt/homebrew/bin/zstd`, `/usr/local/bin/zstd` or `/usr/bin/zstd`. Missing, corrupt or oversized logs fall back to the projection.
- The recent list usually shows up to eight groups from the last 24 hours. A quiet list can include a few entries up to 72 hours old. Sessions that need attention can exceed the usual cap.
- The build script renders the icon and verifies the bundle signature. It prefers a local Apple Development identity and falls back to ad-hoc signing. Set `SESSION_ORB_SIGN_IDENTITY` or `SESSION_ORB_BUNDLE_ID` to override the defaults.

</details>

<details>
<summary>Optional local events and Antigravity hooks</summary>

The HTTP service listens only on `127.0.0.1:47821`. `GET /health` returns `{"ok":true}`. `POST /v1/event` accepts JSON with `Content-Length`, up to 64 KiB including headers. Events merge by source and session ID and expire after 15 minutes.

```json
{
  "source": "antigravity",
  "sessionId": "demo-42",
  "title": "Review the beta build",
  "status": "waiting_approval",
  "detail": "Waiting for approval"
}
```

Typical sources include `codex`, `antigravity` and `deepseek_harness`. Valid statuses are `waiting_approval`, `running`, `unread`, `done`, `error` and `idle`. The optional `timestamp` is in Unix seconds and defaults to the receive time.

The [Antigravity reporter](hooks/antigravity_hook.sh) needs Bash and Python 3. Update the path in the [example configuration](hooks/hooks.antigravity.example.json) and merge it into the client’s hook settings if you want to enable it. The app does not install hooks automatically.

`GET /debug` returns 404 by default. Use `SESSION_ORB_DEBUG=1` only for local diagnosis. Responses can include titles and session IDs.

</details>

## Development

Run `swift test` for the fixture suite. See the [contributing guide](CONTRIBUTING.md) for optional local checks and adapter development.

[MIT License](LICENSE)
