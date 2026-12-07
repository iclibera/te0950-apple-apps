#!/usr/bin/env python3
"""Loopback-only signaling fault mock. NO WebRTC media; never an acceptance source."""
import hmac
import json
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SESSION = str(uuid.uuid4())
SDP = "\r\n".join(["v=0", "m=video 9 UDP/TLS/RTP/SAVPF 96", "a=rtpmap:96 H264/90000", "a=fingerprint:sha-256 AA", "a=sendonly", "a=candidate:1 1 udp 1 192.0.2.1 1234 typ host", ""])
DESCRIPTOR = dict(schema="te0950.vision-media.v1", transport="webrtc-direct", offer_path="/api/v1/vision/webrtc/sessions", ice_servers=[dict(urls=["stun:stun.cloudflare.com:3478"])], video_codec="H264", max_viewers=2, keepalive_seconds=20, lease_seconds=75, max_session_seconds=1800, paid_relay=False, client_id_header="X-Vision-Client-ID", resume_replaces_previous_session=True)

class Server(ThreadingHTTPServer):
    daemon_threads = True
    def handle_error(self, request, client_address):
        # Peers intentionally cancel oversized and cancelled responses. No request logging.
        pass
    def __init__(self, key):
        super().__init__(("127.0.0.1", 0), Handler)
        self.key = key
        self.mode = "normal"
        self.events = []
        self.bad_identity = False
        self.redirect_hits = 0
        self.bad_client_header = False
        self.bad_continuity_header = False
        self.expects_continuity = False
        self.expects_client_header = False
        self.legacy_offers = 0
        self.client_ids = []  # Generated test identifiers stay in memory, never logs.

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *_): pass
    def reply(self, code, value, content_type="application/json", headers=None):
        data = value if isinstance(value, bytes) else json.dumps(value).encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        for name, item in (headers or {}).items(): self.send_header(name, item)
        self.end_headers()
        try:
            for offset in range(0, len(data), 7): self.wfile.write(data[offset:offset+7])
        except (BrokenPipeError, ConnectionResetError): pass
    def handle_api(self):
        if self.headers.get("User-Agent") != "TE0950-Vision/1.0": self.server.bad_identity = True
        continuity = self.headers.get("X-Vision-Continuity")
        is_offer = self.command == "POST" and self.path.endswith("/sessions")
        if is_offer:
            if continuity != ("lease-v1" if self.server.expects_continuity else None): self.server.bad_continuity_header = True
        elif continuity is not None: self.server.bad_continuity_header = True
        if self.path == "/health":
            if self.headers.get("Authorization") is not None: self.server.bad_identity = True
            if self.headers.get("X-Vision-Client-ID") is not None: self.server.bad_client_header = True
            self.reply(200, dict(service="te0950-vision", api_version=1)); return
        if not hmac.compare_digest(self.headers.get("Authorization", ""), "Bearer " + self.server.key):
            self.reply(401, dict(error=dict(code="unauthorized"))); return
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(min(length, 65537))
        if self.path == "/mock/mode":
            self.server.mode = json.loads(body)["mode"]; self.reply(200, {}); return
        self.server.events.append(self.command)
        identifier = self.headers.get("X-Vision-Client-ID")
        if self.command == "POST" and self.path.endswith("/sessions"):
            if self.server.expects_client_header:
                try:
                    if str(uuid.UUID(identifier)) != identifier: self.server.bad_client_header = True
                except (ValueError, TypeError, AttributeError): self.server.bad_client_header = True
                self.server.client_ids.append(identifier)
            else:
                self.server.legacy_offers += 1
                if identifier is not None: self.server.bad_client_header = True
        elif identifier is not None: self.server.bad_client_header = True
        if self.path == "/landing": self.server.redirect_hits += 1
        if self.command == "DELETE": self.reply(404, dict(error=dict(code="session_expired"))); return
        if self.path.endswith("/media"):
            self.server.expects_client_header = False
            self.server.expects_continuity = False
        mode = self.server.mode
        if mode.startswith("http-"): self.reply(int(mode[5:]), dict(error=dict(code="test"))); return
        if mode == "edge": self.reply(403, b"edge denied", "text/html"); return
        if mode == "redirect": self.reply(302, {}, headers={"Location": "/landing"}); return
        if mode == "oversized": self.reply(200, b"x" * 65537); return
        if mode == "cancel": time.sleep(2); self.reply(200, {}); return
        if mode == "negotiating": self.reply(409, dict(error=dict(code="negotiation_in_progress"))); return
        if self.path.endswith("/media"):
            descriptor = dict(DESCRIPTOR)
            if mode == "continuity":
                descriptor["continuity"] = dict(request_header="X-Vision-Continuity", request_value="lease-v1",
                    keepalive_seconds=20, lease_seconds=75,
                    keepalive_path_template="/api/v1/vision/webrtc/sessions/{session_id}/keepalive")
                self.server.expects_continuity = True
            if mode == "legacy":
                descriptor.pop("client_id_header"); descriptor.pop("resume_replaces_previous_session")
            if mode == "header-only": descriptor["resume_replaces_previous_session"] = False
            self.server.expects_client_header = descriptor.get("client_id_header") == "X-Vision-Client-ID" and descriptor.get("resume_replaces_previous_session") is True
            self.reply(200, descriptor); return
        if self.path.endswith("/keepalive"):
            self.reply(200, dict(connection_state="connected", ice_state="completed")); return
        if self.command == "POST" and self.path.endswith("/sessions"):
            offer = json.loads(body)
            if set(offer) != {"type", "sdp"} or offer["type"] != "offer" or length > 65536: self.server.bad_identity = True
            answer = dict(schema="te0950.webrtc-answer.v1", session_id=SESSION, type="answer", sdp=SDP if mode != "bad-answer" else "bad", lease_seconds=75, max_session_seconds=1800)
            if continuity == "lease-v1" or mode == "unsolicited":
                answer["continuity"] = dict(enabled=True, mode="renewable-lease", lease_seconds=75)
            self.reply(200, answer); return
        self.reply(200, dict(schema="te0950.vision-state.v1", online=False, boot_id=None, model=None, width=None, height=None, camera_fps=None, yolo_hz=None, stream_fps=None, temperature_c=None, frame_age_ms=None, reason="Mock: no board media"))
    do_GET = do_POST = do_DELETE = handle_api
