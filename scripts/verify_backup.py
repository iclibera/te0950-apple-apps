#!/usr/bin/env python3
"""Verify exact source and private release assets without credentials or hardware."""
import hashlib, json, sys, tarfile, zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sha=lambda b:hashlib.sha256(b).hexdigest()
for folder,rows in json.loads((ROOT/'pins/source-members.json').read_text()).items():
    for row in rows:
        p=ROOT/folder/row['path'];raw=p.read_bytes()
        assert len(raw)==row['bytes'] and sha(raw)==row['sha256'],row['path']
assets=Path(sys.argv[1]).resolve() if len(sys.argv)>1 else ROOT/'payloads'
for row in json.loads((ROOT/'pins/release-assets.json').read_text()):
    p=assets/row['name'];raw=p.read_bytes()
    assert len(raw)==row['bytes'] and sha(raw)==row['sha256'],row['name']
    if p.suffix=='.zip':
        with zipfile.ZipFile(p) as z:
            assert z.testzip() is None
            actual={i.filename for i in z.infolist() if not i.is_dir()}
            assert actual=={x['path'] for x in row['members']}
            for member in row['members']:
                data=z.read(member['path'])
                assert len(data)==member['bytes'] and sha(data)==member['sha256'],member['path']
    else:
        with tarfile.open(p) as t:
            actual={m.name.removeprefix('SourcePackages/'):m for m in t.getmembers() if not m.isdir()}
            assert set(actual)=={x['path'] for x in row['members']}
            for member in t.getmembers():
                assert not member.name.startswith('/') and '..' not in Path(member.name).parts
                if member.issym():assert not member.linkname.startswith('/')
            for member in row['members']:
                info=actual[member['path']]
                if 'link' in member:assert info.issym() and info.linkname==member['link']
                else:
                    data=t.extractfile(info).read()
                    assert len(data)==member['bytes'] and sha(data)==member['sha256'],member['path']
print('PASS: exact source pins, all archive members, asset sizes and SHA256')
