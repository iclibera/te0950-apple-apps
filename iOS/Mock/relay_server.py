#!/usr/bin/env python3
"""Opt-in loopback HTTPS-fallback fixture. No real credentials or board traffic."""
import argparse
import json
import select
import socket
import threading
import time
import uuid
from server import MockServer, Handler as BaseHandler

class RelayServer(MockServer):
    def __init__(self, port):
        super().__init__(port, "")
        self.RequestHandlerClass = Handler
        self.clients = {}
        self.replacements = 0
        self.valid_identity_requests = 0
        self.leases = {}
        self.heartbeats = 0
        self.state_errors = 0
    def handle_error(self, request, client_address):
        pass  # Deliberate cancellation/replacement faults; no request/credential logging.

class Handler(BaseHandler):
    def authorized(self):
        if self.headers.get('User-Agent') != 'TE0950-Vision/1.0':
            self.respond(403)
            return False
        return super().authorized()
    def do_POST(self):
        if self.path == '/__mock/bootstrap':
            value = self.headers.get('Authorization', '')
            if not value.startswith('Bearer ') or len(value) > 256:
                self.respond(400); return
            with self.server.lock:
                self.server.key = value[7:]
                self.server.mode = 'fragmented'
                self.server.state_errors = 0
            self.respond(200, b'{}'); return
        if self.path == '/__mock/mode' and self.authorized():
            n = int(self.headers.get('Content-Length', '0'))
            if not 0 < n < 256: self.respond(400); return
            self.server.set_mode(json.loads(self.rfile.read(n))['mode'])
            self.respond(200, b'{}'); return
        if self.path == '/api/v1/vision/stream/keepalive':
            if not self.authorized(): return
            n = int(self.headers.get('Content-Length', '0'))
            if n != 2 or self.rfile.read(n) != b'{}' or self.headers.get('Content-Type') != 'application/json':
                self.respond(400, b'{}'); return
            client = self.headers.get('X-Vision-Client-ID'); lease = self.headers.get('X-Vision-Lease-ID')
            try:
                if str(uuid.UUID(client)) != client or str(uuid.UUID(lease)) != lease: raise ValueError()
            except (ValueError, TypeError, AttributeError): self.respond(400, b'{}'); return
            if self.headers.get('X-Vision-Continuity') is not None: self.respond(400, b'{}'); return
            mode = self.server.mode
            if mode == 'heartbeat-redirect':
                self.respond(302, headers={'Location': f'http://127.0.0.1:{self.server.server_port}/__mock/redirect-target'}); return
            if mode == 'heartbeat-oversized': self.respond(200, b' ' * 65537); return
            if mode == 'heartbeat-invalid': self.respond(200, b'{"renewed":false,"lease_seconds":75}'); return
            if mode == 'heartbeat-slow': time.sleep(6)
            if mode == 'heartbeat-delayed': time.sleep(1)
            with self.server.lock:
                entry = self.server.leases.get(lease)
                if not entry or entry['client'] != client or self.server.clients.get(client) is not entry['socket'] or time.monotonic() - entry['renewed'] >= 75:
                    self.respond(404, b'{"error":{"code":"stream_expired"}}'); return
                entry['renewed'] = time.monotonic(); self.server.heartbeats += 1
            self.respond(200, b'{"renewed":true,"lease_seconds":75}'); return
        super().do_POST()
    def do_GET(self):
        if not self.authorized(): return
        if self.path == '/__mock/stats':
            with self.server.lock:
                data = dict(active=len(self.server.clients), replacements=self.server.replacements,
                            identity_requests=self.server.valid_identity_requests, redirects=self.server.redirect_hits,
                            heartbeats=self.server.heartbeats, leases=len(self.server.leases),
                            state_errors=self.server.state_errors)
            self.respond(200, json.dumps(data).encode()); return
        if self.path == '/__mock/redirect-target':
            self.server.redirect_hits += 1
            self.respond(200, b'{}'); return
        if self.path == '/api/v1/vision/media':
            obj = dict(schema='te0950.vision-media.v1', transport='webrtc-direct',
                       offer_path='/api/v1/vision/webrtc/sessions', ice_servers=[{'urls':['stun:stun.cloudflare.com:3478']}],
                       video_codec='H264', max_viewers=2, keepalive_seconds=20, lease_seconds=75,
                       max_session_seconds=1800, paid_relay=False,
                       https_fallback=dict(transport='mjpeg-https', base_url=f'http://localhost:{self.server.server_port}',
                       stream_path='/api/v1/vision/stream.mjpeg', width=960, height=540, max_fps=8,
                       max_jpeg_bytes=262144, max_session_seconds=1800, client_id_header='X-Vision-Client-ID',
                       resume_replaces_previous_stream=True, paid_relay=False, phone_vpn_required=False))
            if self.server.mode.startswith('leased') or self.server.mode.startswith('heartbeat') or self.server.mode == 'missing-confirmation':
                obj['https_fallback']['continuity'] = dict(request_header='X-Vision-Continuity',request_value='lease-v1',
                    keepalive_path='/api/v1/vision/stream/keepalive',keepalive_seconds=20,lease_seconds=75,lease_id_header='X-Vision-Lease-ID')
            if self.server.mode == 'leased-preferred':
                obj['https_preferred'] = dict(obj['https_fallback'])
                obj['https_fallback'].pop('continuity')
            self.respond(200, json.dumps(obj).encode()); return
        if self.path == '/api/v1/vision/state':
            if self.server.mode == 'state-unavailable':
                with self.server.lock:
                    self.server.state_errors += 1
                self.respond(502, b'{"error":{"code":"upstream_unavailable"}}'); return
            obj = dict(schema='te0950.vision-state.v1', online=True, boot_id='loopback-relay-only', model='MOCK relay',
                       width=1280, height=720, camera_fps=30, yolo_hz=12, stream_fps=15,
                       temperature_c=40, frame_age_ms=20, reason=None)
            if self.server.mode == 'state-offline':
                obj.update(online=False, frame_age_ms=4000, reason='Mock source explicitly offline')
            self.respond(200, json.dumps(obj).encode()); return
        if self.path != '/api/v1/vision/stream.mjpeg': self.respond(404); return
        mode = self.server.mode
        if mode.startswith('http'):
            self.respond(int(mode[4:]), b'{}'); return
        if mode == 'redirect':
            self.respond(302, headers={'Location': f'http://127.0.0.1:{self.server.server_port}/__mock/redirect-target'}); return
        client = self.headers.get('X-Vision-Client-ID')
        try:
            if str(uuid.UUID(client)) != client: raise ValueError()
        except (ValueError, TypeError, AttributeError): self.respond(400); return
        opted = self.headers.get('X-Vision-Continuity') == 'lease-v1'
        lease = str(uuid.uuid4()) if opted else None
        with self.server.lock:
            old = self.server.clients.get(client)
            if old:
                self.server.replacements += 1
                try: old.shutdown(socket.SHUT_RDWR)
                except OSError: pass
            elif len(self.server.clients) >= 2: self.respond(429); return
            self.server.clients[client] = self.connection
            for previous in [k for k,v in self.server.leases.items() if v['client'] == client]: del self.server.leases[previous]
            if lease: self.server.leases[lease] = dict(client=client,socket=self.connection,renewed=time.monotonic())
            self.server.valid_identity_requests += 1
        self.send_response(200)
        self.send_header('Content-Type', 'multipart/x-mixed-replace; boundary=te0950frame')
        if opted and mode != 'missing-confirmation':
            self.send_header('X-Vision-Continuity','lease-v1')
            self.send_header('X-Vision-Lease-ID',lease)
        self.send_header('Connection', 'close'); self.end_headers(); self.close_connection = True
        try:
            for n in range(10000):
                if lease:
                    with self.server.lock:
                        entry = self.server.leases.get(lease)
                        if not entry or time.monotonic() - entry['renewed'] >= 75: return
                if mode == 'empty' or (mode == 'stall' and n > 0):
                    while True:
                        readable, _, _ = select.select([self.connection], [], [], .05)
                        if readable and not self.connection.recv(1, socket.MSG_PEEK): return
                jpeg = self.server.frames[n % 3]
                length = '262145' if mode == 'oversized' else '-1' if mode == 'invalid' else str(len(jpeg))
                frame_id = 1 if mode == 'frozen' else n + 1
                head = f'--te0950frame\r\nContent-Type: image/jpeg\r\nContent-Length: {length}\r\nX-Frame-Id: {frame_id}\r\nX-Unknown: ignored\r\n\r\n'.encode()
                packet = head + jpeg + b'\r\n'
                if mode in ('oversized','invalid'): self.wfile.write(head); self.wfile.flush(); return
                if mode == 'disconnect': self.wfile.write(packet[:len(head)+17]); self.wfile.flush(); return
                if mode in ('fragmented','leased'):
                    for byte in head: self.wfile.write(bytes([byte])); self.wfile.flush()
                    for offset in range(0,len(jpeg)+2,257): self.wfile.write((jpeg+b'\r\n')[offset:offset+257])
                else: self.wfile.write(packet)
                self.wfile.flush(); time.sleep(.16)
        except (BrokenPipeError, ConnectionResetError, OSError): pass
        finally:
            with self.server.lock:
                if self.server.clients.get(client) is self.connection: del self.server.clients[client]
                if lease: self.server.leases.pop(lease,None)

if __name__ == '__main__':
    parser = argparse.ArgumentParser(); parser.add_argument('--port',type=int,default=18768)
    server = RelayServer(parser.parse_args().port)
    print('Loopback relay fixture ready', flush=True)
    try: server.serve_forever()
    except KeyboardInterrupt: pass
    finally: server.server_close()
