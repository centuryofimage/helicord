# /// script
# requires-python = ">=3.11"
# ///
"""Build a release: test, build, collect, check, zip. See docs/release.md.

    uv run tools/release/release.py [--allow-dirty]

Writes to dist/ and nothing else; publishing is up to you. Only files named in
`contents` go in.
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DIST = ROOT / "dist"
BUILD = DIST / ".build"
TARGET = "windows-x64"
# Safety checks stay on: in Discord's process, a panic with a message beats
# silently corrupted memory.
ZIG_FLAGS = ["-Doptimize=safe", "-Dtarget=x86_64-windows"]

# licenses/README.txt names this version, so the library has to be this one.
FRIDA_GUM = ROOT / "deps/frida-gum/frida-gum.lib"
FRIDA_GUM_SHA256 = "0f9de5aae54677ea5e75776a759cc7be8b3e075ded2a2e1f36f39945bc40bacb"

BINARIES = ["woycord-setup.exe", "woycord-install.exe", "woycord-launcher.exe", "woycord.dll"]
LICENSES = ["README", "frida-gum", "lgpl-2.1", "capstone", "capstone-llvm", "pcre2", "libffi",
            "zlib", "xz", "microui", "profont", "wxwidgets", "zig"]
# Ours are well below this, and Discord.exe is 500 MB.
MAX_FILE = 24 << 20


def run(*cmd: str | Path, **kw) -> subprocess.CompletedProcess:
    print(">", *cmd, flush=True)
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, check=True, **kw)


def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


def sha256(path: Path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def dump(path: Path, data: dict) -> None:
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8", newline="")


def builds() -> dict[str, Path]:
    """Tracked build files by Discord version, so a stray one can't slip in."""
    found = {}
    for name in git("ls-files", "builds/*.toml").splitlines():
        path = ROOT / name
        version = re.search(r'^version = "([^"]+)"', path.read_text(encoding="utf-8"), re.M)
        if not version or path.stem != version[1]:
            sys.exit(f"{name}: file name and version don't match")
        found[version[1]] = path
    return dict(sorted(found.items()))


def contents(build_files: dict[str, Path]) -> dict[str, Path]:
    """The allowlist: path in the release -> where it comes from."""
    files = {name: BUILD / "bin" / name for name in BINARIES}
    files |= {f"builds/{path.name}": path for path in build_files.values()}
    files["LICENSE.txt"] = ROOT / "LICENSE"
    files |= {f"licenses/{name}.txt": ROOT / f"licenses/{name}.txt" for name in LICENSES}
    files["README.txt"] = BUILD / "README.txt"
    return files


def check(folder: Path, files: dict[str, Path]) -> None:
    """What's in the folder is what was meant to be, and gives nothing away."""
    there = {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
    if there != set(files) | {"manifest.json"}:
        sys.exit(f"unexpected contents: {sorted(there ^ (set(files) | {'manifest.json'}))}")

    private = {str(Path.home()), Path.home().as_posix(), str(ROOT), os.environ.get("USERNAME", "")}
    needles = {p.lower().encode(enc) for p in private if len(p) > 2 for enc in ("utf-8", "utf-16-le")}
    for rel in sorted(there):
        path = folder / rel
        data = path.read_bytes()
        if len(data) > MAX_FILE:
            sys.exit(f"{rel} is {len(data)} bytes; that can't be ours")
        if (data[:2] == b"MZ") != (rel in BINARIES):
            sys.exit(f"{rel}: only {', '.join(BINARIES)} may be executables")
        low = data.lower()
        for needle in needles:
            if needle in low:
                sys.exit(f"{rel} contains a path or name from this machine")


def make_zip(folder: Path, out: Path, when: int) -> None:
    """Sorted, with the commit's time on every file, so a rerun gives the same zip."""
    date = time.gmtime(when)[:6]
    with zipfile.ZipFile(out, "w") as z:
        for path in sorted(p for p in folder.rglob("*") if p.is_file()):
            info = zipfile.ZipInfo(f"{folder.name}/{path.relative_to(folder).as_posix()}", date)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, path.read_bytes(), compresslevel=9)


def try_out(archive: Path) -> None:
    """Install from the finished zip into a temporary folder and take it out again."""
    with tempfile.TemporaryDirectory() as tmp:
        t = Path(tmp)
        with zipfile.ZipFile(archive) as z:
            z.extractall(t)
        exe = t / archive.stem / "woycord-install.exe"
        places = ["--home", t / "home", "--start-menu", t / "menu", "--discord", t / "no-discord"]
        run(exe, "install", *places)
        for name in (*BINARIES, "installed.json"):
            if not (t / "home" / name).is_file():
                sys.exit(f"trial install left out {name}")
        if not (t / "menu/Woycord.lnk").is_file():
            sys.exit("trial install made no shortcut")
        run(exe, "uninstall", *places)
        if (t / "home").exists():
            sys.exit(f"trial uninstall left {sorted((t / 'home').rglob('*'))}")


def main() -> None:
    ap = argparse.ArgumentParser(description="build a release into dist/")
    ap.add_argument("--allow-dirty", action="store_true", help="build with uncommitted changes, for trying things out")
    args = ap.parse_args()

    dirty = bool(git("status", "--porcelain"))
    if dirty and not args.allow_dirty:
        sys.exit("there are uncommitted changes; commit them, or pass --allow-dirty")
    commit = git("rev-parse", "HEAD") + ("-dirty" if dirty else "")
    version = re.search(r'\.version = "([^"]+)"', (ROOT / "build.zig.zon").read_text(encoding="utf-8"))[1]
    name = f"woycord-{version}-{TARGET}"

    if not FRIDA_GUM.is_file():
        sys.exit("deps/frida-gum is missing; see docs/release.md")
    if sha256(FRIDA_GUM) != FRIDA_GUM_SHA256:
        sys.exit("deps/frida-gum isn't the version in licenses/README.txt; update both")
    run("uv", "run", ROOT / "tools/release/wx.py")

    folder = DIST / name
    archive = DIST / f"{name}.zip"
    feed = DIST / f"woycord-{TARGET}.json"
    for d in (BUILD, folder):
        shutil.rmtree(d, ignore_errors=True)
    for f in (archive, feed):
        f.unlink(missing_ok=True)

    run("zig", "build", "test")
    run("zig", "build", "test", *ZIG_FLAGS)
    run("zig", "build", "install", "setup", *ZIG_FLAGS, "--prefix", BUILD)

    build_files = builds()
    text = (ROOT / "tools/release/README.txt").read_text(encoding="utf-8")
    for key, value in {"VERSION": version, "COMMIT": commit, "BUILDS": ", ".join(build_files)}.items():
        text = text.replace(f"@{key}@", value)
    (BUILD / "README.txt").write_text(text, encoding="utf-8", newline="\r\n")

    files = contents(build_files)
    for rel, src in files.items():
        dest = folder / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
    manifest = {
        "format": 1,
        "name": "woycord",
        "version": version,
        "target": TARGET,
        "commit": commit,
        "discord_builds": list(build_files),
        "files": [{"path": rel, "size": (folder / rel).stat().st_size, "sha256": sha256(folder / rel)}
                  for rel in sorted(files)],
    }
    dump(folder / "manifest.json", manifest)
    check(folder, files)

    make_zip(folder, archive, int(git("log", "-1", "--format=%ct")))
    try_out(archive)
    dump(feed, manifest | {"archive": {"name": archive.name, "size": archive.stat().st_size, "sha256": sha256(archive)}})

    # For reading crash dumps from this exact build. Not part of the release.
    symbols = DIST / f"{name}-symbols"
    shutil.rmtree(symbols, ignore_errors=True)
    symbols.mkdir()
    for binary in BINARIES:
        shutil.copy(BUILD / "bin" / Path(binary).with_suffix(".pdb"), symbols)
    shutil.rmtree(BUILD)

    print(f"\n{name} (commit {commit[:12]}{', dirty' if dirty else ''})")
    for path in (archive, feed):
        print(f"  {path.relative_to(ROOT)}  {path.stat().st_size:,} bytes  {sha256(path)}")


if __name__ == "__main__":
    main()
