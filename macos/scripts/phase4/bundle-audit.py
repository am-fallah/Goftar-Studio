#!/usr/bin/env python3
"""Check both sealed bundles, including every shipped Mach-O and resolver entry."""
import hashlib
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[2]
work = root / 'build/phase4'
baseline = work / 'audit/Original.app'
candidate = root / 'build/Goftar Studio.app'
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

def audit(bundle, review):
    tool('codesign', '--verify', '--strict', '--deep', bundle)
    assert 'Signature=adhoc' in tool('codesign', '-dv', '--verbose=4', bundle)
    contents = bundle / 'Contents'
    res = contents / 'Resources'
    info = plistlib.loads((contents / 'Info.plist').read_bytes())
    assert info['LSMinimumSystemVersion'] == '14.0' and info['CFBundleShortVersionString'] == '1.0.0'
    assert info['CFBundleIdentifier'] == 'com.goftarstudio.mac' + ('.review' if review else '')
    assert 'AmirMohammad Fallah' in info['NSHumanReadableCopyright']
    assert not any(p.is_symlink() for p in bundle.rglob('*'))
    macho = {contents / 'MacOS/GoftarStudio', contents / 'Helpers/GoftarMedia'}
    def is_code(p):
        with p.open('rb') as f:
            return p.stat().st_mode & 0o111 or f.read(4) in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf')
    assert set(filter(is_code, files(bundle))) == macho
    main = (contents / 'MacOS/GoftarStudio').read_bytes()
    for token in [b'--waveform-review', b'WaveformReview', b'Compare Waveforms']:
        assert (token in main) == review, token
    assert digest(contents / 'Helpers/GoftarMedia') == digest(libs / 'GoftarMedia')
    assert sorted(p.name for p in files(res / 'Models')) == [
        'en-ru-uk.tzf.gz', 'fa.tzf.gz', 'silero_vad.onnx.gz', 'tinylid.bin.gz', 'tinypar.tpar.gz']
    for name in ['AppIcon.png', 'AppIcon.icns']:
        assert digest(res / name) == digest(baseline / 'Contents/Resources' / name)
    for p in (root / 'native/Resources/legal').glob('*.txt'):
        assert digest(res / 'legal' / p.name) == digest(p)
    locales = json.loads((res / 'Localizable.json').read_text())
    assert locales['en'].keys() == locales['fa'].keys() and all(v.strip() for m in locales.values() for v in m.values())
    art = json.loads(tool(sys.executable, root / 'scripts/phase4/verify-art.py', bundle))
    return dict(identifier=info['CFBundleIdentifier'], logicalBytes=size(bundle), allocatedKiB=int(tool('du', '-sk', bundle).split()[0]),
                strictSignature='ad hoc', developmentTools=review, inkBytes=art['bytes'], modelBytes=size(res / 'Models'),
                legalBytes=size(res / 'legal'), iconPNG=digest(res / 'AppIcon.png'), iconICNS=digest(res / 'AppIcon.icns'),
                strings={k:len(v) for k,v in locales.items()}, binaries=[inspect(p) for p in sorted(macho)])

config = (libs / 'config.h').read_text()
for key in ['PROTOCOLS','NETWORK','GPL','NONFREE','MUXERS','ENCODERS','AVFILTER','AVDEVICE']:
    assert f'#define CONFIG_{key} 0\n' in config
assert '#define FFMPEG_LICENSE "LGPL version 2.1 or later"' in config
components = (libs / 'config_components.h').read_text()
def enabled(group):
    return sorted(re.findall(r'^#define CONFIG_(\w+)_' + group + ' 1$', components, flags=re.MULTILINE))

archive = digest(root / 'ThirdParty/FFmpeg/ffmpeg-9.1.tar.xz')
assert archive == '1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433'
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
