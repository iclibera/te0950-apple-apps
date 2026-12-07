"""Vision-only HTTPS signaling origin. Video uses direct DTLS/SRTP, never Tunnel.

No Cloudflare paid media products, TURN credentials, board writes or JTAG access.
The existing LAN relay and its camera/YOLO supervisor remain independent owners.
"""
from __future__ import annotations

import asyncio
from collections import deque
from dataclasses import dataclass
from fractions import Fraction
import hmac
import io
import json
import re
import time
import uuid

import aiohttp
from aiohttp import web
from aiortc import RTCConfiguration, RTCIceServer, RTCPeerConnection
from aiortc import RTCRtpSender, RTCSessionDescription, VideoStreamTrack
from aiortc.mediastreams import MediaStreamError
from aiortc.sdp import SessionDescription
from av import VideoFrame
from PIL import Image

STUN = 'stun:stun.cloudflare.com:3478'
MAX_JSON = 65536
MAX_JPEG = 4 * 1024 * 1024
MAX_PEERS = 2
LEASE_SECONDS = 75
SESSION_SECONDS = 1800
STATE = '/api/v1/vision/state'
MEDIA = '/api/v1/vision/media'
SESSIONS = '/api/v1/vision/webrtc/sessions'
SESSION_RE = re.compile(re.escape(SESSIONS) + r'/([0-9a-f-]{36})(/keepalive)?')


def failure(status, code):
    return web.json_response({'error': {'code': code}}, status=status)


async def bounded_json(response):
    if response.status != 200 or response.content_type != 'application/json':
        raise ValueError('Unusable local relay response')
    raw = await response.content.read(MAX_JSON + 1)
    # StreamReader.read can return a partial body; readexactly is unsuitable for
    # chunked JSON, so aggregate up to the bound and demand actual EOF.
    while not response.content.at_eof() and len(raw) <= MAX_JSON:
        raw += await response.content.read(MAX_JSON + 1 - len(raw))
    if len(raw) > MAX_JSON:
        raise ValueError('Local response exceeds bound')
    value = json.loads(raw)
    if not isinstance(value, dict):
        raise ValueError('Local state is not an object')
    return value


class Source:
    """One loopback MJPEG reader, one latest JPEG, no queued historical video."""
    def __init__(self, owner):
        self.owner = owner
        self.condition = asyncio.Condition()
        self.sequence = 0
        self.jpeg = None
        self.received = 0.0
        self.task = None

    def start(self):
        if self.task is None:
            self.task = asyncio.create_task(self.run())

    async def close(self):
        task, self.task = self.task, None
        if task:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)
        async with self.condition:
            self.jpeg = None
            self.received = 0.0
            self.condition.notify_all()

    async def run(self):
        while True:
            try:
                async with self.owner.http.get(
                    self.owner.upstream + '/api/v1/vision/stream.mjpeg',
                    headers=self.owner.headers, allow_redirects=False,
                    timeout=aiohttp.ClientTimeout(total=None, connect=3, sock_read=4),
                ) as response:
                    if response.status != 200 or response.headers.get('Content-Type') != 'multipart/x-mixed-replace; boundary=te0950frame':
                        raise ValueError('Local stream unavailable')
                    while True:
                        if await response.content.readline() != b'--te0950frame\r\n':
                            raise ValueError('Invalid local frame boundary')
                        headers, extent = {}, 0
                        while True:
                            line = await response.content.readline()
                            extent += len(line)
                            if not line or extent > 4096:
                                raise ValueError('Invalid local frame headers')
                            if line == b'\r\n':
                                break
                            name, value = line.decode('ascii').strip().split(':', 1)
                            name = name.lower()
                            if name in headers:
                                raise ValueError('Duplicate local header')
                            headers[name] = value.strip()
                        size = int(headers['content-length'])
                        if not 0 < size <= MAX_JPEG or headers.get('content-type') != 'image/jpeg':
                            raise ValueError('Invalid local frame extent')
                        jpeg = await response.content.readexactly(size)
                        if await response.content.readexactly(2) != b'\r\n':
                            raise ValueError('Invalid local frame terminator')
                        async with self.condition:
                            self.sequence += 1
                            self.jpeg, self.received = jpeg, time.monotonic()
                            self.condition.notify_all()
            except asyncio.CancelledError:
                raise
            except (OSError, ValueError, KeyError, UnicodeError, aiohttp.ClientError, asyncio.TimeoutError, asyncio.IncompleteReadError):
                # Old images are invalid immediately after source failure.
                async with self.condition:
                    self.jpeg = None
                    self.condition.notify_all()
                await asyncio.sleep(.5)

    async def next(self, sequence):
        async with self.condition:
            try:
                await asyncio.wait_for(self.condition.wait_for(
                    lambda: self.jpeg is not None and self.sequence != sequence), 3)
            except asyncio.TimeoutError:
                raise MediaStreamError from None
            if time.monotonic() - self.received > 3:
                raise MediaStreamError
            return self.sequence, self.jpeg, self.received


def decode(jpeg):
    with Image.open(io.BytesIO(jpeg)) as image:
        if image.size != (1280, 720):
            raise ValueError('Unexpected source resolution')
        return VideoFrame.from_image(image.convert('RGB'))


class Track(VideoStreamTrack):
    def __init__(self, source):
        super().__init__()
        self.source, self.sequence = source, -1
        self.origin, self.last_pts = time.monotonic(), -1

    async def recv(self):
        if self.readyState != 'live':
            raise MediaStreamError
        sequence, jpeg, received = await self.source.next(self.sequence)
        try:
            frame = await asyncio.to_thread(decode, jpeg)
        except (OSError, ValueError):
            raise MediaStreamError from None
        self.sequence = sequence
        frame.pts = max(self.last_pts + 1, round((received - self.origin) * 90000), 0)
        self.last_pts, frame.time_base = frame.pts, Fraction(1, 90000)
        return frame


@dataclass
class Peer:
    pc: RTCPeerConnection
    track: Track
    born: float
    lease: float
    closing: asyncio.Task | None = None


class Gateway:
    def __init__(self, client_key, upstream='http://127.0.0.1:8766', ice_servers=None):
        # Test fixtures may supply an alternate loopback port, never a remote URL.
        if not re.fullmatch(r'http://127\.0\.0\.1:[0-9]{1,5}', upstream):
            raise ValueError('Upstream must be fixed loopback')
        if not isinstance(client_key, str) or len(client_key) < 20:
            raise ValueError('Missing existing CLIENT key')
        self.expected = ('Bearer ' + client_key).encode()
        self.headers = {'Authorization': 'Bearer ' + client_key}
        self.upstream = upstream
        self.ice = [RTCIceServer(urls=STUN)] if ice_servers is None else ice_servers
        self.peers, self.offers = {}, deque()
        self.active = 0
        self.http = None
        self.source = Source(self)
        self.reaper = None

    async def state(self):
        async with self.http.get(self.upstream + STATE, headers=self.headers, allow_redirects=False) as response:
            state = await bounded_json(response)
        if state.get('schema') != 'te0950.vision-state.v1' or type(state.get('online')) is not bool:
            raise ValueError('Invalid local vision schema')
        return state

    async def close_peer(self, key):
        peer = self.peers.get(key)
        if peer is None:
            return
        if peer.closing is None:
            peer.closing = asyncio.create_task(self._close_peer(key, peer))
        # Closing remains counted against capacity, and an abandoned HTTP call
        # cannot cancel transport cleanup. Shutdown awaits these tracked tasks.
        await asyncio.shield(peer.closing)

    async def _close_peer(self, key, peer):
        peer.track.stop()
        await peer.pc.close()
        self.peers.pop(key, None)
        if not self.peers:
            await self.source.close()

    async def reap(self):
        while True:
            await asyncio.sleep(1)
            now = time.monotonic()
            for key, peer in list(self.peers.items()):
                stale_source = self.source.received and now - self.source.received > 5
                if now > peer.lease or now - peer.born > SESSION_SECONDS or peer.pc.connectionState in ('closed', 'failed') or (peer.pc.connectionState != 'connected' and now - peer.born > 30) or stale_source:
                    await self.close_peer(key)

    async def start(self, app):
        self.http = aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=3), trust_env=False)
        self.reaper = asyncio.create_task(self.reap())

    async def stop(self, app):
        self.reaper.cancel()
        await asyncio.gather(self.reaper, return_exceptions=True)
        for key in list(self.peers):
            await self.close_peer(key)
        await self.source.close()
        await self.http.close()

    async def offer(self, body):
        if not isinstance(body, dict) or set(body) != {'type', 'sdp'} or body.get('type') != 'offer' or not isinstance(body.get('sdp'), str) or len(body['sdp'].encode()) > 49152:
            return failure(400, 'invalid_offer')
        try:
            sdp = SessionDescription.parse(body['sdp'])
            if len(sdp.media) != 1 or sdp.media[0].kind != 'video' or sdp.media[0].direction != 'recvonly' or len(sdp.media[0].ice_candidates) > 32 or not sdp.media[0].ice_candidates or not sdp.media[0].dtls.fingerprints:
                return failure(400, 'receive_only_video_required')
        except (ValueError, IndexError, AttributeError, AssertionError):
            return failure(400, 'invalid_sdp')
        now = time.monotonic()
        while self.offers and now - self.offers[0] > 60:
            self.offers.popleft()
        if len(self.peers) >= MAX_PEERS or len(self.offers) >= 6:
            return failure(429, 'viewer_capacity')
        self.offers.append(now)
        # No await between capacity check and reservation.
        pc = RTCPeerConnection(RTCConfiguration(iceServers=self.ice))
        track = Track(self.source)
        key = str(uuid.uuid4())
        self.peers[key] = Peer(pc, track, now, now + LEASE_SECONDS)
        completed = False
        try:
            state = await self.state()
            if not state['online']:
                return failure(503, 'board_video_stale')
            async with asyncio.timeout(20):
                await pc.setRemoteDescription(RTCSessionDescription(sdp=body['sdp'], type='offer'))
                pc.addTrack(track)
                transceiver = pc.getTransceivers()[0]
                h264 = [c for c in RTCRtpSender.getCapabilities('video').codecs if c.mimeType.lower() == 'video/h264']
                transceiver.setCodecPreferences(h264)
                await pc.setLocalDescription(await pc.createAnswer())
            self.source.start()
            completed = True
            return web.json_response(dict(schema='te0950.webrtc-answer.v1', session_id=key,
                type=pc.localDescription.type, sdp=pc.localDescription.sdp,
                lease_seconds=LEASE_SECONDS, max_session_seconds=SESSION_SECONDS))
        except (OSError, ValueError, aiohttp.ClientError, asyncio.TimeoutError):
            return failure(502, 'webrtc_negotiation_failed')
        finally:
            # Also releases a reservation when the HTTPS caller disconnects.
            if not completed:
                await self.close_peer(key)

    async def handle(self, request):
        path, method = request.raw_path, request.method
        if request.query_string or '%' in path or '\\' in path:
            return failure(400, 'canonical_path_required')
        if sum(len(k) + len(v) for k, v in request.raw_headers) > 16384:
            return failure(431, 'headers_too_large')
        if len(request.headers.getall('Authorization', [])) > 1:
            return failure(400, 'duplicate_authorization')
        match = SESSION_RE.fullmatch(path)
        if path not in ('/health', STATE, MEDIA, SESSIONS, '/api/v1/vision/stream.mjpeg') and not match:
            return failure(403, 'route_not_exposed')
        if path == '/health' and method == 'GET':
            return web.json_response(dict(service='te0950-vision', api_version=1))
        if not hmac.compare_digest(request.headers.get('Authorization', '').encode(), self.expected):
            return failure(401, 'unauthorized')
        if method in ('GET', 'DELETE') and (request.content_length not in (None, 0) or 'Transfer-Encoding' in request.headers):
            return failure(400, 'unexpected_body')
        if method == 'GET' and path == STATE:
            try:
                return web.json_response(await self.state())
            except (OSError, ValueError, aiohttp.ClientError, asyncio.TimeoutError):
                return failure(502, 'local_vision_unavailable')
        if method == 'GET' and path == MEDIA:
            return web.json_response(dict(schema='te0950.vision-media.v1', transport='webrtc-direct',
                offer_path=SESSIONS, ice_servers=[dict(urls=[STUN])], video_codec='H264',
                max_viewers=MAX_PEERS, keepalive_seconds=20, lease_seconds=LEASE_SECONDS,
                max_session_seconds=SESSION_SECONDS, paid_relay=False,
                limitation='Direct connectivity required; restrictive NAT/firewall networks may fail.'))
        if method == 'GET' and path == '/api/v1/vision/stream.mjpeg':
            return failure(409, 'use_webrtc_direct')
        if method == 'POST':
            if path != SESSIONS and not (match and match[2]):
                return failure(405, 'method_not_allowed')
            if request.content_type != 'application/json':
                return failure(415, 'json_required')
            try:
                async with asyncio.timeout(5):
                    body = await request.json()
            except (ValueError, UnicodeError, asyncio.TimeoutError):
                return failure(400, 'invalid_json')
            if path == SESSIONS:
                return await self.offer(body)
            if body != {}:
                return failure(400, 'empty_object_required')
            peer = self.peers.get(match[1])
            if peer is None:
                return failure(404, 'session_expired')
            peer.lease = time.monotonic() + LEASE_SECONDS
            return web.json_response(dict(connection_state=peer.pc.connectionState, ice_state=peer.pc.iceConnectionState))
        if method == 'DELETE' and match and not match[2]:
            await self.close_peer(match[1])
            return web.json_response(dict(closed=True))
        return failure(405, 'method_not_allowed')

    def app(self):
        @web.middleware
        async def boundary(request, handler):
            if self.active >= 16:
                response = failure(429, 'request_capacity')
            else:
                self.active += 1
                try:
                    response = await handler(request)
                except web.HTTPRequestEntityTooLarge:
                    response = failure(413, 'body_too_large')
                except asyncio.CancelledError:
                    raise
                except Exception:
                    # Never echo exceptions, request headers, tokens or SDP.
                    response = failure(500, 'gateway_failure')
                finally:
                    self.active -= 1
            response.headers.update({'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'})
            return response

        app = web.Application(middlewares=[boundary], client_max_size=MAX_JSON)
        app.router.add_route('*', '/{tail:.*}', self.handle)
        app.on_startup.append(self.start)
        app.on_cleanup.append(self.stop)
        return app
