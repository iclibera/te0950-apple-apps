#!/usr/bin/env python3
"""Loopback-only real H264/DTLS mock using the pinned backend gateway and MOCK JPEGs.
No board, real CLIENT key, camera capture, microphone, or recognition is accessed.
The one-use fixture credential is generated inside Simulator, transferred in a local
Authorization header, held in RAM here, and saved only in Simulator Keychain.
"""
import argparse
import asyncio
import hmac
import importlib.util
import json
import io
import time
from av import VideoFrame
from PIL import Image
import logging
from pathlib import Path
import re
import sys
import threading
import uuid
from aiohttp import web
from server import MockServer

logging.disable(logging.CRITICAL)
source = Path(__file__).parent / 'vendor/gateway_e52fad7.py'
spec = importlib.util.spec_from_file_location('mock_pinned_gateway', source)
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)

# The real pinned gateway intentionally accepts only its current 1280x720 board
# export. Relax ONLY this fixture decoder to exercise the client's future dynamic
# dimensions. The vendor file and running Windows gateway are unchanged.
def fixture_decode(jpeg):
    with Image.open(io.BytesIO(jpeg)) as image:
        if image.width * image.height > 16_777_216: raise ValueError("Mock image bound")
        return VideoFrame.from_image(image.convert("RGB"))
module.decode = fixture_decode

class HeldResolutionFrames(list):
    def __init__(self, frames, relay): super().__init__(frames); self.relay=relay
    def __getitem__(self, index):
        if self.relay.mode == "resolution": index=int((time.monotonic()-self.relay.changed_at)//2)%3
        return super().__getitem__(index)

async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--port',type=int,default=18767)
    parser.add_argument('--short-leases',action='store_true')
    args = parser.parse_args()
    if args.short_leases:
        module.LEASE_SECONDS=30
        module.SESSION_SECONDS=90
    key = str(uuid.uuid4()) # Never emitted, stored, or passed as a process argument.
    relay = MockServer(0, key)
    relay.frames=HeldResolutionFrames(relay.frames,relay)
    relay.set_mode('live')
    threading.Thread(target=relay.serve_forever,daemon=True).start()
    gateway = module.Gateway(key, upstream=f'http://127.0.0.1:{relay.server_port}')
    app = gateway.app()
    mode = 'live'
    bootstrapped = False
    api_requests = 0
    offers = 0
    deletes = 0
    keepalives = 0
    peak_sessions = 0

    @web.middleware
    async def harness(request, handler):
        nonlocal bootstrapped, mode, api_requests, offers, deletes, keepalives, peak_sessions
        if request.path == "/__mock/stats":
            return web.json_response({"mock":True,"sessions":len(gateway.peers),"api_requests":api_requests,"offers":offers,"deletes":deletes,"keepalives":keepalives,"peak_sessions":peak_sessions})
        if request.path == "/__mock/mode" and request.method == "POST":
            if request.content_length is None or request.content_length > 1024: return web.Response(status=400)
            command = await request.json()
            mode = command["mode"]
            if command.get("reset"):
                offers=0; deletes=0; keepalives=0; peak_sessions=0
                for session in list(gateway.peers): await gateway.close_peer(session)
                gateway.offers.clear()
            relay.set_mode(mode if mode in {"live","resolution","stale","offline","frozen","stall","disconnect"} else "live")
            return web.json_response({"mock":True})
        if request.path == '/__mock/bootstrap' and request.method == 'POST':
            if bootstrapped or gateway.peers: return web.json_response({'error':'already_seeded'},status=409)
            value = request.headers.get('Authorization','')
            if not re.fullmatch(r'Bearer [0-9A-Fa-f-]{36}',value): return web.json_response({'error':'fixture_seed_required'},status=400)
            token=value[7:]
            relay.key=token
            gateway.expected=value.encode()
            gateway.headers['Authorization']=value
            bootstrapped=True
            return web.json_response({'mock':True})
        if request.headers.get('User-Agent') != 'TE0950-Vision/1.0':
            return web.Response(text='Mock edge: app identity required',status=403,content_type='text/html')
        if request.path.startswith('/api/v1/vision/'):
            api_requests += 1
            actual=request.headers.get('Authorization','').encode()
            if not hmac.compare_digest(actual,gateway.expected): return module.failure(401,'unauthorized')
            if mode in {'auth401','auth403'}: return module.failure(int(mode[-3:]),'mock_rejection')
            if mode == 'edge403': return web.Response(text='Mock public edge denial',status=403,content_type='text/html')
        response=await handler(request)
        if response.status == 200 and request.path == module.SESSIONS and request.method == "POST": offers += 1
        if response.status in {200,204,404} and request.method == "DELETE": deletes += 1
        if response.status == 200 and request.path.endswith("/keepalive"): keepalives += 1
        peak_sessions=max(peak_sessions,len(gateway.peers))
        if mode == 'null-metrics' and request.path == module.STATE and response.status == 200:
            value=json.loads(response.body)
            for name in ['camera_fps','yolo_hz','stream_fps','temperature_c','frame_age_ms']: value[name]=None
            return web.json_response(value)
        return response

    app.middlewares.insert(0,harness)
    runner=web.AppRunner(app,access_log=None)
    await runner.setup()
    await web.TCPSite(runner,'127.0.0.1',args.port).start()
    print(f'MOCK ONLY: direct H264 signaling on http://localhost:{args.port}',flush=True)
    print('Modes: live, resolution, stale, offline, frozen, stall, disconnect, null-metrics, auth401, auth403, edge403, quit',flush=True)
    try:
        while True:
            line=await asyncio.to_thread(sys.stdin.readline)
            if not line: break
            command=line.strip()
            if command == 'quit': break
            if command not in {'live','resolution','stale','offline','frozen','stall','disconnect','null-metrics','auth401','auth403','edge403'}:
                print('Unknown mock mode',flush=True);continue
            mode=command
            relay.set_mode(command if command in {'live','resolution','stale','offline','frozen','stall','disconnect'} else 'live')
            print('MOCK mode='+command,flush=True)
    finally:
        await runner.cleanup()
        await asyncio.to_thread(relay.shutdown)
        relay.server_close()

if __name__ == '__main__':
    try: asyncio.run(main())
    except KeyboardInterrupt: pass
