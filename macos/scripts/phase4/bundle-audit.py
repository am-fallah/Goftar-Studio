#!/usr/bin/env python3
"""Check both development bundles or a standalone --release bundle."""
import gzip
import hashlib
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
work = root / 'build/phase4.1'
baseline = root / 'build/Goftar Studio.app'
candidate = work / 'Goftar Studio.app'
standard = work / 'standard/Goftar Studio.app'
libs = root / 'build/media-libraries'
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def files(path):
    return [p for p in path.rglob('*') if p.is_file()]

def size(path):
    return sum(p.stat().st_size for p in files(path))

def tool(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()

def inspect(path):
    # Both programs link all non-OS code statically. A new loader-relative
    # dependency, additional architecture or external runtime must fail this check.
    architecture = tool('lipo', '-archs', path)
    assert architecture == 'arm64', path.name
    load = tool('otool', '-l', path)
    target = re.search(r'\bminos ([0-9.]+)', load).group(1)
    assert target in ('14.0', '14.0.0')
    names = [s.strip().split(' (compatibility')[0] for s in tool('otool', '-L', path).splitlines()[1:]]
    assert names and all(s.startswith(('/usr/lib/', '/System/Library/')) for s in names)
    rpaths = re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset', load)
    assert set(rpaths) <= {'/usr/lib/swift', '@loader_path'}
    data = path.read_bytes()
    for prefix in [b'/Users/', b'/Library/Developer/', b'/Applications/Xcode', b'/opt/homebrew', b'/usr/local/']:
        assert prefix not in data, (path.name, prefix)
    return dict(name=path.name, bytes=len(data), sha256=digest(path), arch=architecture, minimum=target,
                libraries=names, runpaths=rpaths)

def audit(bundle, review, release=False):
    tool('codesign', '--verify', '--strict', '--deep', bundle)
    assert 'Signature=adhoc' in tool('codesign', '-dv', '--verbose=4', bundle)
    contents = bundle / 'Contents'
    res = contents / 'Resources'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    assert info['LSMinimumSystemVersion'] == '14.0' and info['CFBundleShortVersionString'] == '1.0.0'
    assert info['CFBundleIdentifier'] == 'com.goftarstudio.mac' + ('.review41' if review else '')
    assert info['CFBundleDisplayName'] == info['CFBundleName'] == 'Goftar Studio'
    assert info['CFBundleExecutable'] == 'GoftarStudio' and info['CFBundleVersion'] == '1'
    assert 'AmirMohammad Fallah' in info['NSHumanReadableCopyright']
    assert not any(p.is_symlink() for p in bundle.rglob('*'))
    macho = {contents / 'MacOS/GoftarStudio', contents / 'Helpers/GoftarMedia'}
    def is_code(p):
        with p.open('rb') as f:
            return p.stat().st_mode & 0o111 or f.read(4) in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf')
    assert set(filter(is_code, files(bundle))) == macho
    main = (contents / 'MacOS/GoftarStudio').read_bytes()
    excluded = [b'--waveform-review', b'WaveformReview', b'Compare Waveforms']
    if not review:
        excluded.extend([b'--snapshot', b'--selftest-ui', b'GOFTAR_FIXTURE_DIR', b'GOFTAR_TEST_MEDIA'])
    for token in excluded:
        assert token not in main, token
    assert digest(contents / 'Helpers/GoftarMedia') == digest(libs / 'GoftarMedia')
    assert sorted(p.name for p in files(res / 'Models')) == [
        'en-ru-uk.tzf.gz', 'fa.tzf.gz', 'silero_vad.onnx.gz', 'tinylid.bin.gz', 'tinypar.tpar.gz']
    icon = res / 'Goftar.icns'
    if release or icon.exists():
        assert info['CFBundleIconFile'] == icon.name
        assert digest(icon) == digest(root / 'native/Resources/Goftar.icns') == 'f3426b449515289cb047822c41bc4c497fab576fce2785c75414e845a29e2cf7'
    else:
        icon = res / 'AppIcon.icns'
        for name in ['AppIcon.png', 'AppIcon.icns']:
            assert digest(res / name) == digest(baseline / 'Contents/Resources' / name)
    for p in (root / 'native/Resources/legal').glob('*.txt'):
        assert digest(res / 'legal' / p.name) == digest(p)
    locales = json.loads((res / 'Localizable.json').read_text())
    assert locales['en'].keys() == locales['fa'].keys() and all(v.strip() for m in locales.values() for v in m.values())
    if release:
        verify_distribution(contents, res, macho)
    else:
        tool(sys.executable, root / 'scripts/phase4/verify-art.py', bundle)
    return dict(identifier=info['CFBundleIdentifier'], logicalBytes=size(bundle), allocatedKiB=int(tool('du', '-sk', bundle).split()[0]),
                strictSignature='ad hoc', developmentTools=review, inkBytes=size(res / 'GoftarArt'), modelBytes=size(res / 'Models'),
                legalBytes=size(res / 'legal'), iconICNS=digest(icon),
                strings={k:len(v) for k,v in locales.items()}, binaries=[inspect(p) for p in sorted(macho)])

def verify_distribution(contents, res, macho):
    # This check is also run on a copy from the image. No Desktop artwork
    # archive, historical build or separate SwiftPM resource bundle is needed.
    inputs = root / 'native/Resources'
    kit = root / 'native/Sources/GoftarKit/Resources'
    expected = macho | {contents / 'Info.plist', contents / '_CodeSignature/CodeResources', res / 'Goftar.icns'}
    for src, dst in [(inputs / 'legal', res / 'legal'), (inputs / 'Fonts', res / 'Fonts')]:
        for p in src.iterdir():
            if p.suffix in ('.txt', '.ttf'):
                expected.add(dst / p.name)
                assert digest(dst / p.name) == digest(p)
    for name in ['catalog.json', 'Localizable.json']:
        expected.add(res / name)
        assert digest(res / name) == digest(kit / name)
    art = (inputs / 'GoftarArt.sha256').read_text().splitlines()
    assert len(art) == 32
    for line in art:
        sha, name = line.split()
        image = res / 'GoftarArt' / name
        expected.add(image)
        assert digest(image) == sha
    catalog = json.loads((res / 'catalog.json').read_text())
    models = {m['gzFile']: (m['sha256'], m['upstreamGzSha256']) for m in catalog['models'] if m['id'] in ('fa', 'en-ru-uk')}
    models.update({m['gzFile']: (m['rawSha256'], m['gzSha256']) for m in catalog['helperAssets'].values()})
    assert len(models) == 5
    for filename, (raw, upstream) in models.items():
        model = res / 'Models' / filename
        expected.add(model)
        # The approved Persian v2 gzip includes a ten-byte fa-v2.tzf name
        # field. Pin both known containers and always verify the decoded model.
        allowed = {upstream}
        if filename == 'fa.tzf.gz':
            allowed.add('aaec798b1752cac92070a21f76ade1eb5773d118990345006f92891978a81514')
        assert digest(model) in allowed, filename
        with gzip.open(model) as f:
            assert hashlib.sha256(f.read()).hexdigest() == raw, filename
    actual = set(files(contents.parent))
    assert actual == expected, actual ^ expected
    for path in actual:
        data = path.read_bytes()
        for stub in (b'/Users/', b'/private/tmp/', b'Goftar-Studio-Mac/', b'/opt/homebrew/', b'/Library/Developer/'):
            assert stub not in data, (path, stub)
    for binary in macho:
        tool('codesign', '--verify', '--strict', binary)
        assert 'Signature=adhoc' in tool('codesign', '-dv', '--verbose=4', binary)

config = (libs / 'config.h').read_text()
for key in ['PROTOCOLS','NETWORK','GPL','NONFREE','MUXERS','ENCODERS','AVFILTER','AVDEVICE']:
    assert f'#define CONFIG_{key} 0\n' in config
assert '#define FFMPEG_LICENSE "LGPL version 2.1 or later"' in config
components = (libs / 'config_components.h').read_text()
def enabled(group):
    return sorted(re.findall(r'^#define CONFIG_(\w+)_' + group + ' 1$', components, flags=re.MULTILINE))

archive = digest(root / 'ThirdParty/FFmpeg/ffmpeg-9.1.tar.xz')
assert archive == '1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433'
if len(sys.argv) > 1:
    if len(sys.argv) != 3 or sys.argv[1] != '--release' or not __debug__:
        sys.exit('Usage: python3 bundle-audit.py --release path/to/app')
    print(json.dumps(audit(Path(sys.argv[2]).resolve(), False, release=True), indent=2))
    sys.exit(0)
tool('codesign', '--verify', '--deep', '--strict', baseline)
data = dict(originalBytes=size(baseline), review=audit(candidate, True), standard=audit(standard, False),
            ffmpeg=dict(version='9.1', sha256=archive, license='LGPL-2.1-or-later', decoders=enabled('DECODER'),
                        demuxers=enabled('DEMUXER'), parsers=enabled('PARSER'), protocols=enabled('PROTOCOL'),
                        encoders=enabled('ENCODER'), muxers=enabled('MUXER')))
assert not any(data['ffmpeg'][k] for k in ['protocols','encoders','muxers'])
assert data['ffmpeg']['decoders'] and data['ffmpeg']['demuxers']
data['reviewChangeBytes'] = data['review']['logicalBytes'] - data['originalBytes']
(work / 'bundle-audit.json').write_text(json.dumps(data, sort_keys=True, indent=2) + '\n')
print('Before', data['originalBytes'], 'review', data['review']['logicalBytes'], 'standard', data['standard']['logicalBytes'])
print('Review bundle delta in bytes', data['reviewChangeBytes'])
