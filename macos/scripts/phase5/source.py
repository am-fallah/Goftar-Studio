#!/usr/bin/env python3
"""Stage matching Mac source separately from the installable files."""
import gzip
import io
import os
from pathlib import Path
import subprocess
import tarfile

root = Path(__file__).resolve().parents[2]
os.chdir(root)
prefix = 'Goftar-Studio-1.0.0-source'
out = Path('build/phase5') / (prefix + '.tar.gz')
out.parent.mkdir(parents=True, exist_ok=True)
build = b"""Goftar Studio for Mac 1.0.0 - Apple Silicon
AmirMohammad Fallah <a.m.fallah@aol.com>

Build on an Apple Silicon Mac with Apple Command Line Tools and Rust/Cargo.
From this directory run scripts/phase5/package.sh. The result is a local,
ad-hoc signed build under release/1.0.0. Pass a new output directory to
keep multiple builds.

The native sources and notices are under native/. The pinned TinyASR
source and the five bundled model files are under vendor/tinyasr-src/.
The recording patch is applied to a build copy. See ThirdParty/FFmpeg/
for the original FFmpeg source and instructions to rebuild and relink
the separate media reader using scripts/phase4/build-media.sh and
scripts/phase4/link-media.sh. License texts are under native/Resources/legal/.
"""

# Limit the archive to committed build inputs plus the pinned third-party files.
inputs = ['native/Package.swift', 'native/Media', 'native/Patches', 'native/Sources',
          'native/Resources', 'ThirdParty/FFmpeg', 'scripts/phase2/build-app.sh',
          'scripts/phase2/build-tinyasr.sh', 'scripts/phase4/build-media.sh',
          'scripts/phase4/link-media.sh', 'scripts/phase4/bundle-audit.py',
          'scripts/phase5/package.sh', 'scripts/phase5/layout.py', 'scripts/phase5/background.tiff']
tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', *inputs]).decode().split('\0')
paths = {Path(p) for p in tracked if p and p != 'native/Resources/AppIcon.png'}
if not all(Path(p).is_dir() or Path(p) in paths for p in inputs):
    raise SystemExit('Missing build inputs in the Git index')
vendor = Path('vendor/tinyasr-src')
paths.update(vendor / p for p in ['Cargo.toml', 'LICENSE', 'README.md'])
if (vendor / 'Cargo.lock').is_file():
    paths.add(vendor / 'Cargo.lock')
paths.add(Path('ThirdParty/FFmpeg/ffmpeg-9.1.tar.xz'))
paths.update((vendor / 'src').rglob('*.rs'))
paths.update((vendor / 'include').rglob('*.h'))
paths.update(vendor / 'models' / f for f in ('fa.tzf.gz', 'en-ru-uk.tzf.gz',
                                            'tinypar.tpar.gz', 'silero_vad.onnx.gz', 'tinylid.bin.gz'))

# Never include a developer username, filesystem metadata or a link into a home directory.
with out.open('xb') as raw, gzip.GzipFile(filename='', mode='wb', fileobj=raw, mtime=0) as zipped:
    with tarfile.open(fileobj=zipped, mode='w|') as archive:
        info = tarfile.TarInfo(prefix + '/BUILD.txt')
        info.size = len(build)
        archive.addfile(info, io.BytesIO(build))
        for path in sorted(paths):
            if path.resolve() != root / path or not path.is_file():
                raise SystemExit(f'Expected a regular file: {path}')
            info = tarfile.TarInfo(f'{prefix}/{path}')
            info.size = path.stat().st_size
            info.mode = 0o755 if os.access(path, os.X_OK) else 0o644
            with path.open('rb') as f:
                archive.addfile(info, f)
print(out)
