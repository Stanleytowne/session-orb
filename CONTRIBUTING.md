# Contributing to SessionOrb

Use macOS 14 or later with Swift 5.9+ from Xcode or the Command Line Tools.

## Development

```bash
git clone https://github.com/Stanleytowne/session-orb.git
cd session-orb
swift test
./scripts/build_app.sh
open dist/SessionOrb.app
```

The default suite uses temporary fixtures. It tests committed WAL reads, partial and rotated logs, nested sessions, stale events, preview privacy, layout and a loopback server on an ephemeral port. The DSH decoder test exercises a compressed stream when `zstd` is installed and always checks fallback behavior.

For an optional local smoke test, run the following from a signed-in macOS desktop. It enables read-only checks against installed client data and an offscreen AppKit window lifecycle test. Missing client data can result in skipped tests.

```bash
SESSION_ORB_LIVE_TESTS=1 swift test -c release -Xswiftc -warnings-as-errors
```

Quit any existing instance before testing a different bundle. To enable the local diagnostic endpoint temporarily, run the executable directly.

```bash
SESSION_ORB_DEBUG=1 ./dist/SessionOrb.app/Contents/MacOS/SessionOrb
```

`GET http://127.0.0.1:47821/debug` may include session titles, IDs and a navigation trace. Omit those from issue reports. Restart normally to disable the endpoint.

## Adding a client

1. Define the source in `Models/AgentSession.swift` and a filter in `Services/SessionStore.swift`. Use `SessionSource.sessionID(_:)` to keep file and event identities consistent.
2. Implement `SessionAdapter` in `Services/`. Return metadata and local activity locations from the adapter. Keep transcript parsing for the preview off the polling path.
3. Register the adapter in `SessionStore` and define the click route in `SessionJumpService`. Prefer an officially handled deep link when available. Activation alone should preserve the unread state.
4. For hover support, add a source to `Models/SessionActivity.swift` and allowlisted event parsing to `ActivityParser`. Return a summary or status history when detailed records are unavailable.
5. Add native icon lookup in `UI/AppIconProvider.swift` and tests in `Tests/SessionOrbTests/`. Use fabricated names and paths in fixtures and screenshots.

Keep client data local. Read databases through `SQLiteReader` and avoid changes to client files or preferences. Keep Accessibility optional. Verify behavior with permissions disabled, long titles, nested activity and both system appearances.

## Manual interaction checks

- Hover briefly across several sessions, then stay on one row. Only that row should show a preview.
- Keep a running row under the pointer while the underlying activity changes. The newest step should update without taking keyboard focus.
- Leave the list, change filters, open the menu and hide the orb. No preview should remain.
- Move the orb near either screen edge, pin the list and switch between tall and short filters. The preview should remain clear of the list.
- Check the two menu switches independently. Disabling Accessibility should leave local sessions and local activity available.
