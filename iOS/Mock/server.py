#!/usr/bin/env python3
"""Loopback-only contract v1 mock. Never logs headers or credentials."""
import argparse
import getpass
import hmac
import json
import os
from pathlib import Path
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODES = {"live", "fragmented", "chunked", "resolution", "offline", "stale", "frozen", "stall",
         "disconnect", "invalid-length", "oversized", "auth401", "auth403", "redirect", "oversized-state"}


class MockServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, port, key):
        super().__init__(("127.0.0.1", port), Handler)
        self.key = key
        self.mode = "live"
        self.epoch = 0
        self.changed_at = time.monotonic()
        self.active_streams = 0
        self.redirect_hits = 0
        self.request_count = 0
        self.lock = threading.Lock()
        self.frames = [(Path(__file__).parent / "frames" / f"frame{i}.jpg").read_bytes() for i in range(3)]

    def set_mode(self, mode):
        with self.lock:
            self.mode = mode
            self.epoch += 1
            self.changed_at = time.monotonic()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def respond(self, code, body=b"", content_type="application/json", headers=None):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    def authorized(self):
        actual = self.headers.get("Authorization", "")
        if not hmac.compare_digest(actual, "Bearer " + self.server.key):
            self.respond(401)
            return False
        return True

    def do_POST(self):
        if not self.authorized():
            return
        if self.path != "/_mock/scenario":
            self.respond(404)
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length < 1024:
                raise ValueError()
            mode = json.loads(self.rfile.read(length))["mode"]
            if mode not in MODES:
                raise ValueError()
        except (ValueError, KeyError):
            self.respond(400)
            return
        self.server.set_mode(mode)
        self.respond(200, b"{}")

    def do_GET(self):
        self.server.request_count += 1
        if not self.authorized():
            return
        if self.path == "/_mock/stats":
            self.respond(200, json.dumps({"active_streams": self.server.active_streams,
                                        "redirect_hits": self.server.redirect_hits}).encode())
            return
        if self.path == "/_mock/redirect-target":
            self.server.redirect_hits += 1
            self.respond(200, b"{}")
            return
        mode = self.server.mode
        if mode in {"auth401", "auth403"}:
            self.respond(int(mode[-3:]))
            return
        if mode == "redirect":
            # Different host spelling: neither state nor stream may forward auth.
            destination = f"http://127.0.0.1:{self.server.server_port}/_mock/redirect-target"
            self.respond(302, headers={"Location": destination})
            return
        if self.path == "/api/v1/vision/state":
            if mode == "oversized-state":
                self.respond(200, b" " * (64 * 1024 + 1))
                return
            offline = mode == "offline"
            age = 60_000 if mode == "stale" else (time.monotonic() - self.server.changed_at) * 1000 if mode in {"frozen", "stall"} else 25
            state = dict(schema="te0950.vision-state.v1", online=not offline,
                         boot_id=None if offline else "mock-boot-only", model=None if offline else "MOCK · annotated test pattern",
                         width=None if offline else 1280, height=None if offline else 720,
                         camera_fps=None if offline else 30, yolo_hz=None if offline else 12,
                         stream_fps=None if offline else 15, temperature_c=None if offline else 46.5,
                         frame_age_ms=None if offline else age,
                         reason="Waiting for board video" if offline else None)
            self.respond(200, json.dumps(state).encode())
        elif self.path == "/api/v1/vision/stream.mjpeg":
            if mode == "offline":
                self.respond(503)
                return
            self.send_stream(mode)
        else:
            self.respond(404)

    def send_stream(self, mode):
        epoch = self.server.epoch
        self.send_response(200)
        self.send_header("Content-Type", "multipart/x-mixed-replace; boundary=te0950frame")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        if mode == "chunked":
            self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        self.close_connection = True
        with self.server.lock:
            self.server.active_streams += 1
        try:
            n = 0
            while epoch == self.server.epoch:
                payload = self.server.frames[n % 3 if mode == "resolution" else 0]
                length = "-1" if mode == "invalid-length" else str(4 * 1024 * 1024 + 1) if mode == "oversized" else str(len(payload))
                frame_id = "1" if mode == "frozen" else str(int(time.monotonic() * 15))
                header = f"--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: {length}\r\nX-Frame-Id: {frame_id}\r\nX-Future-Header: ignored\r\n\r\n".encode()
                if mode == "disconnect":
                    self.wfile.write(header + payload[:37])
                    self.wfile.flush()
                    return
                if mode in {"invalid-length", "oversized"}:
                    self.wfile.write(header)
                    self.wfile.flush()
                    return
                packet = header + payload + b"\r\n"
                if mode == "chunked":
                    for index in range(0, len(packet), 613):
                        chunk = packet[index:index + 613]
                        self.wfile.write(f"{len(chunk):x};extension=ignored\r\n".encode() + chunk + b"\r\n")
                    self.wfile.flush()
                elif mode == "fragmented":
                    for byte in header:
                        self.wfile.write(bytes([byte]))
                        self.wfile.flush()
                        time.sleep(0.0005)
                    for index in range(0, len(payload) + 2, 257):
                        self.wfile.write((payload + b"\r\n")[index:index + 257])
                    self.wfile.flush()
                else:
                    self.wfile.write(packet)
                    self.wfile.flush()
                n += 1
                if mode == "stall":
                    while epoch == self.server.epoch:
                        time.sleep(0.05)
                    return
                time.sleep(1 / 15)
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        finally:
            with self.server.lock:
                self.server.active_streams -= 1


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--mode", choices=sorted(MODES), default="live")
    args = parser.parse_args()
    key = getpass.getpass("CLIENT key for this mock (hidden input): ")
    if not key or any(ord(c) < 33 or ord(c) > 126 for c in key):
        raise SystemExit("A nonempty printable key without spaces is required.")
    server = MockServer(args.port, key)
    server.set_mode(args.mode)
    print(f"Mock only: http://localhost:{server.server_port} · {args.mode}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
