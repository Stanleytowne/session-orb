<p align="center">
  <img src="docs/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">SessionOrb</h1>

<p align="center">
  <strong>Track Codex, Antigravity and DeepSeek Harness in one floating orb on macOS.</strong><br>
  See who needs your input. Hover over a session to follow the agent’s latest steps.
</p>

<p align="center">
  <strong><a href="https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg">Download for macOS (.dmg)</a></strong> ·
  <a href="#quick-start">Installation</a> ·
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="#clients-and-permissions">Clients and permissions</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="docs/preview-dark-en.png">
    <source media="(prefers-reduced-motion: reduce)" srcset="docs/preview-light-en.png">
    <img src="docs/demo-en.gif" width="868" alt="Hovering over the orb opens the session list. One agent needs approval to publish a beta. Another is editing SearchIndex.swift and running tests.">
  </picture>
  <br>
  <sub>12-second demo with fictional sessions · <a href="docs/preview-light-en.png">Light screenshot</a> · <a href="docs/preview-dark-en.png">Dark screenshot</a></sub>
</p>

## Reading the orb

The **orange 1** in the demo means one agent is waiting for your approval to publish a beta. Two other tasks are running. The orb counts only sessions in the highest-priority state. Hover to see the full breakdown.

| <img src="docs/states/waiting.png" width="68" alt="Amber 1"> | <img src="docs/states/running.png" width="68" alt="Blue 2"> | <img src="docs/states/unread.png" width="68" alt="Green 3"> | <img src="docs/states/error.png" width="68" alt="Red exclamation mark"> | <img src="docs/states/done.png" width="68" alt="Teal checkmark"> | <img src="docs/states/idle.png" width="68" alt="Gray ring"> |
| :---: | :---: | :---: | :---: | :---: | :---: |
| Waiting | Running | Unread | Error | Done | Idle |

1. **Hover over the orb** to see recent sessions across clients. Side chats appear under their parent. Filter by client or choose **Active** for active work.
2. **Rest the pointer on a row** for about 0.36 seconds. Up to five recent actions appear beside the list, newest at the bottom. The preview updates while you hover, without switching windows or marking the session as read.
3. **Click a session** to return to its app. Click the orb or the pin to keep the list open, or drag the orb to a different spot on your screen.

Right-click a row to choose **Mark as Read** or **Hide Session**. Hidden sessions are excluded from counts. Use **… → Show Hidden Sessions** to find them again.

## Quick start

**macOS 14 or later · Apple silicon and Intel · No build tools required**

1. [Download SessionOrb.dmg](https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg) and open the disk image.
2. Drag **SessionOrb** to **Applications**. Quit the old version first if you’re updating.
3. Open **SessionOrb** from Applications. Hover over the orb near the right edge of your desktop. If you lose it, choose **Reset Orb Position** from the menu bar.

**First launch** · This build is ad-hoc signed and has not been notarized by Apple. If macOS can’t verify the developer, check the [release notes](https://github.com/Stanleytowne/session-orb/releases/latest) and [SHA-256 checksum](https://github.com/Stanleytowne/session-orb/releases/latest/download/SessionOrb.dmg.sha256). Only if you trust the download, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for **System Settings → Privacy & Security → Open Anyway**.

**Language** · Open **… → Language** in the session list or **SessionOrb → Language** in the menu bar. Choose **System Default**, **English** or **简体中文**. Changes take effect immediately and persist across launches. Titles, filenames and agent replies stay in their original language.

<details>
<summary>Build from source</summary>

Install Swift 5.9+ using Xcode or the Command Line Tools. SessionOrb uses SwiftUI, AppKit and system SQLite with no Swift package dependencies.

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
./scripts/build_app.sh
open dist/SessionOrb.app
```

</details>

## Clients and permissions

**Accessibility is optional.** On first launch, choose **Request Access** to enable direct navigation in Antigravity and DSH, or **Set Up Later** to start with local sessions, activity previews and Codex links.

<details>
<summary>See the setup window and permission steps</summary>

<p align="center">
  <img src="docs/setup-en.png" width="414" alt="SessionOrb setup in English showing what Accessibility enables and the options to request access or set up later.">
</p>

1. Choose **Request Access**. In **System Settings → Privacy & Security → Accessibility**, turn on **SessionOrb**. The setup window checks the permission automatically.
2. To revisit this window, choose **Set Up Accessibility…** in the menu bar or the `…` menu. You can also reopen the running app from Applications.
3. Turn off **Use Accessibility** to stop sidebar scans and direct navigation in Antigravity and DSH. SessionOrb remembers this choice.

</details>

| Client | What SessionOrb reads | When you click a session |
| --- | --- | --- |
| **Codex** | Local and remote session metadata, JSONL activity and desktop events | Opens a `codex://threads/…` link with the remote host ID when applicable. |
| **Antigravity** | Local session summaries, side chat annotations, transcripts and optional hook events | With Accessibility, tries to locate the conversation or side chat. Otherwise opens the app. |
| **DeepSeek Harness (DSH)** | Local JSON projections and, when `zstd` is available, compressed v4 logs | With Accessibility, tries to select the sidebar entry. Otherwise opens the app. |

With Accessibility enabled, SessionOrb checks Antigravity’s visible **Pinned** and **Projects** lists for remote sessions missing from the local database. It uses the conversation link to distinguish sessions with the same title.

When the sidebar is collapsed, SessionOrb can still check the current remote conversation and a visible Side Chat separately using their input controls. To keep tracking a remote task while viewing another conversation, keep its row visible in the sidebar. SessionOrb never connects to the remote host for these checks.

### Reopen a closed Side Chat

Choose **Antigravity** in the orb and click the indented chat under its parent. This filter includes older saved Side Questions that no longer appear in **Recent**.

SessionOrb finds the parent in the sidebar or through **Search Conversations**. It checks open tabs and Overview, expands the side panel if needed and can recover a closed tab from **+ → Side Questions**. It verifies that the chat is visible and checks the conversation IDs when available before marking the row as read. If titles conflict or the UI has changed, use [Antigravity’s Side Questions list](https://antigravity.google/docs/commands/btw/) to choose the original chat.

## Activity and privacy

The preview can show file reads, edits, searches, test runs, requests for input and excerpts from visible agent replies. It checks for changes about every 2.5 seconds while open. If detailed logs are unavailable, it shows a DSH summary or the status events available on this Mac. Remote sessions may have no local steps.

SessionOrb reads activity on demand and keeps the preview in memory. It excludes user input events, internal reasoning, raw commands and terminal output. It does not send sessions to an external model.

**Sharing your screen?** Turn off **Preview Activity on Hover** in the `…` menu to hide previews. Session titles are still visible in the list. To hide the list as well, choose **Hide Orb** from the menu bar.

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

<details>
<summary>Optional Claude Code session reporter</summary>

Start the reporter with `python3 -I hooks/claude_sessions.py`. Stop it with Ctrl+C. The same rule applies to every current and future session.

Only explicit questions, permission prompts, sandbox requests and worker requests trigger the approval badge. A generic open dialog, a background wait or a missing or unrecognized reason sends one idle event to clear a stale badge without marking the task complete. A running task stays running. If Claude Code adds a new interactive wait reason, add it to `HUMAN_WAITS`. Use `--list` to inspect local wait reasons.

The script checks live `claude` processes and `~/.claude/sessions/*.json` every two seconds. It sends only a session ID, a short ID-based label and status to the local event service. Rows appear as **Agent**. This requires a Claude Code version that writes these registry files. Run the reporter tests with `python3 -B -m unittest discover -s hooks`.

Click a Claude row to focus its iTerm2 pane. SessionOrb verifies the UUID, foreground process, UTC start stamp and terminal device against a unique local pane using iTerm2’s bundled `it2` CLI. This requires iTerm2 in /Applications with its API available and a registry entry containing `procStart`. If the pane is missing, ambiguous, remote or managed by tmux, the jump stops. Other custom reporters retain their usual Terminal behavior.

</details>

## Development

Run `swift test` for the fixture suite. See the [contributing guide](CONTRIBUTING.md) for optional local checks and adapter development.

[MIT License](LICENSE)
