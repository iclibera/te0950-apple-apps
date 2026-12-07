#!/usr/bin/env python3
"""Verify the private offline cache, then rebase only its workspace-state path."""
import hashlib,json,os,sys,subprocess
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];cache=Path(sys.argv[1]).resolve()
for row in json.loads((ROOT/'pins/offline-cache-members.json').read_text()):
    p=cache/row['path']
    if 'link' in row:assert p.is_symlink() and os.readlink(p)==row['link'],row['path']
    else:
        data=p.read_bytes();assert len(data)==row['bytes'] and hashlib.sha256(data).hexdigest()==row['sha256'],row['path']
state=cache/'workspace-state.json';d=json.loads(state.read_text())
assert d['object']['artifacts'][0]['path'].startswith('__OFFLINE_CACHE__/')
d['object']['artifacts'][0]['path']=str(cache/'artifacts/webrtc/WebRTC/WebRTC.xcframework')
state.write_text(json.dumps(d,indent=2)+'\n')
revision=subprocess.check_output(['git','-C',str(cache/'checkouts/WebRTC'),'rev-parse','HEAD'],text=True).strip()
assert revision==json.loads((ROOT/'pins/dependency.json').read_text())['revision']
assert not list(cache.rglob('alternates'))
print('PASS: every cache member and pinned revision; portable state rebased in restored copy')
