#!/usr/bin/env python3
"""Check tracked inputs and local documentation without downloading dependencies."""
import hashlib
import json
from pathlib import Path
import re
import subprocess
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
WEB = ROOT / 'web'
MAC = ROOT / 'macos'
RES = MAC / 'native/Resources'
KIT = MAC / 'native/Sources/GoftarKit/Resources'


def require(valid, msg):
    if not valid:
        raise SystemExit(f'Check failed: {msg}')


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read(path):
    return json.loads(path.read_text(encoding='utf-8'))


def tracked():
    listing = subprocess.check_output(['git', 'ls-files', '-sz'], cwd=ROOT)
    files = set()
    for entry in listing.split(b'\0'):
        if not entry:
            continue
        header, name = entry.decode().split('\t', 1)
        p = ROOT / name
        require(header.split()[0] in ('100644', '100755'), name)
        require(p.is_file() and p.resolve() == p, name)
        require(p.stat().st_size < 5 * 1024 * 1024, f'large object {name}')
        require(not re.search(r'(^|/)(node_modules|dist|build|release|vendor|\.build|test-results|'
                              r'playwright-report|\.env[^/]*|\.DS_Store)(/|$)', name), name)
        require(p.suffix.lower() not in {'.dmg', '.sqlite', '.mp4', '.mov', '.mkv', '.mp3',
                                        '.m4a', '.gz', '.wasm', '.key', '.pem', '.p12'}, name)
        files.add(p)
    return files


def docs(files):
    references = set()
    count = 0
    pages = [p for p in files if p.suffix == '.md']
    destinations = files | {d for p in files for d in p.parents if ROOT in d.parents}
    for page in pages:
        body = re.sub(r'```.*?```', '', page.read_text(encoding='utf-8'), flags=re.S)
        for link in re.findall(r'(?:\]\(|(?:href|src)=")([^"\s)]+)', body):
            url = urlsplit(link)
            if url.scheme:
                require(url.scheme in ('https', 'mailto'), link)
                continue
            target = (page.parent / unquote(url.path)).resolve() if url.path else page
            require(target in destinations, f'{page.name} -> {link}')
            if url.fragment:
                text = target.read_text(encoding='utf-8')
                headings = re.findall(r'^#+ (.+)$', text, flags=re.M)
                require(url.fragment in {h.lower().replace(' ', '-') for h in headings}, link)
            if page.name == 'SCREENSHOTS.md':
                references.add(target)
            count += 1
    images = {p for p in files if ROOT / 'docs/screenshots' in p.parents}
    require(images and images <= references, 'unreferenced screenshot')
    for p in images | {ROOT / 'docs/icon.png'}:
        require(p.read_bytes()[:8] == b'\x89PNG\r\n\x1a\n', p)
    print(f'{len(pages)} Markdown files, {count} local references, {len(images)} screenshots')


def resources(files):
    reference = read(WEB / 'tests/fixtures/manifest.json')
    clips = {WEB / 'tests/fixtures/audio' / r['file']: r['sha256'] for r in reference['items']}
    require(reference['source'] == 'google/fleurs' and reference['license'] == 'CC-BY-4.0', 'fixtures')
    require(len(clips) == 4 and set(clips) == {p for p in files if p.suffix == '.wav'}, 'audio inventory')
    for clip, digest in clips.items():
        require(sha(clip) == digest, clip)
    art = (RES / 'GoftarArt.sha256').read_text().splitlines()
    require(len(art) == 32, 'Ink manifest')
    for line in art:
        digest, name = line.split()
        require(sha(RES / 'GoftarArt' / name) == digest, name)
    require(sha(RES / 'Goftar.icns') == 'f3426b449515289cb047822c41bc4c497fab576fce2785c75414e845a29e2cf7', 'icon')
    require(sha(MAC / 'scripts/phase5/background.tiff') == 'ca5104b40fb3767578f32853d073c3d009f5845760dce97b3fd3da2fcb2645e9', 'DMG art')
    require(sha(WEB / 'NOTICE') == sha(WEB / 'public/legal/NOTICE.txt'), 'web notices')
    for copy in (WEB / 'LICENSE', WEB / 'public/legal/LICENSE.txt', RES / 'legal/LICENSE.txt',
                 RES / 'legal/TinyASR-LICENSE.txt'):
        require(sha(copy) == sha(ROOT / 'LICENSE'), copy)
    strings = read(KIT / 'Localizable.json')
    require(strings['en'].keys() == strings['fa'].keys(), 'Mac translations')
    probe = read(WEB / 'upstream/probe.json')
    native = read(KIT / 'catalog.json')
    lock = read(WEB / 'upstream/tinyasr.lock.json')
    require(probe['tinyasr'] == native['upstream'] and lock['revision'] == probe['tinyasr']['commit'], 'engine')
    require({m['id'] for m in native['models']} == probe['models'].keys(), 'pack IDs')
    for pack in native['models']:
        other = probe['models'][pack['id']]
        require(other['sha256'] == pack['sha256'], pack['id'])
        require(other['langs'] == [lang['code'] for lang in pack['langs']], pack['id'])
    print(f"{len(clips)} FLEURS clips, {len(art)} illustrations, {len(native['models'])} speech packs")


if __name__ == '__main__':
    items = tracked()
    docs(items)
    resources(items)
    print(f'{len(items)} tracked files checked')
