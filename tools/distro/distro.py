# /// script
# requires-python = ">=3.12"
# dependencies = ["brotli==1.2.1"]
# ///
"""Keep copies of Discord Phoenix builds in local/discord/<version>/<target>/.

    uv run tools/distro/distro.py latest                       newest version per target
    uv run tools/distro/distro.py fetch [VERSION...]           download and unpack
    uv run tools/distro/distro.py exe VERSION [--target T]     path of the main binary
    uv run tools/distro/distro.py prune [VERSION...]           delete all but the versions in builds/

`fetch` takes version numbers, `latest`, or `supported` (every file in builds/, the default), for
win-x64 unless --target says otherwise. Old versions stay available on Discord's server.

Discord's files are for reading here only: never commit, upload or cache them (AGENTS.md, hard
rule 1). packages.json is ours: the hash of each package we've used, so that everyone works on the
same bytes. A version that isn't in it is added by its first download: checked against Discord's
manifest if it's the latest one, otherwise trusted as served over https.

A package is a brotli stream holding a tar: delta_manifest.json, with the sha256 of every file, and
files/, the install tree. No login is needed for any of this.
"""

import argparse
import hashlib
import io
import json
import shutil
import sys
import tarfile
import urllib.error
import urllib.request
from pathlib import Path

import brotli

ROOT = Path(__file__).resolve().parents[2]
STORE = ROOT / "local/discord"
PINS = Path(__file__).with_name("packages.json")
FEED = "https://updates.discord.com/distributions/phoenix/manifests/latest"
PACKAGES = "https://stable.dl2.discordapp.net/distro/phoenix/stable"
TARGETS = ["win-x64", "win-arm64", "linux-x64", "linux-arm64", "osx-x64", "osx-arm64"]
EXES = {"win": "files/Discord.exe", "linux": "files/bin/discord-phoenix"}


def get(url: str):
    # A generic name: nothing about who is asking.
    return urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "helicord-distro/0"}), timeout=60)


def latest(target: str) -> dict:
    """The newest package: version, sha256, size."""
    platform, arch = target.split("-")
    with get(f"{FEED}?channel=stable&platform={platform}&arch={arch}") as r:
        full = json.load(r)["full"]
    return {
        "version": ".".join(map(str, full["host_version"])),
        "sha256": full["package_sha256"],
        "size": full["package_size"],
    }


def supported() -> list[str]:
    """Versions with a build file, oldest first."""
    return sorted((p.stem for p in (ROOT / "builds").glob("*.toml")), key=lambda v: [int(n) for n in v.split(".")])


def exe(version: str, target: str = "win-x64") -> Path:
    name = EXES.get(target.split("-")[0]) or sys.exit(f"don't know the main binary's path on {target}")
    path = STORE / version / target / name
    return path if path.is_file() else sys.exit(f"{version} {target} isn't here; fetch it first")


def fetch(version: str, target: str = "win-x64") -> Path:
    """Make sure an unpacked copy is in the store. Returns its folder."""
    newest = latest(target) if version == "latest" else None
    if newest:
        version = newest["version"]
    folder = STORE / version / target
    if folder.is_dir():
        print(f"{version} {target}: already here")
        return folder

    pins = json.loads(PINS.read_text(encoding="utf-8"))
    pin = pins.get(version, {}).get(target)
    if not pin:
        newest = newest or latest(target)
        pin = {k: newest[k] for k in ("sha256", "size")} if newest["version"] == version else None

    # Unpacked under another name, so a folder in the store is always a complete one.
    part = STORE / version / f"{target}.part"
    shutil.rmtree(part, ignore_errors=True)
    part.mkdir(parents=True)
    package = part / "package"
    platform, arch = target.split("-")
    print(f"{version} {target}: downloading", flush=True)
    with get(f"{PACKAGES}/{platform}/{arch}/{version}/full.distro") as r, open(package, "wb") as f:
        shutil.copyfileobj(r, f, 1 << 20)
    got = {"sha256": sha256(package), "size": package.stat().st_size}
    if pin and got != pin:
        sys.exit(f"{version} {target}: got {got}, expected {pin}")

    unpack(package, part)
    package.unlink()
    part.rename(folder)
    if target not in pins.get(version, {}):
        pins.setdefault(version, {})[target] = got
        PINS.write_text(json.dumps(pins, indent=2, sort_keys=True) + "\n", encoding="utf-8", newline="")
    print(f"{version} {target}: {folder}")
    return folder


def unpack(package: Path, dest: Path) -> None:
    with open(package, "rb") as f, tarfile.open(fileobj=io.BufferedReader(Brotli(f), 1 << 20), mode="r|") as tar:
        # "data" refuses absolute paths, links that leave dest and device nodes.
        tar.extractall(dest, filter="data")
    files = json.loads((dest / "delta_manifest.json").read_text(encoding="utf-8"))["files"]
    for name, entry in files.items():
        want = entry.get("New", {}).get("Sha256")
        path = dest / "files" / name
        if want and path.is_file() and sha256(path) != want:
            sys.exit(f"{path} doesn't match the package's own manifest")


class Brotli(io.RawIOBase):
    """A brotli stream as a file tarfile can read."""

    def __init__(self, f):
        self.f, self.decoder, self.rest = f, brotli.Decompressor(), b""

    def readable(self):
        return True

    def readinto(self, out):
        while not self.rest:
            chunk = self.f.read(1 << 20)
            if not chunk:
                if not self.decoder.is_finished():
                    raise EOFError("the package ends early")
                return 0
            self.rest = self.decoder.process(chunk)
        n = min(len(out), len(self.rest))
        out[:n], self.rest = self.rest[:n], self.rest[n:]
        return n


def sha256(path: Path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def cmd_latest(a):
    for target in a.target or TARGETS:
        try:
            print(target, latest(target)["version"])
        except urllib.error.HTTPError as e:
            # linux-arm64 has no package so far (December 2026).
            print(f"{target} unavailable ({e.code})")


def cmd_fetch(a):
    for version in a.versions or ["supported"]:
        for v in supported() if version == "supported" else [version]:
            for target in a.target or ["win-x64"]:
                fetch(v, target)


def cmd_exe(a):
    print(exe(a.version, a.target))


def cmd_prune(a):
    here = [d.name for d in STORE.iterdir()]
    for version in a.versions or [v for v in here if v not in supported()]:
        if version not in here:
            sys.exit(f"{version} isn't in {STORE}")
        shutil.rmtree(STORE / version)
        print(f"deleted {version}")


def main():
    ap = argparse.ArgumentParser(description="Keep copies of Discord Phoenix builds in local/discord/.")
    sub = ap.add_subparsers(required=True)
    many = {"action": "append", "choices": TARGETS}
    for fn, args in (
        (cmd_latest, [("--target", many)]),
        (cmd_fetch, [("versions", {"nargs": "*"}), ("--target", many)]),
        (cmd_exe, [("version", {}), ("--target", {"default": "win-x64", "choices": TARGETS})]),
        (cmd_prune, [("versions", {"nargs": "*"})]),
    ):
        p = sub.add_parser(fn.__name__.removeprefix("cmd_"))
        for name, options in args:
            p.add_argument(name, **options)
        p.set_defaults(fn=fn)
    a = ap.parse_args()
    a.fn(a)


if __name__ == "__main__":
    main()
