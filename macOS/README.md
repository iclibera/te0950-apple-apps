# Versal Chat for macOS

Native SwiftUI companion for the existing Windows relay and TE0950. Apple Silicon app; macOS 14 minimum declared. Built and launched on this Mac running macOS 27.0.1. Compatibility with macOS 14 and Intel hardware has not been tested.

## Connect locally

1. Keep the home Windows PC, relay and TE0950 running. Connect Tailscale on this Mac to the same private network as the home PC.
2. Open `dist/VersalChat.app`. Open **Versal Chat → Settings** (⌘,).
3. Copy the verified HTTPS root address and **CLIENT** access key from Windows Versal Chat Settings into the Mac Settings fields. Never paste the key into Codex chat. Click **Validate & Save**.
4. Close Settings. Use **New Chat** (⌘N), type a short prompt, and send with **⌘Return**. Return alone inserts a line break.
5. Keep **Shared view** on in both clients to follow the same selection. Use Connection → Reconnect (⇧⌘R) to test replay. Cancel response waits for device acknowledgement; partial cancelled/interrupted replies remain visible.

Credentials are validated against authenticated `/api/v1/state` before replacing the saved connection. The key lives only in macOS Keychain and process memory. HTTPS uses default trust evaluation; redirects are refused. No local inference, Vivado, USB, model downloads or radio configuration is needed.

## Reproduce

Requires Apple Command Line Tools/Xcode with Swift 5.10+ and a macOS SDK, plus Python 3 for disposable relay tests. No third-party packages.

```sh
cd /path/to/VersalChat
./script/test.sh
./script/build_and_run.sh --verify
```

Build without launch: `./script/build_and_run.sh --build-only`. Debug/logging: `--debug`, `--logs`, `--telemetry`. The Codex Run action invokes the same script. The app bundle is generated in `dist/VersalChat.app`. The script selects the installed macOS 26.5 SDK when available: this Mac's 27 SDK lacked the SwiftUI macro plugin. It uses SwiftPM's native build system because the default build system encountered bundle-signing metadata errors. SwiftPM currently warns that this build-system option is deprecated.

Tests start a fresh in-memory copy of the authoritative Python relay bound to a random loopback port, with explicitly synthetic credentials. Fixture telemetry is never loaded by the app. No tests contact the home system. Running `swift test` alone skips the two opt-in relay tests; use the script for all 16 tests.

## Implementation

- `Sources/VersalCore`: API values, revision/cursor replica, bounded UTF-8 SSE parser, authenticated URLSession transport. Both data requests and SSE reject redirects; the production Settings screen accepts HTTPS only.
- `Sources/VersalChat`: native scenes, sidebar/chat/inspector, Settings, Keychain, local state, durable outbox, reconnect and sleep/wake handling.
- Request bodies and logical UUIDs are persisted before network writes and retried unchanged after ambiguous outcomes and relaunch. Drafts never send on reconnect. Pending requests resume automatically; definitive rejection retains the draft. Changing endpoints is blocked while an operation remains unresolved; updating the same endpoint's key is allowed.
- Snapshot cursor establishes the starting point; stream replay ignores applied sequences. Message fetches overlap safely through highest-revision merge. Shared view follows the server's current revision on 409 and never retries a stale selection as a new selection.
- Messages render as plain `Text(verbatim:)`. Missing/offline/stale telemetry displays em dashes. YOLO freshness requires a complete 10-second window, heartbeat age and sample age within 15 seconds. Board admission remains authoritative.
- Local identity, drafts and pending request bodies live in `~/Library/Application Support/VersalChat/local.json` with owner-only permissions. They contain chat text, so treat them as private. Nonsecret address and shared-view preference use UserDefaults. Remote history remains on the Windows service and reloads at connection/relaunch.
- `observations.json` in that same Application Support folder records session SSE counts and fresh YOLO/temperature samples observed while a chat is active, without keys, URLs, message text or IDs. Replayed events can contribute observations; this file alone does not prove a new reply or a different physical network.
- Closing the last window quits only this app. It does not cancel jobs or call a service/board shutdown endpoint.

## Reference provenance

Fetched `iclibera/te0950`, branch `agent/cr00240-hdmi`, commit `08ddd8a17fb8c91fcf1f9b5143638f9387f2f56b` on 28 October 2026. Read root AGENTS.md, Mac handoff, API, fixtures, Windows main.jsx/style.css/connection.cjs, relay/server.py, remote_current.json and WINDOWS_DELIVERY_20261028_v2.md. `Tests/ReferenceRelay.py` is the unmodified server.py from that commit; `Reference/` preserves the API and handoff. The reference checkout stayed unchanged. No Windows, FPGA, GT, model or board configuration writes were performed.

## Distribution

The supplied build is **ad-hoc signed**, with no Developer ID, notarization or hardened-runtime distribution qualification. Its signature verifies locally. Gatekeeper acceptance on another Mac is not claimed. Build locally or use your own Developer ID signing/notarization workflow for distribution. Only the Apple Silicon build was produced here.

See the adjacent delivery verification report for exactly what ran and what is blocked.

## Connection repair and final acceptance

The original connection failure was URLSession -1003: Tailscale DNS was disabled on this Mac. Enabling the existing tailnet DNS configuration restored normal HTTPS. The app distinguishes DNS/TLS/timeouts, HTTP authentication failures and safe JSON schema errors. Redacted connection diagnostics contain no keys, URLs, headers or response values. Keychain operations run off the interface thread; failed Settings validation retains its secure field for retry and never replaces a working saved configuration.

Actual same-network acceptance passed: native send/stream/complete, reconnect during generation, queued/running cancellation with partial text, exact idempotent retries, final terminal-history relaunch, and two-way actual Windows/Mac selection and messages. Different local drafts remained separate; Mac focus/scroll and Windows composer draft/caret stayed local. Final screenshots were saved and disposable drafts cleared. The final binary was exercised without another code change. The user confirmed the same physical network: an away-network test remains NOT RUN. See `live-verification-report.md` alongside the delivery for measured telemetry and detailed limits.
