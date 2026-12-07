# Native macOS companion handoff — current2026-10-28

Build and finish a native macOS client for the existing Versal Chat service.
Reuse an existing Mac client if the workspace contains one; otherwise create a
dedicated Mac app project in the current Mac workspace, following its AGENTS.md.
The TE0950 repository is the backend/API reference. The home Windows PC hosts
that service and stays on; the Mac connects over private Tailscale HTTPS.

## Authoritative references

Repository: `https://github.com/iclibera/te0950`, branch `agent/cr00240-hdmi`.
Fetch the current branch, then read:

- `xsdb/chatbot/protocol/API.md` and `fixtures.json`.
- `xsdb/chatbot/windows/src/main.jsx`, `style.css` and
  `windows/electron/connection.cjs` for the existing UX and connection rules.
- `xsdb/chatbot/relay/server.py` for precise implemented responses.
- `build/chatbot_wifi/remote_current.json` and
  `build/chatbot_wifi/WINDOWS_DELIVERY_20261028_v2.md` for current status.
- `build/chatbot_wifi/hardware/windows_native_rowcache_20261028_v2/native-window.png`
  for the real Windows interface reference.

Use project-relative paths in a Mac checkout; Windows D: paths in historical
receipts do not exist on the Mac. The URL/client key are intentionally absent
from Git. The user copies them from the home Windows app's Settings into the
Mac app's local connection screen. Never request secrets in chat.

## Current system

DA16600 Wi-Fi and private HTTPS work. A real HTTPS request reached the Versal
Arm chat model and two independent HTTPS clients read identical completed
history. The packaged Windows connection verifier also passes real TLS.
A physically away Mac/Windows acceptance test has not yet run.

Chat generation is SmolLM2-135M-Instruct Q8_0 on Versal Arm CPU. YOLOv8m uses
the existing NPU and its health guard admits chat only with fresh >=10Hz
inference and healthy temperature/transport. The Mac is a UI/network client.
The tiny model can be slow or factually wrong and cannot see the camera.
Preserve the working Windows service, model, FPGA image, GT and Artix/fan.

## App requirements

Use native SwiftUI, macOS conventions, appropriate available macOS skills and
URLSession. Provide a runnable .app and reproducible build/test packaging.

Use three panes: Conversations/New chat on the left, streaming messages and
composer centrally, and live device/model/YOLO/temperature/carrier on the right.
Keep the neutral/charcoal/teal identity while using native Mac window controls,
menus, keyboard shortcuts, accessibility and resizable layouts. Missing metrics
show an em dash; disconnected/stale values cannot appear live.

Settings accepts an HTTPS root URL and the client Bearer key. Store the key in
Keychain and nonsecret preferences separately. Validate the connection before
replacing a working saved configuration. Never log/export keys, weaken TLS/ATS,
put credentials in URLs, or copy home Wi-Fi/device-control forms into this app.
Both machines connect Tailscale to the same private network. No USB/JTAG or
Vivado is needed on the Mac.

Implement the API contract fully:

- Snapshot state/event_cursor, fetch/paginate messages, and stream authenticated
  SSE using URLSession. Handle arbitrary UTF-8/SSE chunk boundaries, comments,
  reconnect/backoff, cancellation and app sleep/wake.
- Apply ordered event cursors exactly once. Merge messages by ID/highest
  revision and order by sequence. Content updates are cumulative replacement
  strings, not token fragments to append. Timestamps can collide.
- Persist a per-installation client_id and pending logical request IDs/bodies.
  Retry ambiguous sends with the same ID/body. Never resend drafts or duplicate
  generation on reconnect/relaunch.
- Support new conversations, live replies, pagination, clear errors and
  acknowledged cancellation. Preserve partial text for interrupted replies.
- Shared view defaults on and follows/publishes the selected conversation using
  if_revision. On409 use the returned/current view. Drafts, focus, scrolling and
  window layout stay local. Both apps share chats/selection through this API.
- Treat last_seen older than15s, stale YOLO windows, missing telemetry and lost
  connections truthfully. Honour nulls, future fields and both transport labels.
  Distinguish server unreachable, invalid key, board offline, waiting/queued,
  generating, cancelled, interrupted and failed.
- Keep networking off the UI thread and model text as inert plain text. Closing
  the client must not stop the home service, reset the board or cancel a reply
  unless the user explicitly requested cancellation.

## Verification and delivery

Complete implementation/build/tests rather than stopping at a plan or mock.
Use fixtures for decoder/state/SSE/idempotency/view-conflict tests, clearly
labelled synthetic. Run the real native app and inspect its rendered UI.

Then use the supplied endpoint/key through local app Settings and demonstrate
real HTTPS connection, send/stream/complete, cancel acknowledgement, reconnect
while streaming, relaunch/history recovery and simultaneous Windows/Mac shared
history/selection with independent local drafts. Record actual telemetry and
verify observed YOLO remains >=10 updates/s during real chat. Determine whether
the Mac is on a different physical network; report that scope explicitly.

If login, credentials or hardware availability block live tests, finish all
independent app work, provide a concrete setup action, and mark those tests
NOT RUN. Never report fixture text or recorded metrics as a live board result.

Deliver source, tests, build/run instructions, a launchable .app, screenshots,
measured verification results and remaining limitations. Use signing credentials
only if available; accurately label ad-hoc/developer-signed/notarized status.
The Windows API stays unchanged unless a demonstrated incompatibility requires
coordination through the user. Raspberry Pi hosting and FPGA changes are out of
scope. Do not message other Codex chats without direct human authorization.
