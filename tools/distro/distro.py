"""Fetch and unpack Phoenix `.distro` packages from Discord's public update feed.

    uv run --project tools/distro tools/distro/distro.py check
    uv run --project tools/distro tools/distro/distro.py fetch  extracted/distro [--target linux-x64 ...]
    uv run --project tools/distro tools/distro/distro.py extract extracted/distro/<ver>/linux-x64

The feed needs no auth. What we know about the format (build 2.0.101652):

  GET https://updates.discord.com/distributions/phoenix/manifests/latest
        ?channel=stable&platform={win,osx,linux}&arch={x64,arm64}

  full.distro  = one brotli stream. It opens with a brotli metadata block holding the magic
                 "DMTBR001" and a chunk index (the client uses it to decode in parallel; we
                 don't need it). The decoded bytes are a GNU tar:
                     delta_manifest.json   sha256 of every file ("New") and, for deltas, patches
                     files/...             the install tree (ELF, Mach-O or PE depending on target)
  deltas       = /from/<old version>, not handled here. We always take the full package.

The files in the tar are Discord's binaries. Keep the output under extracted/ (gitignored) and
never upload it: see AGENTS.md hard rule 1. What leaves the machine is the offsets file.
"""

import argparse
import hashlib
import io
import json
import sys
import tarfile
import urllib.error
import urllib.request
from pathlib import Path

import brotli

FEED = "https://updates.discord.com/distributions/phoenix/manifests/latest"
# A generic name: the feed doesn't need one, but don't send a browser's.
UA = "woycord-distro/0"

# linux-arm64 answered 500 "could not build manifest" on 2026-12-14. Kept in the list so the
# day it appears we notice; failures for it are reported but not fatal.
TARGETS = ["win-x64", "win-arm64", "linux-x64", "linux-arm64", "osx-x64", "osx-arm64"]
OPTIONAL = {"linux-arm64"}


def get(url: str) -> urllib.request.addinfourl:
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": UA}), timeout=60)


def manifest(target: str, channel: str = "stable") -> dict:
    platform, arch = target.split("-")
    with get(f"{FEED}?channel={channel}&platform={platform}&arch={arch}") as r:
        return json.load(r)["full"] | {"target": target}


def version_str(m: dict) -> str:
    return ".".join(map(str, m["host_version"]))


def fetch_one(m: dict, root: Path) -> Path:
    """Download full.distro into root/<version>/<target>/ and check it against the manifest."""
    dest = root / version_str(m) / m["target"]
    dest.mkdir(parents=True, exist_ok=True)
    final = dest / "full.distro"
    (dest / "manifest.json").write_text(json.dumps(m, indent=1))
    if final.exists() and sha256_file(final) == m["package_sha256"]:
        return final
    part = dest / "full.distro.part"
    h = hashlib.sha256()
    with get(m["url"]) as r, open(part, "wb") as o:
        while chunk := r.read(1 << 20):
            h.update(chunk)
            o.write(chunk)
    if h.hexdigest() != m["package_sha256"] or part.stat().st_size != m["package_size"]:
        part.unlink()
        raise SystemExit(f"{m['target']}: download does not match the manifest hash or size")
    part.replace(final)
    return final


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with open(p, "rb") as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    return h.hexdigest()


class BrotliReader(io.RawIOBase):
    """File-like view of a brotli stream, so tarfile can read it in streaming mode."""

    def __init__(self, f):
        self.f, self.d, self.buf = f, brotli.Decompressor(), b""

    def readable(self):
        return True

    def readinto(self, out):
        while not self.buf:
            chunk = self.f.read(1 << 20)
            if not chunk:
                if not self.d.is_finished():
                    raise EOFError("brotli stream ends early")
                return 0
            self.buf = self.d.process(chunk)
        n = min(len(out), len(self.buf))
        out[:n] = self.buf[:n]
        self.buf = self.buf[n:]
        return n


def extract(distro: Path, dest: Path) -> dict:
    """Unpack a full.distro into dest and check every file against delta_manifest.json."""
    dest.mkdir(parents=True, exist_ok=True)
    with open(distro, "rb") as f, tarfile.open(fileobj=io.BufferedReader(BrotliReader(f), 1 << 20), mode="r|") as tar:
        # "data" refuses absolute paths, links that leave dest, device nodes and setuid bits.
        tar.extractall(dest, filter="data")
    dm = json.loads((dest / "delta_manifest.json").read_text())
    bad = []
    for name, entry in dm["files"].items():
        want = entry.get("New", {}).get("Sha256")
        p = dest / "files" / name
        if want and p.is_file() and sha256_file(p) != want:
            bad.append(name)
    if bad:
        raise SystemExit(f"{len(bad)} files do not match delta_manifest.json, first: {bad[0]}")
    return dm


def cmd_check(a):
    """Print the current version per target as JSON. CI compares this to builds/*.toml."""
    out = {}
    for t in a.target or TARGETS:
        try:
            m = manifest(t, a.channel)
            out[t] = {"version": version_str(m), "sha256": m["package_sha256"], "size": m["package_size"]}
        except (urllib.error.URLError, OSError) as e:
            if t not in OPTIONAL:
                raise SystemExit(f"{t}: {e}")
            print(f"{t}: unavailable ({e})", file=sys.stderr)
    json.dump(out, sys.stdout, indent=1)
    print()


def cmd_fetch(a):
    for t in a.target or TARGETS:
        try:
            m = manifest(t, a.channel)
            p = fetch_one(m, Path(a.root))
        except (urllib.error.URLError, OSError) as e:
            if t not in OPTIONAL:
                raise SystemExit(f"{t}: {e}")
            print(f"{t}: unavailable ({e})", file=sys.stderr)
            continue
        print(f"ok {version_str(m)} {t} {p}")
        if a.extract:
            extract(p, p.parent / "contents")


def cmd_extract(a):
    d = Path(a.dir)
    dm = extract(d / "full.distro", d / "contents")
    print(f"ok {len(dm['files'])} files in {d / 'contents'}")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--channel", default="stable")
    sub = ap.add_subparsers(required=True)
    c = sub.add_parser("check", help="print the latest version per target")
    c.add_argument("--target", action="append")
    c.set_defaults(fn=cmd_check)
    f = sub.add_parser("fetch", help="download full packages, verified against the manifest")
    f.add_argument("root")
    f.add_argument("--target", action="append")
    f.add_argument("--extract", action="store_true", help="also unpack into <dir>/contents")
    f.set_defaults(fn=cmd_fetch)
    e = sub.add_parser("extract", help="unpack <dir>/full.distro into <dir>/contents")
    e.add_argument("dir")
    e.set_defaults(fn=cmd_extract)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
