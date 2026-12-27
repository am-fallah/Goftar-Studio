#!/usr/bin/env python3
"""Materialize only the upstream inputs used by the selected edition."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / 'web'
MAC = ROOT / 'macos'
LOCK = json.loads((WEB / 'upstream/tinyasr.lock.json').read_text())
BASE = f"https://raw.githubusercontent.com/dkaraush/tinyasr/{LOCK['revision']}"
FFMPEG = 'ffmpeg-9.1.tar.xz'
FFMPEG_SHA = '1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433'


def digest(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            h.update(chunk)
    return h.hexdigest()


def fetch(target, expected, url, local=None):
    if target.resolve() != target:
        raise ValueError(f'Unexpected symlink in {target}')
    if target.exists():
        if target.is_file() and digest(target) == expected:
            return
        raise ValueError(f'Checksum mismatch for {target}. Move it aside before retrying.')
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        part = Path(temp) / 'download'
        if local and local.is_file() and digest(local) == expected:
            shutil.copyfile(local, part)
        else:
            subprocess.run(['curl', '-q', '--fail', '--location', '--silent', '--show-error',
                            '--proto', '=https', '--retry', '3', '--connect-timeout', '20',
                            '--max-time', '300', '--output', part, url], check=True)
        if digest(part) != expected:
            raise ValueError(f'Checksum mismatch for {url}')
        part.replace(target)


def sync(edition):
    web = WEB / 'vendor/tinyasr'
    mac = MAC / 'vendor/tinyasr-src'
    dest, cache = (web, mac) if edition == 'web' else (mac, web)
    entries = [(p, h) for p, h in LOCK['files'].items()
               if edition == 'web' or not p.startswith('web/')]

    def materialize(item):
        name, sha = item
        fetch(dest / name, sha, f'{BASE}/{name}', cache / name)
        if name == 'web/build.sh':
            (dest / name).chmod(0o755)
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(materialize, entries))
    print(f"{edition}: verified {len(entries)} TinyASR inputs at {LOCK['revision']}", flush=True)
    if edition == 'web':
        subprocess.run(['node', 'scripts/sync-upstream.mjs', '--from', dest], cwd=WEB, check=True)
        subprocess.run(['node', 'scripts/verify-assets.mjs'], cwd=WEB, check=True)
    else:
        fetch(MAC / 'ThirdParty/FFmpeg' / FFMPEG, FFMPEG_SHA, f'https://ffmpeg.org/releases/{FFMPEG}')
        print(f'macos: verified {FFMPEG}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('edition', choices=['web', 'macos', 'all'], default='all', nargs='?')
    args = parser.parse_args()
    if args.edition in ('web', 'all'):
        if not (WEB / 'node_modules/@ffmpeg/core/package.json').is_file():
            parser.error('Run npm ci in web/ first.')
        sync('web')
    if args.edition in ('macos', 'all'):
        sync('macos')
