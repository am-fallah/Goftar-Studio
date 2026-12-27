#!/usr/bin/env python3
"""Exercise the actual shared decoder in restricted children. Write only aggregate results."""
import json, os, subprocess, tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[2]
work = root / 'build/phase4'
fixtures = work / 'fixtures'
original = root.parent / 'web/tests/fixtures'
bench = root / 'native/.build/release/goftar-bench'
command = ['/usr/bin/sandbox-exec', '-f', root / 'scripts/phase4/offline.sb', bench]
session = tempfile.TemporaryDirectory(dir=work, prefix='media-check-')
support = Path(session.name)
env = dict(PATH='/usr/bin:/bin', HOME=str(support), CFFIXED_USER_HOME=str(support),
           GOFTAR_SUPPORT_DIR=str(support), TMPDIR=str(support))
def call(*args):
    return json.loads(subprocess.check_output([*command, *args], env=env, cwd=root, timeout=120))
assert sorted(call('store','provision')['installed']) == ['en-ru-uk','fa']
rows = []
def check(source, *, label=None, language='fa', stream=None, fail=False, cancel=False, duration=None, native=None):
    f = fixtures / source
    args = ['decode','--input',f]
    if stream is not None: args.extend(['--stream',str(stream)])
    if cancel: args.extend(['--cancel-decode-ms','45'])
    if language and not fail: args.extend(['--transcribe-as',language])
    data = call(*args)
    expected = data['ok'] != fail
    if not fail:
        expected &= data['samples'] > 0 and data['audioSec'] > 0
        if language: expected &= data['words'] > 0
        if duration: expected &= abs(data['audioSec'] - duration) < .20
        if native is not None: expected &= data['usedFFmpeg'] != native
        if stream is not None: expected &= data['streamIndex'] == stream
    if cancel: expected &= data.get('error') == 'Cancelled'
    codec = next((s['codec'] for s in data['streams'] if s['id'] == data.get('streamIndex')),None)
    result = dict(case=label or f.name, match=bool(expected), decoded=data['ok'], codec=codec,
                  track=data.get('streamIndex'), tracks=len(data['streams']),
                  reader=('bundled' if data.get('usedFFmpeg') else 'native') if data['ok'] else None,
                  duration=round(data.get('audioSec',0),4), ms=round(data['decodeMs'],1),
                  words=data.get('words'), start=data.get('firstStart'), error=data.get('error'))
    if language is None and data['ok']: result['peakRSSMiB']=round(data['peakRSSMB'],1)
    rows.append(result)
    print(result, flush=True)
    return data

for name in ['audio/fa-scientists.wav','generated/fa-scientists.pcm16.wav','generated/video-fa.mp4']:
    check(original / name, native=True, duration=6.6)
check(original / 'audio/en-islands.wav', language='en', native=True, duration=4.44)
for file in sorted(fixtures.glob('speech.*')):
    check(file,duration=6.6)
for file in sorted(fixtures.iterdir()):
    if file.name.startswith(('speech.', 'bilingual.', 'delayed.', 'hour.', 'empty.', 'malformed.', 'truncated.', 'video-only.')): continue
    check(file,duration=6.6)
for ext in ('mkv','mp4'):
    name = 'bilingual.' + ext
    fa = check(name, stream=1, native=ext=='mp4', duration=6.6)
    en = check(name, stream=2, native=ext=='mp4', language='en', duration=4.44)
    assert fa.get('textSHA256') != en.get('textSHA256')
    delayed = check('delayed.' + ext, duration=7.85)
    rows[-1]['match'] &= delayed.get('firstStart',0) >= 1.15
    check(name, label=ext+'-unknown-track', stream=55, fail=True)
for name in ['empty.mov','malformed.mkv','truncated.mkv','video-only.mkv']:
    check(name, fail=True)
for ext in ('mkv','m4a'):
    name = 'hour.' + ext
    check(name, label=ext+'-cancel', cancel=True, fail=True)
    check(name, label=ext+'-retry-1hour', duration=3600, language=None, native=ext=='m4a')
assert not list(support.rglob('Goftar-??????'))
session.cleanup()
report = dict(passed=sum(r['match'] for r in rows),total=len(rows),unlinkedScratchResidue=0,rows=rows)
(work / 'media.json').write_text(json.dumps(report,indent=2,ensure_ascii=False)+'\n')
assert report['passed']==report['total'], [r['case'] for r in rows if not r['match']]
