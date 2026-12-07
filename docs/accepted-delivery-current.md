# TE0950 Vision

**Current installation — build 17:** Installed on the physical iPhone with the existing bundle, team and Keychain profile preserved. Automatic selects the qualified public HTTPS video service at `https://te0950-video.tailc96e02.ts.net`, authorized only by authenticated discovery from `https://vision.camtable.co.uk`. The legacy 8443 fallback and explicit Direct H264 option remain. The phone needs no Tailscale login or VPN. No paid relay is enabled; the home Windows PC remains the video relay.

**Physical cellular acceptance — 7 December 2026, 09:20 UTC:** Build 17 passed the 31-minute foreground window from 08:45:27 to 09:16:27 UTC. The user confirmed cellular on, Wi-Fi and Personal Hotspot off, Tailscale disconnected, and video staying visible throughout. Retrieved physical-phone diagnostics show a single video attempt before the test, 13,862 decoded frames by the later cellular checkpoint and a connection-wide maximum decoded gap of 0.338 seconds. All 574 retained cellular samples were live, at 5.60–6.91 received FPS, with detection rate 13.60–13.94 Hz and maximum reported source age 238 ms. The bounded 600-sample file covers only the end of the session; it is not a 31-minute raw trace. This pass combines the human report, cumulative receiver statistics, retained events and independent server checkpoints. It qualifies the public HTTPS JPEG path at 960×540, not direct H264 over cellular. The user also confirmed detection labels during cellular playback.

After the completed cellular window, the user restored home Wi-Fi. The deliberate Settings/background transition at 09:19:01 UTC closed the cellular viewer; the app automatically attempted Wi-Fi video at 09:20:01 and was live with decoded frames at 09:20:21. This transition is outside the cellular acceptance window. Earlier build 17 home-Wi-Fi observations showed the actual camera scene in Mirroring and automatic recovery after a planned source start. Source export is near 8 FPS and camera acquisition near 30 FPS. Prior planned stops and actual failures remain separately recorded.

**Board annotation update:** The guarded 120-second actual-board trial passed all eleven complete NN windows at 13.7 Hz or higher, camera near 30 FPS, native drain/full-log integrity and post-trial idle checks. It produced 908 annotated compositions; Windows inspected an actual encoded camera frame showing a readable PERSON label around the person in view. The public HTTPS stream decoded 389 frames over 60 seconds with a maximum gap of 176 ms. This is representative source-overlay evidence, not a recognition-accuracy benchmark or a post-update phone test. One of 945 transmit attempts returned failure; aggregate counters do not establish its cause, and that limitation is retained. Intentional latest-frame replacements are normal.

**Controller recovery and remaining stability gates:** The earlier final source's PC controller failed at 00:48:55 when USB serial input lost 16 bytes. All three observations ended `FAIL_RETAINED`. A second diagnostic exposed an independently confirmed parser edge case: a rolling receive window mistook echoed command text for an END marker before the true status arrived. The scoped repair sends smaller paced bursts and constructs nonce markers only in real output. Strict framing, bounds, no replay and the native 15-second lease remain unchanged. Ten independent Mac CPU tests, the shared 80-command/fault regression and the negative window-edge reproduction passed; these are distinct from hardware tests.

Windows recovered and verified the failed owner's complete 174,894-byte log, archived only the known drained run and independently checked idle twice. An actual physical UART stress check handled three incompressible 32 KiB responses in at most 8.93 seconds per cycle while the source was stopped. On the new live camera/NPU source, twenty measured complete heartbeat/log/fsync/ACK cycles took at most 5.37 seconds, with zero framing failures and NN at least 13.9 Hz. Those finite tests do not establish the combined worst case or nine-hour continuity.

One repaired continuous source began at 01:14:16 UTC on 7 December, using the same reviewed native annotation binary. Distinct local 35-minute, public HTTPS 31-minute renewable-stream and nine-hour source observers started at 01:16:41. The local source test passed 2,100.033 seconds with 16,763 decoded frames, zero source-offline/public-state errors, a maximum decoded gap of 160 ms and all 209 complete NN windows at least 13.8 Hz. The public HTTPS viewer passed one 1,860.041-second connection with 11,879 decoded frames, 92 renewals, zero offline samples, a maximum gap of 184 ms and all 185 complete NN windows at least 13.8 Hz. Both finite observers exited and the HTTPS active/pending/continuous viewer counts returned to zero. The same source continued with fresh frames after viewers closed. A verified 785,571-byte acknowledged prefix contains all 233 complete NN windows through that checkpoint, at least 13.8 Hz. The later 452-cycle live control sample reached a maximum of 8.75 seconds with zero command-framing failures, still under the unchanged 15-second lease. The same source remains running.

**Nine-hour NN-history acceptance — 10:14:34 UTC:** The source completed 3,240 consecutive eligible ten-second detection windows, every one at least 13.6 updates/s. Independent Mac verification matched all finished journal bytes to the native log and verified all 5,953 chunk/prefix hashes in the 10,907,263-byte acknowledged live prefix. The original observer failed at 08:39:43 UTC when Windows denied a status-file replacement; the source kept running. Its linked continuation explicitly retains the 307.579-second state/media sampling gap and the original FAIL. The result qualifies complete NN history, not uninterrupted nine-hour state/media observation. The same controller, capture and native owner continued with fresh public state after all observers and viewers closed. The source was not stopped or drained to finish testing. The actual observer OS exit code was not captured by its detached launcher; terminal status, manifest and stdout match, stderr is empty, and process exit was observed. See `Evidence/Resumed-20261206/ninehour-independent-verification.json` and `final-acceptance-20261207.json` for exact scopes.

**Physical Wi-Fi lifecycle acceptance — 09:31 UTC:** Disconnect cleared the camera image and showed DISCONNECTED. Connect resumed actual labelled video, including a visible PERSON0.93 source-drawn box. Backgrounding closed the public viewer: a correctly timed server snapshot showed zero active, pending and continuous viewers while the same source remained online. Foregrounding automatically restored video. SIGKILL of only the app followed by a normal launch preserved its Keychain/profile and resumed live video two seconds after app startup. The subsequent 174-second observation decoded 1,112 changing frames with maximum gap 0.383 seconds and no reconnect or post-start stale/offline samples. These finite cases qualify recovery on reopening, not playback while the app is closed or unlimited availability. Phone interaction and the scoped backend qualification are complete; the source is left running.

**App validation:** 90 standard Simulator tests and 12 real loopback URLSession/ImageIO integration tests passed. A focused native H264 UI fixture passed a 45-second source-offline recovery, including the precise “VIDEO SOURCE OFFLINE” label; its isolated fixture Keychain/profile was cleaned. The strict signed Release app is installed. Build 16 previously passed a separate 1,887-second physical home-Wi-Fi Direct H264 run with 21,260 rendered frames and maximum decoded gap 0.478 seconds; the user confirmed its scene stayed visible. These fixture, public-route and physical checks have distinct scopes.

Current private receipts include `Evidence/Resumed-20261206/phone17-cellular31-result.json`, its retrieved diagnostics and sanitized server checkpoints, `review-observer-a033f6c.json`, and `Evidence/Resumed-20261206/build17-installed-results.json`, `phone17-continuous-wifi-result.json`, `Windows-public443_31m.json`, `Windows-public443_qualification_applied.json`, and `Builds/build17-manifest.json`. Immutable signed/source archives are `Builds/TE0950Vision-1.0-build17-final-{device,source}.zip`; later evidence and this status update are separate from the archived build snapshot. The Mac chat app and its credentials were not changed. No CLIENT key or signing private key is in source, evidence or archives.

The following dated records preserve earlier checkpoints. Their statements of “current,” “pending” or “not installed” apply to the date and build in each record, and do not override the current installation above.

**Current availability (2026-12-01, 13:08 UTC):** The existing public HTTPS8443 video route passed one 31-minute decoded connection: 12,097 frames, 92 authenticated renewals, all 185 complete NN windows at least 11.7 Hz, no observed source outage and largest gap 0.370 s. The qualified optional lease capability is now advertised; every original fallback field and legacy request limit is retained. Post-test checks confirmed closed test viewers and unchanged relay/camera/source owners. A separate Mac public-health observation passed 61 samples over 300.394 s after the gateway update, and anonymous state/media requests returned 401. The nine-hour source observer is still pending (880 complete windows, minimum 11.7 Hz at 13:08). Candidate 15 adds the contract’s explicit Direct H264 rollback choice and passed 84 standard plus 12 relay Simulator tests; it remains uninstalled because Xcode cannot reach the phone. Previously reported build 13 remote failures remain unaccepted after these server fixes. Standard TLS443 still needs the dedicated node account sign-in; TURN is not enabled. See `Evidence/Reliability-20261201/public31-and-rollout-results.json`. These are finite public-ingress/source checks, not physical iPhone Wi-Fi/cellular or unlimited-uptime acceptance.

Private native SwiftUI iPhone viewer for the TE0950 board, based on `iclibera/te0950` commit `e52fad7e3a931df500fc45e71805eb2ccc26e830` and `xsdb/vision/cloudflare/MAC_CODEX_PROMPT.md`, plus the additive session replacement extension coordinated with the existing Windows task on 30 November 2026 and verified at private commit `03fecc2e92166a34a12994f1bf0a47df544e256a`.

**Current app: 1.0 build 13, installed on the physical iPhone.** The signed archive is `Builds/TE0950Vision-1.0-build13-device.zip`. Build 13 adds the reviewed HTTPS fallback from the Windows handoff at `b703601`. Standard iOS tests: 65 passed; actual URLSession fallback integration: six passed; legacy URLSession/TLS fault checks passed. The user reports build 13 video failing on cellular and another Wi-Fi. The phone is currently paired but unavailable to Xcode; no new physical test is claimed. See `Evidence/HTTPSFallback-20261201/RESULTS.md`. Bundle ID `uk.private.TE0950Vision`, team `2BJ8ADN2G9`, and the existing phone Keychain profile are preserved. No CLIENT credential or signing private key is included. The Mac chat app and its credentials were not changed.

Current indexes are `Evidence/Continuous-20261130/verification.json` for the continuous source and `Evidence/HTTPSFallback-20261201/verification.json` for build 13. The historical `Evidence/WebRTC-20261130/verification.json` records real authenticated H264 board video on builds 10–12, distinct from Simulator fixtures. Physical Disconnect/Connect and background/foreground passed on builds 10 and 11. Rapid foreground process-kill/normal reopen passed on builds 10, 11 and 12. Build 10 cold reopen recovered fresh decoded video in 9.9 and 17.3 seconds; build 11 repeated the check in 10.3 seconds and build 12 in 9.4 seconds, including device automation overhead. The final bounded stability observation is recorded separately; see that index for its completed duration and metrics. This is not a guarantee of indefinite availability. A deliberately closed app does not continue playing video in the background; reopening resumes the saved connection intent.

**Historical initial continuous-source qualification:** Windows removed the scheduled 1800-second capture restart. Its final production source `1670054` passed 2100.021 actual seconds: 23,820 independently decoded frames (11.343 FPS), zero source outages/public-state errors, and all 209 eligible NN windows at 10.0–12.1 Hz. The maximum decoded gap was 112.480 ms. The same capture/owner/supervisor remained running with fresh frames after the observer closed. Private evidence is pinned at `b703601`; see `Evidence/Continuous-20261130/Windows-final-source-report.md` and `verification.json`. This finite source qualification is separate from phone cellular testing or unlimited uptime. The earlier 57-second pause remains historical evidence. This source later hit a below-10 Hz guard after about eight hours; current recovery and extended observation are recorded under `Evidence/Reliability-20261201`.

**What changed in this update**

- Build 13 adds cellular-preferred HTTPS fallback, strict reviewed-origin discovery, bounded MJPEG decoding and stream cancellation/replacement, while preserving native H264 and saved intent. Source continuity is a separate Windows fix; actual 35-minute evidence passed.

- Build 8 resets discovery to dual stack on explicit Connect; IPv4-only fallback is retained only within a verified automatic retry sequence.
- Build 9 persists the requested connection across ordinary cold launch without a debug launch flag. Explicit Disconnect clears that intent. Backgrounding cleans up the session while retaining intent for foreground resume. The idle timer is disabled only while actively connecting/viewing in the foreground.
- Build 10 adds a stable per-origin Keychain UUID in the optional offer-only `X-Vision-Client-ID` header. The server can replace an abandoned session owned by the same client after a process kill, while leaving another viewer alone. Concurrent same-client negotiation returns retryable JSON 409 `negotiation_in_progress`. The original `{type,sdp}` offer JSON is unchanged. No identifier value is logged or included in these instructions.

Build 11 sends that header only after a validated descriptor advertises both replacement fields, and revokes support before a failed/legacy refresh. Actor isolation protects this capability during concurrent state polling. Actual URLSession regression tests cover pre-advertisement, rollback, disabled support and failed refresh.

Build 12 preserves a peer that is still connected and delivering fresh frames when an available-path metadata notification arrives. Previously such a notification unnecessarily tore down live video and could add a 20-second gather timeout before IPv4 fallback. The regression failed before the fix and passed afterward, including stale/offline route recovery. ICE/stall watchdogs and three-second freshness remain active. Production network monitoring stays enabled.

The UUID is a client instance label, separate from authentication. All vision requests still require the existing CLIENT Bearer key. Optional descriptor fields `client_id_header` and `resume_replaces_previous_session` are validated. The header is not sent to state, health, keepalive or DELETE routes. Forgetting the saved CLIENT profile also removes its instance label.

**Observed results and remaining acceptance**

The source restart timer was removed, but later rate-related source failure and current recovery remain separate acceptance concerns. The following table retains the earlier home-phone baseline; no build 12 result is silently reclassified as build 13 acceptance.

| Check | Result and scope |
| --- | --- |
| Build 12 standard iOS tests | 56 passed, zero failures or skips: parser/state/security, native H264 decoder, Keychain, lifecycle, UI, reconnect discovery and additive contract |
| Native Simulator lifecycle checks | Setup plus three focused lifecycle UI tests passed on build 9: background/foreground; cold reopen and explicit Disconnect remaining stopped; repeated manual reconnect. Fixture and isolated Keychain entries were cleaned afterward |
| Actual URLSession fault integration | Passed on build 11, including descriptor-gated offer-only canonical client header and revocation for legacy/disabled/failed refresh, exact offer JSON, pending negotiation 409, auth/edge distinction, bounds, redirects, cancellation and cleanup |
| Physical home Wi-Fi, builds 10–12 | Real 1280×720 H264 decoded with fresh board state, connected ICE/DTLS, live receiver FPS and changing frame counters |
| Final build 12 stability | PASS: 171 live samples across the bounded 180-second run, no reconnect events or failed diagnostic copies; median receiver 11.5 FPS. This is not indefinite uptime |
| Real rapid process-kill/reopen | Build 10: 2/2 passed (9.9/17.3 seconds). Build 11: 1/1 passed (10.3 seconds). Build 12: 1/1 passed (9.4 seconds). Normal launch without `--connect` |
| Real Disconnect/Connect and background/foreground | Both passed on builds 10 and 11 with DELETE-before-close and fresh decoded video afterward |
| Home source recovery | Windows restored the saved qualified board image after finding programming DONE clear and Linux unresponsive. The viewer resumed automatically when fresh source returned. Mac task did not program or restart the board |
| Physical remote Wi-Fi and cellular, current app | FAILED according to the user on build 13. Candidate 14 is not installed or accepted |
| Readable source detection labels and meaningful scene movement | NOT VERIFIED in the dim, fixed empty-room scene. Pixel changes can be sensor noise or compression |

Historical evidence in `Evidence/WebRTC-20261126/` and `Evidence/WebRTC-20261127/` is retained with its original build and network scope. Build 7 previously received fresh board metrics but no video on cellular: ICE checks received no replies, DTLS never started, and no RTP frames arrived. The same phone displayed video on hotel Wi-Fi, then later reported stale/offline source. Those are separate direct-network and source-availability observations; neither is a demonstrated cellular fix. A prior Mac 1900-second board test recovered from a source interruption across two sessions; it did not prove uninterrupted 30-minute physical-iPhone renewal.

**Service, privacy and connection settings**

Use **https://vision.camtable.co.uk**. HTTPS carries health, state and signaling through the existing Cloudflare Tunnel. H264 media travels directly between the home Windows relay and the iPhone using WebRTC DTLS/SRTP, with free STUN discovery. Direct H264 remains the preferred Wi-Fi path. Build 13 adds an optional free HTTPS MJPEG relay for cellular and failed direct paths. The phone needs no Tailscale app, VPN, account or login; the home PC uses free Tailscale Funnel. No paid media service or TURN is enabled. Public Cloudflare MJPEG remains unavailable. The board and home Windows relay must remain powered on.

The iPhone performs no recognition, capture, audio or detection drawing. Its native Metal renderer preserves aspect ratio, pillarboxing, the source mirror and burned annotations, landscape/full screen and changing dimensions. No camera or microphone permission is requested. Locking/backgrounding stops video and cleans the session. Returning resumes a previously requested connection; explicit Disconnect remains disconnected across reopen.

Free direct video depends on the network allowing a direct ICE path. Fresh metrics alone do not prove video connectivity. A carrier/NAT restriction can allow authenticated HTTPS state and signaling while blocking direct media. Do not report that as a board outage. The explicitly advertised, reviewed HTTPS fallback avoids UDP NAT traversal but still requires a working HTTPS route.

The existing CLIENT key is stored on the iPhone in service `uk.private.TE0950Vision.client`, indexed by normalized HTTPS origin, protected with `WhenUnlockedThisDeviceOnly`. The same signed app update retains it. Blank replacement in settings keeps it. An existing older profile can be migrated entirely on the phone. Do not uninstall to update.

If the user needs to retrieve their existing value, use Mac Keychain Access privately, search `uk.iclibera.VersalChat.client`, and use Show password after Mac authentication. Copy directly into TE0950 Vision's secure settings field. It is distinct from an Apple password, Cloudflare management token and DEVICE key. Never put it in chat, URLs, source, command arguments, screenshots, fixtures or logs. No Mac Keychain ACL or stored credential was changed. Unattended access remains denied and was not bypassed.

**Protocol and resource limits**

Every HTTP request uses literal `User-Agent: TE0950-Vision/1.0`. All vision requests carry Bearer authorization; `/health` is anonymous. URLSession uses system HTTPS trust, refuses redirects and has no cookies, cache or stored URL credentials. Device settings require HTTPS. Only Debug Simulator allows HTTP `localhost`, without subdomains; Release has no HTTP exception. Local-network privacy text covers the direct relay connection.

State polls are serial at 1 Hz. JSON responses are capped at 64 KiB. Null metrics remain unknown. Actual receiver FPS for the selected H264/JPEG transport is measured separately from camera FPS, backend source-export FPS, detection Hz and temperature. Live requires fresh online state, advancing decoded timestamps and a measured source age within three seconds. Unknown/stale frames lose their Live label and are dimmed or removed.

One recvonly video transceiver offers H264, with no audio, capture or DataChannels. Complete nontrickle gathering has a 20-second deadline. Limits are 32 candidates, 48 KiB SDP and 64 KiB JSON. Negotiation has a 30-second HTTPS timeout. Discovery excludes VPN/loopback/link-local adapters and prefers the active uplink. A verified IPv4 STUN response can permit a fresh IPv4-only fallback; old SDP is never replayed. Explicit Connect restarts dual stack. Unavailable routes and failed/stale peers trigger recovery. An available-path metadata change retains proven fresh connected media; genuine ICE/stall failures still create a fresh peer. Repeated unchanged NWPath notifications do not restart discovery. Route identity exists only as an in-memory digest.

Keepalive sends `{}` every 20 seconds. Unacknowledged leases expire locally at 75 seconds; sessions rotate before the 1800-second absolute maximum. Cleanup cancels work, attempts idempotent DELETE with a five-second timeout, then closes the peer. Cleanup survives parent cancellation and finishes before another peer is created. Failed DELETE still closes local resources; server expiry handles unreachable allocations. Locally only one allocation is owned, within the server's two-viewer capacity. Force-killed processes cannot send DELETE; build 10's server-coordinated instance replacement handles that case.

A six-attempts/minute gate survives manual, background and network reconnects within the model lifetime. Backoff is 1, 2, 4, 8 and 16 seconds; capacity rejection waits at least 20 seconds. A potentially lost allocated answer waits 75 seconds. Authentication, redirect and incompatible-descriptor errors stop automatic retries. Unknown keepalive 404 starts a new session. API JSON 401/403, non-JSON edge 403, pending/capacity 409, 429, 502 and 503 have distinct handling.

Unanswered ICE checks with fresh source state report direct-network restriction. A connected peer without frames reports missing media; failed DTLS is separate. Offline requires a fresh upstream offline report. Stale state is unverified. These conditions are not conflated.

Rendering has no UIImage/per-frame Task queue. A synchronous observer retains counters and one sparse luma hash sampled at most once/second. Pixel changes do not establish semantic movement or recognition accuracy. Private app diagnostics retain at most 600 samples and 100 safe events under 1 MiB, with complete file protection and backup exclusion. No CLIENT key, SDP, fingerprint, address, candidate identifier or client instance value is recorded. Platform/mock flags distinguish real and fixture results.


**Candidate build 15: explicit Direct H264 rollback (not installed)**

Connection settings now offers Automatic and Direct H264. Automatic uses the validated qualified transport policy. Direct H264 keeps the native stream selected on Wi-Fi and cellular and does not silently switch to HTTPS after an ICE/media failure; its error suggests Automatic when a validated relay is available. The selected mode is saved only with valid connection settings. Cancel discards the draft, a failed Save retains the existing profile and key, and a normal reopen retains the saved choice. Existing profiles without a choice default to Automatic. The temporary developer `--verify-https-relay` argument overrides a saved choice for that process only; normal reopen restores it.

This completes the explicit rollback control in the additive continuity contract. No backend route, credential or source owner changed for this app update. Standard Simulator suite: 84 passed; real URLSession/ImageIO/ViewerModel relay fixtures: 12 passed. The native settings UI and Cancel/reopen behavior were inspected. The device Release build compiled; strict signature/archive results are in `Builds/build15-pre443-manifest.json`. Build 15 is not installed or physically accepted. Build 14 remains an archived earlier candidate, and build 13 remains the last verified phone installation.

**Candidate build 14: renewable sessions (not installed)**

The additive contract is pinned at `e920ea1ab6468e4827eb00b062b4ac361b5c9687`, path `xsdb/vision/https_relay/CONTINUITY.md`; a private copy is under `Evidence/Reliability-20261201`. Legacy descriptors keep their limits. An explicit validated `continuity` capability, opt-in request and connection-specific confirmation are required before removing the absolute 1800-second timer. Native and HTTPS viewer leases renew every 20 seconds and expire after 75 seconds without acknowledgement. Stream renewal requires the current lease ID; old/replaced callbacks cannot renew another stream. Cancellation/background/source or receive failure stop the reader and keeper together. Heartbeats never count as decoded frames.

`https_preferred` is additive. A missing, malformed, unreviewed, non443 or nonrenewable preferred entry leaves the validated legacy `https_fallback` intact. A reviewed continuous TLS443 route will be preferred on both Wi-Fi and cellular once the exact new origin is qualified. No new production origin is currently allowed. The installed app remains build 13. The dedicated publishing node still requires the account owner's pending login; no private chat routes were made public. Cloudflare TURN is an alternative under assessment, and is not implemented or enabled.

Candidate 14 passed 82 standard Simulator tests and 11 real URLSession/ImageIO loopback relay tests with generated credentials. One standard-suite QoS warning is retained in the result bundle; the relay suite had no runtime warnings. The relay checks include an actual 20-second heartbeat and one connection crossing a compressed legacy age limit, changing decoded pixels/resolutions, replacement/cancellation, failed renewals, auth, bounds, redirect refusal, freshness and lifecycle. Native continuity also crossed 3800 virtual seconds in its state tests. These are fixture results, not an elapsed physical board/phone continuity result. The signed device build compiled. `Builds/TE0950Vision-1.0-build14-pre443-device.zip` and its source/manifest are pre443 candidates, not an installation or acceptance receipt.

Decoded-frame diagnostics retain the largest gap for the connection and a once-per-second sparse pixel-change counter. Pixel changes may reflect noise/compression and do not establish scene movement or recognition accuracy. No image history, pixel probe, credential, SDP or ICE address is persisted in those diagnostics.

**Build 13 HTTPS fallback**

The additive contract is pinned at private commit `b703601`, path `xsdb/vision/https_relay/MAC_CODEX_PROMPT.md`. Only an authenticated descriptor from `https://vision.camtable.co.uk` can authorize the exact reviewed HTTPS origin `https://bera-pc.tailc96e02.ts.net:8443`. Host/path/port changes, userinfo, query and fragment fail closed; malformed/missing optional metadata keeps direct-only compatibility. The key remains in the existing main-profile Keychain, never in URLs, logs or a new credential profile. A separate nonsynchronizing ThisDeviceOnly UUID for the fallback origin enables same-device orphan replacement.

On cellular, prefer the advertised HTTPS relay. On other routes try direct H264, then fall back on ICE/DTLS failure or a 20-second post-answer no-decoded-frame deadline while source state is fresh. Await native DELETE/peer closure before the relay GET. A generation guard rejects old callbacks. Cancellation closes the GET on Disconnect/background/reconnect; no relay POST/keepalive/DELETE exists. Six starts/minute and bounded backoff apply across both transports. Renew before 1800 seconds with a new frame-ID cursor; this does not restart the board.

Relay JPEGs are at most 262,144 bytes, part/HTTP headers at most 4096 bytes, parser storage at most one bounded frame plus a 16 KiB input slice, and network delivery buffers only the newest complete frame. Decimal frame IDs must strictly increase (gaps allowed). One serial ImageIO decoder validates pixels; natural aspect ratio and source annotations are preserved. The relay advertises 960×540 at up to 8 FPS, distinct from 1280×720 direct H264 at roughly 11–12 FPS and the independent YOLO rate. Actual transport, receiver FPS and decoded counts appear in private bounded diagnostics. Source freshness remains separately verified at 1 Hz.

For a controlled physical home-Wi-Fi relay check, developer launch argument `--verify-https-relay` temporarily selects only a valid advertised fallback. It does not change saved settings or keys; a normal process reopen restores automatic selection. This is a diagnostic comparison, never cellular acceptance. Simulator HTTP exceptions and loopback descriptor support exist only in Debug Simulator, never Release.

Run the new opt-in real-URLSession fixture with `python3 Mock/relay_server.py`, then the `TE0950RelayHarness` scheme. It generates an ephemeral mock credential inside Simulator; no real CLIENT value is used. Tests cover fragmented JPEGs/resolution changes, HTTP errors and redirect refusal, bounds/duplicate IDs/disconnect, same-ID replacement, cancellation/stall, actual receiver FPS and saved-intent reopen/background recovery. Stop the loopback fixture after testing. Standard `TE0950Vision` tests retain native H264, Keychain, state/security and UI coverage.

**Build and install**

Open `TE0950Vision.xcodeproj`, select TE0950Vision and Run. Deployment target is iOS 17+. `project.yml` is canonical; regenerate with XcodeGen after changing project settings or files. Swift Package Manager pins `stasel/WebRTC` exactly to 158.0.0, including `Package.resolved`.

From the workspace containing `outputs/` and `work/`:

```sh
xcodegen generate --spec outputs/TE0950Vision/project.yml
xcodebuild -project outputs/TE0950Vision/TE0950Vision.xcodeproj \
  -scheme TE0950Vision -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath /Users/iclibera/Library/Caches/TE0950Vision/DeviceDerivedData \
  -clonedSourcePackagesDirPath work/WebRTCPackages build
```

Build 12 passed strict codesign verification in a clean temporary stage outside Documents. Finder extended attributes can otherwise invalidate a signed app; extract/stage using `ditto --norsrc --noextattr`, then verify with `codesign --verify --deep --strict`. Archive/source hashes and installation receipt are in `Evidence/WebRTC-20261130/build12-manifest.json`. The private stage pointer is `work/home-build12-stage-path.txt`.

For an available, unlocked paired phone, install the staged `.app` and launch normally:

```sh
xcrun devicectl device install app --device 00008140-001949D236D3001C \
  --timeout 60 "$STAGED_APP"
xcrun devicectl device process launch --device 00008140-001949D236D3001C \
  --timeout 30 uk.private.TE0950Vision
```

`STAGED_APP` is a local app path, never a credential. Normal reopening needs no `--connect` when a connection was previously requested. An explicit Disconnect intentionally prevents auto-connect. Pairing/installation previously worked over Personal Hotspot after hotel network isolation prevented local developer discovery; home Wi-Fi now provides the developer connection. Xcode discovery and Internet video connectivity are separate paths.

**Automated verification and local fixtures**

From this project directory:

```sh
swift test --scratch-path ../../work/swift-build
python3 Mock/verify_direct.py
python3 Mock/verify_transport.py
xcodebuild -project TE0950Vision.xcodeproj -scheme TE0950Vision \
  -destination 'platform=iOS Simulator,id=8C3D0832-44EA-49E4-9A00-12AF81B9A6C8' \
  -parallel-testing-enabled NO test
```

Portable parser regressions cover arbitrary header/JPEG fragmentation, lengths, memory bounds, disconnects, auth, state freshness and changing dimensions. Native tests use generated H264, check real ICE/DTLS/RTP and resolution changes, detect stalled timestamps and close resources. Standard tests use local candidates; the opt-in public STUN test depends on the current network. Actual URLSession integration tests use random in-memory credentials and validate security, response bounds, faults and cleanup.

For the native H264 mock UI harness, first start the local fixture in a terminal that stays open:

```sh
python3.13 -m venv ../../work/webrtc-mock-venv313
../../work/webrtc-mock-venv313/bin/python -m pip install --only-binary=:all: \
  --cache-dir ../../work/python-cache -r Mock/webrtc-requirements.lock
../../work/webrtc-mock-venv313/bin/python Mock/webrtc_server.py --port 18767
```

Then run `TE0950MockHarness` using the same Simulator destination. The fixture reuses the pinned gateway with conspicuous MOCK imagery. One-use bootstrap generates its credential inside Simulator and stores it only in Simulator Keychain. Tests cover cold/warm lifecycle, explicit Disconnect, repeated reconnects, live video, dimensions, landscape/full screen, stale source and API/edge errors. A sustained recovery test holds source offline 45 seconds, verifies zero peer allocations, restores source, then checks recovery, keepalive and DELETE. The optional `TE0950LeaseHarness` with fixture `--short-leases` verifies renewal using compressed 30/90-second lease/max durations; it is not real 30-minute acceptance.

After fixture use, remove only its isolated Simulator accounts and restore the public origin:

```sh
TEST_RUNNER_TE0950_MOCK_CLEANUP=1 xcodebuild \
  -project TE0950Vision.xcodeproj -scheme TE0950MockHarness \
  -destination 'platform=iOS Simulator,id=8C3D0832-44EA-49E4-9A00-12AF81B9A6C8' \
  -only-testing:TE0950MockHarness/SetupMockTests test
```

Type `quit` in the fixture terminal. Cleanup was performed after the current lifecycle run. It does not touch the physical phone's credentials. Internal libwebrtc QoS-wait warnings appeared in Simulator; tests passed. Physical thermal/memory profiling and indefinite session continuity are not established by these tests.

**Private evidence and next physical acceptance**

`Evidence/WebRTC-20261130/verification.json` is the historical build 12 index; `home-stability-summary.json` separates initial source restoration, intentional lifecycle interruptions, the brief network transition and the final stable interval. `physical-rapid-reopen.json` and `physical-control-tests.json` record the build 10 physical checks; `physical-rapid-reopen-build11.json` and `physical-control-tests-build11.json` identify build 11 checks explicitly. `physical-rapid-reopen-build12.json` and `physical-home-build12-stable-baseline.json` identify final build 12 checks. Raw safe bounded observations and build receipts remain beside them. A corrected device-launch harness argument error is recorded separately and excluded from passing latency counts; it was not an app failure.

For cellular acceptance: first confirm the actual scene on home Wi-Fi. Then turn Wi-Fi OFF in iPhone Settings and Personal Hotspot OFF, leave cellular ON and Tailscale disconnected, open TE0950 Vision and choose Disconnect then Connect. Keep it foreground for at least 60 seconds. Verify meaningful changing camera content and any source-drawn labels, receiver FPS versus detection Hz, freshness and recovery. Record exact status/error if it fails. Fresh metrics without video indicate a different path from board availability. Re-enable a developer connection afterward to retrieve private diagnostics; do not send credentials.

No source or results were published. Windows performs its separately authorized board/backend work; this Mac task changes only this separate app and private local evidence.

Dependency provenance: [stasel/WebRTC 158.0.0](https://github.com/stasel/WebRTC/releases/tag/158.0.0), exact package commit `3b7fca3bf68209386d7c9818235bd178281f90af`, upstream WebRTC `fb1c41a93d92d4188f068f437d80ef2c4b50c3a9` (branch-heads/8127). Published binary SHA256 `dd26ba28fb9c8dbc82f4be3085e8d112a4e2a4e654e1786a9977a748c24c4912` matched the package checksum. Native Mac, iOS Simulator and signed device builds succeeded.
