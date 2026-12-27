# Release preparation

Goftar Studio publishes source here. A Git tag identifies a reproducible source snapshot. It does not publish an installer or deploy a site.

## Common checks

1. Use a fresh clone and follow [Building Goftar Studio](BUILDING.md). Check the edition versions in the [web manifest](../web/package.json) and [Mac bundle script](../macos/scripts/phase2/build-app.sh).
2. Run the tests for both editions, inspect the English and Persian screens, and confirm offline operation with the intended packs. Review [known limits](architecture/MEDIA.md) and [benchmark scope](BENCHMARKS.md).
3. Review all new commits and tags for personal data, credentials, generated files, large binaries and licensing changes. Keep the [changelog](../CHANGELOG.md), [notices](../NOTICE) and pinned inputs aligned. Run `python3 scripts/check-repository.py`.
4. Use platform-specific annotated tags. Keep prior tags immutable. A future binary release needs its own distribution review.

## Native package

From `macos/` after dependency setup, use a clean checkout for each release.

```sh
scripts/phase5/package.sh
/usr/bin/python3 -I scripts/phase4/bundle-audit.py --release "release/1.0.0/Goftar Studio.app"
(cd release/1.0.0 && shasum -a 256 -c SHA256SUMS)
/usr/bin/python3 -I scripts/phase5/source.py
```

The first command creates `Goftar Studio.app`, `Goftar-Studio-1.0.0-arm64.dmg` and `SHA256SUMS` locally. The source command reads the Git index and writes `build/phase5/Goftar-Studio-1.0.0-source.tar.gz` once. Preserve that file beside any matching package when distributing. It includes the Rust sources and patch, all five bundled model files, native sources, art, fonts, notices and [reader sources and relink scripts](../macos/ThirdParty/FFmpeg/README.md). Extract the archive in an empty directory and follow `BUILD.txt` to check it independently.

The release script mounts a temporary writable image in its build directory, sets the Finder layout, verifies the copied app, detaches the image and converts it to a compressed disk image. File checksums apply to a particular build. Mach-O UUIDs, ad-hoc signatures and disk image metadata can vary on rebuild.

### Signing and Gatekeeper

Local ad-hoc signing is an integrity check. It conveys no verified developer identity. The approved RC1 app and DMG failed Gatekeeper assessment, including a quarantined copy. The package has neither Developer ID distribution signing nor Apple notarization. See [Apple’s explanation of Gatekeeper](https://support.apple.com/en-us/102445). Do not disable system security checks. A future externally distributed package needs a separate signing, notarization and clean-machine verification process.

## Browser build

From `web/`, run `npm run build` and check `(cd dist/source && shasum -a 256 -c SHA256SUMS)`. Extract all three `.tar.gz` files into one empty folder, then run `npm ci` and `npm run build` there. Confirm that the rebuilt app shell, assets and worker match the release.

Before distributing the compiled site, review [web licensing](../web/docs/licensing.md). The generated FFmpeg archive contains the compiled npm runtime. Preserve the matching FFmpeg and codec sources and build recipes too. Never treat a link to a moving upstream branch as a substitute for the exact build inputs.

If a site is distributed later, serve the production output at the origin root over HTTPS, including the source and legal directories. Preserve the [isolation and caching headers](../web/vercel.json) and verify a fresh browser profile can install models, reload offline and transcribe a test file.
