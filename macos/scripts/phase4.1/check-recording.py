#!/usr/bin/env python3
"""Exercise only child processes owned by this test, each in a fresh local library."""
import argparse
import array
import ctypes
import fcntl
import json
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time
import uuid
import wave

root = Path(__file__).resolve().parents[2]
work = root / 'build/phase4.1'
exe = work / 'qa/check'
app = work / 'Goftar Studio.app/Contents/MacOS/GoftarStudio'
sandbox = ['/usr/bin/sandbox-exec', '-f', root / 'scripts/phase4/offline.sb']
fixtures = Path(os.environ.get('GOFTAR_FIXTURES', root.parent / 'web/tests/fixtures'))
results = []
parser = argparse.ArgumentParser()
parser.add_argument('--long', action='store_true', help='Also run accelerated live capture for two hours of fixture audio')
parser.add_argument('--refinement', action='store_true', help='Measure one hour of recovery, reprocessing and exports separately')
parser.add_argument('--sheet', action='store_true', help='Also capture the actual launch sheet in the isolated review app')
args = parser.parse_args()


def environment(folder):
    support = folder / 'gui-recording-تست local'
    support.mkdir()
    (support / 'disposable').touch()
    home = folder / 'Home'
    home.mkdir()
    return dict(PATH='/usr/bin:/bin:/usr/sbin:/sbin', HOME=str(home), CFFIXED_USER_HOME=str(home),
                GOFTAR_SUPPORT_DIR=str(support), TMPDIR=str(folder), GOFTAR_FIXTURE_DIR=str(fixtures),
                GOFTAR_TEST_MEDIA=str(root / 'build/phase4/fixtures'),
                GOFTAR_TEST_FA_WAV=str(fixtures / 'audio/fa-scientists.wav'))


def run(env, *params, timeout=100):
    proc = subprocess.run([*sandbox, exe, *params], env=env, text=True, capture_output=True, timeout=timeout)
    if proc.returncode != 0 or f'PASS {params[0]}' not in proc.stdout:
        raise RuntimeError(f'{params[0]} {proc.returncode} {proc.stdout[-600:]} {proc.stderr[-500:]}')
    return proc.stdout


def interrupt(env, stage, recovery):
    # The disposable child writes its own PID and number of submitted samples.
    # No process lookup, external signals or owner application references.
    proc = subprocess.Popen([*sandbox, exe, stage], env=env, text=True, stdout=subprocess.PIPE)
    line = proc.stdout.readline()
    assert line.startswith('READY '), (stage, line)
    _, pid, submitted = line.split()
    assert int(pid) == proc.pid and proc.poll() is None
    if stage == 'converting':
        deadline = time.monotonic() + 10
        while not any(f.stat().st_size > 44 for f in recovery.glob('*/.take-*.tmp')):
            assert time.monotonic() < deadline and proc.poll() is None
    proc.kill()
    assert proc.wait(timeout=10) == -signal.SIGKILL
    return int(submitted)


def wav_matches(path, expected, count):
    with wave.open(str(path), 'rb') as wav:
        assert (wav.getframerate(), wav.getnchannels(), wav.getsampwidth(), wav.getnframes()) == (16000, 1, 2, count)
        remaining = count
        while remaining:
            n = min(len(expected) // 2, remaining)
            assert wav.readframes(n) == expected[:n * 2]
            remaining -= n


def cleanup():
    with tempfile.TemporaryDirectory(dir=work, prefix='cleanup ') as path:
        folder = Path(path)
        env = environment(folder)
        root = Path(env['GOFTAR_SUPPORT_DIR']) / 'Recovery'
        root.mkdir()
        def journal(resolved=False):
            entry = root / (('.resolved-' if resolved else '') + str(uuid.uuid4()).upper())
            entry.mkdir()
            return entry
        empty, retired = journal(), journal(True)
        (empty / 'audio.f32').touch()
        (retired / 'audio.f32').write_bytes(b'retired audio')
        (retired / 'info.json').write_bytes(b'{}')
        target = folder / 'unrelated'
        target.write_bytes(b'keep')
        link = root / str(uuid.uuid4()).upper()
        link.symlink_to(folder)
        (journal() / 'audio.f32').symlink_to(target)
        (journal() / 'committed.jsonl').write_bytes(b'missing audio')
        (journal() / 'audio.f32').write_bytes(b'abc')
        for resolved in (False, True):
            foreign = journal(resolved)
            (foreign / 'audio.f32').touch()
            (foreign / 'unrelated.txt').write_bytes(b'keep')
            (foreign / '.take-unrelated.tmp').write_bytes(b'keep')
        kept = {p: p.read_bytes() for p in root.glob('*/*') if p.is_file() and p.parent not in (empty, retired)}
        run(env, 'unreadable')
        assert not empty.exists() and not retired.exists()
        assert link.is_symlink() and target.read_bytes() == b'keep'
        assert all(p.read_bytes() == data for p, data in kept.items())
        root.rename(folder / 'original recovery')
        outside = folder / 'other data'
        outside.mkdir()
        root.symlink_to(outside)
        sentinel = journal(True) / 'audio.f32'
        sentinel.write_bytes(b'other recording')
        run(env, 'unreadable')
        assert sentinel.read_bytes() == b'other recording'
        print('PASS cleanup, torn samples, missing audio and symlinks', flush=True)


def exercise(stage, actions, damage=None):
    with tempfile.TemporaryDirectory(dir=work, prefix='test recording ') as path:
        folder = Path(path)
        env = environment(folder)
        support = Path(env['GOFTAR_SUPPORT_DIR'])
        recovery = support / 'Recovery'
        if stage == 'failures':
            check = run(env, 'failures')
            print(check.strip(), flush=True)
            assert not list(recovery.iterdir())
            return
        sent = interrupt(env, stage, recovery)
        take, = recovery.iterdir()
        audio = take / 'audio.f32'
        count = audio.stat().st_size // 4
        lost = (sent - count) / 16000
        assert 0 <= lost <= (2 if stage == 'recording' else 0)
        if stage == 'converting':
            assert list(take.glob('.take-*.tmp'))
        if stage == 'stopping':
            # A different process holding the lease prevents a duplicate offer.
            with audio.open('rb') as locked:
                fcntl.flock(locked, fcntl.LOCK_EX | fcntl.LOCK_NB)
                run(env, 'empty')
                assert audio.exists()
        if damage == 'wav':
            with (take / 'final.wav').open('r+b') as out:
                out.seek(44 + 12_345)
                out.write(b'damaged PCM with the same byte count')
        elif damage == 'truncated':
            (take / 'final.wav').write_bytes(b'RIFF')
        elif damage == 'source':
            intact = (take / 'final.wav').read_bytes()
            with audio.open('r+b') as out:
                out.seek(65_536)
                out.write(b'\0' * 1024)
        elif damage == 'metadata':
            (take / 'info.json').write_bytes(b'{"version":')
        elif damage == 'log':
            (take / 'committed.jsonl').write_bytes(b'[{"type":"commit","words":[{"text":"x","start":1,"end":1e90}]}]\n')
        elif damage == 'format':
            metadata = take / 'info.json'
            metadata.write_text(json.dumps({**json.loads(metadata.read_text()), 'format': 'unknown'}))
        with audio.open('rb') as f:
            data = array.array('f', f.read(105600 * 4))
        expected = array.array('h', (int(ctypes.c_float(max(-1, min(1, x)) * 32767).value) for x in data)).tobytes()
        if stage == 'paused':
            # Simulate torn final writes to verify framing and log replay.
            with audio.open('ab') as stream:
                stream.write(b'abc')
            with (take / 'committed.jsonl').open('ab') as stream:
                stream.write(b'[{"type":"commit","words":[')
        for action in actions:
            if action == 'sheet':
                if args.sheet:
                    out = Path(tempfile.mkdtemp(prefix='recovery-ui-', dir=work))
                    subprocess.run([*sandbox, app, '--snapshot', out, '--snapshot-mode', 'phase4-recovery',
                                    '-ApplePersistenceIgnoreState', 'YES'], env=env, check=True, timeout=45)
                    assert (out / 'checks.json').is_file()
                    print('Native recovery sheet', out, flush=True)
                continue
            status = run(env, action)
            if action in ('recover', 'fallback', 'reprocess', 'export', 'later', 'discard', 'cancel'):
                assert f'AUDIO {count} WORDS' in status, status
            if action in ('later', 'export', 'cancel', 'conflict', 'unreadable', 'protected', 'bad-log', 'full'):
                assert audio.stat().st_size // 4 == count
            if action == 'full':
                assert not list(folder.rglob('.take-*.tmp')) and not (take / 'final.wav').exists()
            if action == 'protected':
                assert b'damaged PCM' in (take / 'final.wav').read_bytes()
                saved, = (support / 'media').glob('take-*.wav')
                assert saved.samefile(take / 'final.wav')
            if damage == 'source':
                assert (take / 'final.wav').read_bytes() == intact
                saved, = (support / 'media').glob('take-*.wav')
                assert saved.samefile(take / 'final.wav')
            if action == 'export':
                wav_matches(folder / 'Recovered.wav', expected, count)
            if action in ('saved', 'empty'):
                assert not list(recovery.iterdir())
                outputs = list((support / 'media').glob('take-*.wav'))
                assert len(outputs) == (1 if action == 'saved' else 0)
                for output in outputs:
                    wav_matches(output, expected, count)
        results.append(dict(stage=stage, damage=damage, actions=[a for a in actions if a != 'sheet' or args.sheet],
                            submitted=sent, recovered=count, lostSeconds=lost))
        print(stage, damage or '', 'lost', lost, 'seconds', ' '.join(results[-1]['actions']), flush=True)


if args.refinement:
    with tempfile.TemporaryDirectory(dir=work, prefix='refinement ') as path:
        output = work / 'refinement-3600.json'
        print(run(environment(Path(path)), 'refinement', output, timeout=5400), flush=True)
        baseline = work / 'baseline/speech-3600.json'
        if baseline.exists():
            assert json.loads(output.read_text())['wavSHA256'] == json.loads(baseline.read_text())['wavSHA256']
    if not args.long and not args.sheet:
        raise SystemExit(0)

cleanup()
exercise('failures', [])
exercise('recording', ['sheet', 'later', 'export', 'recover', 'saved'])
exercise('paused', ['full', 'export', 'recover', 'saved'])
exercise('stopping', ['recover', 'saved'])
exercise('converting', ['recover', 'saved'])
exercise('completed', ['export', 'discard', 'empty'])
exercise('completed', ['conflict'])
exercise('committed', ['saved'])
exercise('completed', ['recover', 'saved'], 'wav')
exercise('completed', ['recover', 'saved'], 'truncated')
exercise('completed', ['unreadable'], 'source')
exercise('committed', ['protected', 'export'], 'wav')
exercise('paused', ['fallback', 'saved'], 'metadata')
exercise('paused', ['bad-log', 'export', 'reprocess', 'saved'], 'log')
exercise('paused', ['unreadable'], 'format')
exercise('auto', ['cancel', 'reprocess', 'saved'])
(work / 'recovery-results.json').write_text(json.dumps(results, indent=2) + '\n')

if args.long:
    for stage, seconds in [('silence', '3600'), ('gap', '180'), ('speech', '3600')]:
        with tempfile.TemporaryDirectory(dir=work, prefix='measure ') as path:
            output = work / f'{stage}-{seconds}.json'
            print(run(environment(Path(path)), stage, seconds, output, timeout=5400), flush=True)
            original = work / 'baseline' / output.name
            if original.exists():
                before = json.loads(original.read_text())
                after = json.loads(output.read_text())
                for key in ('wavSHA256', 'wordsSHA256', 'duration'):
                    assert before[key] == after[key], (stage, key)
print('All recording checks passed')
