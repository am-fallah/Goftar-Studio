#!/usr/bin/env python3
"""Fetch a small, reproducible FLEURS dev subset for scripts/bench-native.mjs.

Google FLEURS (https://huggingface.co/datasets/google/fleurs, CC-BY-4.0) ships each language as a tarball of 16 kHz
WAV clips plus a TSV with the human transcript. This script streams `dev.tar.gz` over HTTP and keeps the first
`--count` clips whose *normalised* transcript is unique, writing:

    <out>/fleurs_<lang>/<file>.wav
    <out>/fleurs_<lang>/manifest.json      {"items": [{"file", "raw", "text", "gender", "samples", "bytes"}]}

`raw` is the FLEURS transcription with punctuation/casing (used as the reference for WER/CER), `text` is FLEURS's
own normalised transcription. Nothing is stored in the repository; the corpus lives wherever `--out` points.

Usage: python3 scripts/fetch-bench-corpus.py --out /tmp/goftar-corpus [--count 14] [--langs fa:fa_ir,en:en_us]
Requires a network connection (this is the only step that uses the network; the benchmark itself is offline).
"""
import argparse
import json
import os
import sys
import tarfile
import time
import urllib.request

BASE = "https://huggingface.co/datasets/google/fleurs/resolve/main/data"


def fetch_lang(lang: str, config: str, count: int, out_root: str) -> None:
    tsv_url = f"{BASE}/{config}/dev.tsv"
    print(f"[{lang}] {tsv_url}")
    req = urllib.request.Request(tsv_url, headers={"User-Agent": "goftar-bench-corpus/1.0"})
    with urllib.request.urlopen(req, timeout=120) as r:
        lines = r.read().decode("utf-8").splitlines()
    meta = {}
    for line in lines[1:]:
        p = line.split("\t")
        if len(p) < 7:
            continue
        meta[p[1]] = {"id": p[0], "raw": p[2].strip(), "text": p[3].strip(), "samples": int(p[5]), "gender": p[6]}
    print(f"[{lang}] {len(meta)} transcripts in dev.tsv")

    outdir = os.path.join(out_root, f"fleurs_{lang}")
    os.makedirs(outdir, exist_ok=True)
    tar_url = f"{BASE}/{config}/audio/dev.tar.gz"
    print(f"[{lang}] streaming {tar_url} …")
    req = urllib.request.Request(tar_url, headers={"User-Agent": "goftar-bench-corpus/1.0"})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=180) as resp:
        gz = tarfile.open(fileobj=resp, mode="r|gz")
        items, seen = [], set()
        for member in gz:
            name = os.path.basename(member.name)
            if not member.isfile() or name not in meta:
                continue
            m = meta[name]
            if m["text"] in seen:  # keep one clip per distinct sentence
                continue
            data = gz.extractfile(member).read()
            with open(os.path.join(outdir, name), "wb") as f:
                f.write(data)
            seen.add(m["text"])
            items.append({"file": name, "text": m["text"], "raw": m["raw"], "gender": m["gender"], "samples": m["samples"], "bytes": len(data)})
            print(f"[{lang}]   + {name} ({len(data) // 1024} KB): {m['raw'][:70]}")
            if len(items) >= count:
                break
        gz.close()
    manifest = {"source": "google/fleurs", "config": config, "split": "dev", "license": "CC-BY-4.0", "url": tar_url, "items": items}
    with open(os.path.join(outdir, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
    total = sum(i["samples"] for i in items) / 16000
    print(f"[{lang}] done: {len(items)} clips, {total:.1f} s audio, {time.time() - t0:.1f} s")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True, help="output directory (created)")
    ap.add_argument("--count", type=int, default=14, help="clips per language (default 14)")
    ap.add_argument("--langs", default="fa:fa_ir,en:en_us", help="comma list of <lang>:<fleurs config> (default fa:fa_ir,en:en_us)")
    a = ap.parse_args()
    for spec in a.langs.split(","):
        lang, _, config = spec.partition(":")
        if not lang or not config:
            print(f"bad --langs entry: {spec}", file=sys.stderr)
            return 1
        fetch_lang(lang, config, a.count, a.out)
    print(f"corpus ready at {a.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
