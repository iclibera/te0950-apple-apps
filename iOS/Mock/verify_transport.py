#!/usr/bin/env python3
"""Runs actual URLSession requests against an ephemeral authenticated local mock."""
import json
from pathlib import Path
import secrets
import subprocess
import sys
import threading
import tempfile
import ssl
from server import MockServer

root = Path(__file__).resolve().parents[1]
scratch = root.parents[1] / "work" / "swift-build"
subprocess.run(["swift", "build", "--scratch-path", str(scratch), "--product", "TransportProbe"], cwd=root, check=True)
key = secrets.token_urlsafe(32)
server = MockServer(0, key)
thread = threading.Thread(target=server.serve_forever, daemon=True)
thread.start()
temporary = tempfile.TemporaryDirectory(prefix="vision-tls-", dir=scratch.parent)
cert = Path(temporary.name) / "cert.pem"
private = Path(temporary.name) / "key.pem"
subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost",
                "-keyout", str(private), "-out", str(cert)], capture_output=True, check=True)
tls_server = MockServer(0, key)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(cert, private)
tls_server.socket = context.wrap_socket(tls_server.socket, server_side=True)
threading.Thread(target=tls_server.serve_forever, daemon=True).start()
try:
    result = subprocess.run([str(scratch / "debug/TransportProbe")],
                            input=json.dumps({"url": f"http://localhost:{server.server_port}", "key": key,
                                              "untrustedTLSURL": f"https://localhost:{tls_server.server_port}"}),
                            text=True, timeout=45)
    if tls_server.request_count != 0:
        raise SystemExit("FAIL: Untrusted TLS received an HTTP request")
    sys.exit(result.returncode)
finally:
    server.shutdown()
    server.server_close()
    tls_server.shutdown()
    tls_server.server_close()
    temporary.cleanup()
