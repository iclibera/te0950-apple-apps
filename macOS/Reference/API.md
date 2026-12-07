# Versal Chat API v1

Status: implemented API v1, updated2026-10-28. Both desktop clients use
this contract. The model runs on the TE0950 Arm CPU; the relay stores and
transports chats. The current home Windows service and real DA16600 Wi-Fi link
are qualified. Private Tailscale HTTPS is enabled and passes an actual home-PC
HTTPS-to-Wi-Fi/Versal reply plus the packaged Windows connection verifier.
An actual client on another physical network remains NOT RUN. The service can
move to a Raspberry Pi5 later; that migration is outside the Mac client task.

Current evidence: `build/chatbot_wifi/remote_current.json`,
`build/chatbot_wifi/hardware/https_chat_20261028_v3/manifest.json` and
`build/chatbot_wifi/WINDOWS_DELIVERY_20261028_v2.md`.

## Connection and authentication

- Remote desktop base URL is the verified HTTPS root shown in the home Windows
  app Settings. Connect Tailscale to the same private network. Do not invent or
  commit that address. http://127.0.0.1:8765 is only the home-PC/local-test URL;
  localhost on a Mac refers to that Mac, not to the home Windows server.
- JSON UTF-8. All API calls except GET /health require Authorization: Bearer TOKEN.
- Separate client and device tokens, generated locally. Never place tokens in
  URLs, browser localStorage, Git, screenshots or logs. Native clients use their
  OS credential store. Desktop clients permit HTTP only for explicit loopback
  development fixtures. Real remote access uses HTTPS with normal certificate
  validation; the Mac client uses the client key, never the device key.
- client_id is a persistent per-installation UUID, not a credential.
- IDs are server-generated UUIDs; client_request_id is a client-generated UUID.
- Errors: {"error":{"code":"...","message":"..."}}. HTTP 400 malformed,
  401 unauthorized, 404 absent, 409 conflict, 413 too large, 503 unavailable.
- Dates are UTC ISO8601 with Z. Counters/revisions are JSON integers.

## Data objects

Conversation: {id,title,created_at,updated_at}.
Message: {id,conversation_id,sequence,revision,role,content,status,job_id,created_at,updated_at}.
sequence is its stable server-assigned ordering integer; revision increases on
every content/status change. Merge by ID and newest revision, then order by
sequence. Timestamps can collide and must not decide which content is newest.
role is user or assistant. status is queued, streaming, completed, failed,
cancelled or interrupted. User messages are completed when committed.
Workspace view: {selected_conversation_id:null|string,revision:integer}.
Device: {id,online,last_seen,model,runtime,boot_id,telemetry,transport}.
The optional transport field is DA16600_WIFI_UART2 or USB_UART_TEST. Show a
clear USB test label for the latter; it does not qualify the Wi-Fi board link.
Older clients can ignore this additional field.
runtime for the real board is ARM_CPU_LOCAL. Missing metrics are null, not zero.
telemetry: {yolo_hz,yolo_window_seconds,yolo_window_complete,yolo_sample_age_ms,camera_fps,
temperature_c,gt_faults,chat_allowed,reason}. online expires after15 seconds
without heartbeat. Chat admission requires a fresh complete10-second YOLO
window >=10Hz, sample age <=15000ms and no thermal/transport fault. A stale sample cannot grant it.

## Desktop endpoints

GET /health -> {service:"versal-chat",api_version:1}.

GET /api/v1/state -> {api_version:1,event_cursor,conversations,view,device}.
This is an atomic snapshot; subscribe after event_cursor to avoid lost changes.

POST /api/v1/conversations
Body: {client_request_id,client_id,title?}.
Response: {conversation,event_cursor}. Default title New conversation.
Same request ID and same body returns the original result. Different body
using that ID returns409. No duplicate conversation on retry.

GET /api/v1/conversations/{id}/messages?before=SEQUENCE&limit=200
Response: {messages,event_cursor,has_more,before}. messages are chronological;
before is an opaque pagination cursor or null. limit1..200, default200.

POST /api/v1/conversations/{id}/messages
Body: {client_request_id,client_id,content}. content1..4096 UTF-8 bytes.
Response: {user_message,assistant_message,job_id,event_cursor}.
The user and queued assistant placeholder commit together. Retrying is
idempotent. This does not claim the board has answered. Jobs execute one at a
time on the device; earlier turns complete before later context is assembled.

PUT /api/v1/view
Body: {client_id,selected_conversation_id,if_revision}.
Response: {view,event_cursor}. Revision conflict409 includes the current view.
Client preference Shared view decides whether it follows/publishes this view.
Selection changes do not alter another client's draft, composer focus or scroll.

POST /api/v1/jobs/{id}/cancel
Body: {client_request_id,client_id}. Response: {job_id,cancel_requested:true}.
Cancellation must eventually be acknowledged by the device or become interrupted
on lease expiry. Do not present cancellation-requested as already stopped.

GET /api/v1/events?after=CURSOR
Server-Sent Events (fetch streaming with Authorization header, not an API key
in EventSource URL). Each event:

```
id: 42
event: change
data: {"seq":42,"type":"message.updated","payload":{...},"created_at":"...Z"}

```

Types: conversation.created, message.created, message.updated, view.updated,
device.updated, job.cancel_requested. Payload is the corresponding full object
(job.cancel_requested carries job_id). Content updates are cumulative complete
strings, not tokens to append blindly. Ignore seq <= last applied seq. Reconnect
with last applied cursor and replay committed events in order. Heartbeat
comments do not advance the cursor. Stream disconnect never implies job failure.
Initial messages fetch may overlap event replay: merge messages by id.

## Device endpoints (separate device token)

POST /api/v1/device/poll
Body: {device_id,boot_id,model,runtime,telemetry,active_job_id?}.
Response: {server_time,job:null|Job,cancel_job_ids:[]}.
Job: {id,attempt_id,conversation_id,messages:[{role,content}],
max_new_tokens:64,context_tokens:512}. Only one active job for the board.
Poll renews a90-second lease. No model execution if chat_allowed is false.
Unknown boot/expired active job becomes interrupted, never silently re-run.
The device must also independently enforce the YOLO/thermal guard.

POST /api/v1/device/jobs/{id}/update
Body: {attempt_id,revision,content,status,error?}.
status streaming/completed/failed/cancelled. revision starts1 and increments;
same revision/same content/status is idempotent. Conflict409 for stale or
different content at same revision. Server persists the full assistant content
and emits message.updated. Device retries unacknowledged updates unchanged.
Terminal results release the device lease. A partial reply remains visible if
generation is interrupted. Model failure does not manufacture an answer.

## Local Wi-Fi provisioning

POST /api/v1/local/wifi, client token AND loopback source required.
Body: {ssid,password}. Never persisted in chat DB, event stream or logs.
Response: {state:"pending"|"connected"|"failed",reason?}.
Available only on the controller PC, after qualified UART hardware is installed.
The working radio is provisioned through the home controller. This route is
not part of the Mac app: the remote HTTPS listener rejects it with403, even
when a valid client or device key is supplied. Do not send Wi-Fi credentials
through a remote desktop connection.

## UI and simultaneous-use contract

- Shared conversation sidebar and message history; stream real device replies.
- Shared view defaults on; clients can opt out. Enabled on both clients, it yields the same selected chat.
- Local unfinished drafts survive navigation; never send automatically on reconnect.
- Show server disconnected, board offline, queued, streaming and errors distinctly.
- Show metric freshness and actual source; never substitute recorded benchmark
  values or mock data into the live Device panel.
- Editing/sending a message does not steal the other client's keyboard focus.
- Plain text rendering; generated model content must not execute HTML or commands.
- Initial interface reference is build/chatbot_wifi/gui_concept.png. Core layout:
  left Conversations, central chat/composer, right Device metrics and connection settings.

## Acceptance

Two independent clients see the same message IDs/content and streamed updates;
simultaneous sends are serialized, duplicate retries are not duplicated, event
reconnect replays correctly, view revisions conflict predictably, server restart
preserves history, unauthorized clients cannot read/write, and stale telemetry
cannot mark the board healthy. Actual macOS-native acceptance remains for Mac
Codex/user; protocol tests here use two independent real clients.

## Private remote ingress and radio integrity

Desktop clients use the client Bearer key over the private Tailscale HTTPS
address. The proxy terminates on loopback port 8766, whose listener rejects
`/api/v1/local/` and `/api/v1/device/` before route dispatch. The home LAN
listener on 8765 retains device-role authentication. Proxy identity headers
do not grant localhost operator rights. The native Mac client implements the
same conversation/event/view API; it does not call device or provisioning routes.

Non-loopback device requests carry these additional headers:

- `X-Versal-Request-Id`: a fresh 32-character lowercase hex ID per logical
  operation, retained across that operation's packet retries.
- `X-Versal-Body-SHA256`: SHA256 of the exact UTF-8 JSON body bytes.
- `X-Versal-Envelope-SHA256`: HMAC-SHA256 with the device key over the bytes
  `POST` + LF + request path + LF + request ID + LF + exact body bytes.

The relay checks integrity before assigning work or applying updates. Repeated
identical poll IDs return the original response; reuse with changed data is
409. Responses include their exact body SHA256 and echo a valid request ID.
The radio checks both before consuming JSON. These checks supplement the
separate role key; desktop apps do not need to construct radio headers.

The radio reuses one TCP session. Up to five attempts may repeat an integrity
failure or an acknowledged malformed-packet rejection with the same operation
identity. An unsequenced AT timeout remains fatal. Retry events are retained
as observed link-quality data. A correction is not a claim of zero raw errors.
The explicitly labelled USB test carrier remains controller-loopback only.
