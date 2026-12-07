#!/usr/bin/env python3
"""Fresh in-memory mock credential; no real CLIENT credential is accessed or saved."""
import json
from pathlib import Path
import subprocess
import sys
import threading
import uuid
from direct_server import Server
root = Path(__file__).resolve().parents[1]
scratch = root.parents[1] / "work/direct-probe-build"
subprocess.run(["swift", "build", "--package-path", str(root), "--scratch-path", str(scratch), "--product", "DirectProbe"], check=True, stdout=subprocess.DEVNULL)
key = str(uuid.uuid4())
server = Server(key)
threading.Thread(target=server.serve_forever, daemon=True).start()
try:
    result = subprocess.run([str(scratch / "debug/DirectProbe")], input=json.dumps(dict(url=f"http://localhost:{server.server_port}", key=key)), text=True, timeout=30)
    assert not server.bad_identity, "App identity/authentication contract failed"
    assert server.redirect_hits == 0, "Redirect followed"
    assert not server.bad_client_header, "Client instance header invalid or sent beyond offers"
    assert not server.bad_continuity_header, "Continuity header missing or sent beyond opted-in offers"
    assert server.legacy_offers == 6, "Pre-advertisement/legacy/disabled/failed-refresh offers were not exercised"
    assert len(server.client_ids) >= 3 and len(set(server.client_ids)) == 1, "Offers did not reuse one canonical instance"
    assert server.events.count("DELETE") == 10, "Known sessions not cleaned"
    sys.exit(result.returncode)
finally:
    server.shutdown(); server.server_close()
