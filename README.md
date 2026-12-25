# Goftar Studio for the browser 1.0.0

This is a historical source snapshot. The current web and macOS editions are on `main`.

Use Node.js 22.12 or later and npm. This historical sync script expects a full TinyASR checkout with its Git metadata. The large files stay outside this repository.

```sh
cd web
npm ci
git clone --no-checkout --filter=blob:none https://github.com/dkaraush/tinyasr.git ../../tinyasr
git -C ../../tinyasr checkout 39021c5372df3d311c9968583c60331e03ab097b -- web models/fa.tzf.gz models/en-ru-uk.tzf.gz models/tinylid.bin.gz models/tinypar.tpar.gz models/silero_vad.onnx.gz
npm run sync:upstream -- --from ../../tinyasr
npm run verify:assets
npm run build
npm run preview
```

See the [license](LICENSE) and [notices](web/NOTICE). Keep matching upstream sources with any binary distribution.
