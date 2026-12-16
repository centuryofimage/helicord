# /// script
# requires-python = ">=3.11"
# ///
"""Build a release: test, build, collect, check, zip. See docs/release.md.

    uv run tools/release/release.py [--allow-dirty]

Makes the release for the system it runs on, Windows or Linux. Writes to local/dist/ and
nothing else; publishing is up to you. Only files named in `contents` go in.
"""

import argparse
import gzip
import hashlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import zipfile
from pathlib import Path

import wx

ROOT = Path(__file__).resolve().parents[2]
DIST = ROOT / "local/dist"
BUILD = DIST / ".build"
WINDOWS = sys.platform == "win32"
LICENSES = ["frida-gum", "lgpl-2.1", "capstone", "capstone-llvm", "pcre2", "libffi",
            "zlib", "xz", "microui", "profont", "wxwidgets", "zig"]
# Safety checks stay on: in Discord's process, a panic with a message beats
# silently corrupted memory.
ZIG_FLAGS = ["-Doptimize=safe"]
if WINDOWS:
    TARGET, ARCHIVE = "windows-x64", ".zip"
    ZIG_FLAGS.append("-Dtarget=x86_64-windows")
    SETUP, INSTALL, LAUNCHER, CORE = "helicord-setup.exe", "helicord-install.exe", "helicord-launcher.exe", "helicord.dll"
    BUILD_FILES, README, NOTICES, SHORTCUT = "builds", "README.txt", "README.txt", "Helicord.lnk"
else:
    TARGET, ARCHIVE = "linux-x64", ".tar.gz"
    # musl, so the launcher and the command line need nothing at all.
    ZIG_FLAGS.append("-Dtarget=x86_64-linux-musl")
    SETUP, INSTALL, LAUNCHER, CORE = "helicord-setup", "helicord-install", "helicord-launcher", "libhelicord.so"
    BUILD_FILES, README, NOTICES, SHORTCUT = "builds/linux-x64", "README-linux.txt", "README-linux.txt", "helicord.desktop"
    LICENSES += ["libunwind", "llvm", "musl"]
    # Zig asks pkg-config about GTK too.
    os.environ |= wx.PKG_CONFIG
BINARIES = [SETUP, INSTALL, LAUNCHER, CORE]
# Ours are well below this, and Discord.exe is 500 MB.
MAX_FILE = 24 << 20
# What build.zig and wx.py build for.
GLIBC = (2, 31)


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
    for name in git("ls-files", f":(glob){BUILD_FILES}/*.toml").splitlines():
        path = ROOT / name
        version = re.search(r'^version = "([^"]+)"', path.read_text(encoding="utf-8"), re.M)
        if not version or path.stem != version[1]:
            sys.exit(f"{name}: file name and version don't match")
        found[version[1]] = path
    return dict(sorted(found.items()))


def built(binary: str) -> Path:
    return BUILD / ("lib" if binary.endswith(".so") else "bin") / binary


def contents(build_files: dict[str, Path]) -> dict[str, Path]:
    """The allowlist: path in the release -> where it comes from."""
    files = {name: built(name) for name in BINARIES}
    files |= {f"builds/{path.name}": path for path in build_files.values()}
    files["LICENSE.txt"] = ROOT / "LICENSE"
    files["licenses/README.txt"] = ROOT / "install/licenses" / NOTICES
    files |= {f"licenses/{name}.txt": ROOT / f"install/licenses/{name}.txt" for name in LICENSES}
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
        if (data[:2] == b"MZ" or data[:4] == b"\x7fELF") != (rel in BINARIES):
            sys.exit(f"{rel}: only {', '.join(BINARIES)} may be executables")
        low = data.lower()
        for needle in needles:
            if needle in low:
                sys.exit(f"{rel} contains a path or name from this machine")


def check_glibc() -> None:
    """Nothing wants a newer glibc than we say. GLib and GTK have no versions to look at: for them it
    matters what system this runs on (docs/release.md)."""
    for binary in BINARIES:
        info = subprocess.run(["readelf", "--version-info", built(binary)], check=True, capture_output=True, text=True).stdout
        needs = info.partition("Version needs section")[2]
        newest = max((tuple(map(int, v.split("."))) for v in re.findall(r"Name: GLIBC_([\d.]+)", needs)), default=None)
        print(f"{binary}: " + ("glibc " + ".".join(map(str, newest)) if newest else "needs no glibc"))
        if newest and newest > GLIBC:
            sys.exit(f"{binary} needs a newer glibc than {'.'.join(map(str, GLIBC))}")


def make_archive(folder: Path, out: Path, when: int) -> None:
    """Sorted, with the commit's time on every file, so a rerun gives the same archive."""
    files = [(f"{folder.name}/{p.relative_to(folder).as_posix()}", p) for p in sorted(folder.rglob("*")) if p.is_file()]
    if WINDOWS:
        with zipfile.ZipFile(out, "w") as z:
            for name, path in files:
                info = zipfile.ZipInfo(name, time.gmtime(when)[:6])
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                z.writestr(info, path.read_bytes(), compresslevel=9)
        return
    with open(out, "wb") as f, gzip.GzipFile("", "wb", 9, f, when) as gz, tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as t:
        for name, path in files:
            info = tarfile.TarInfo(name)
            data = path.read_bytes()
            info.size, info.mtime, info.mode = len(data), when, 0o755 if path.name in BINARIES else 0o644
            t.addfile(info, io.BytesIO(data))


def keep_symbols(symbols: Path) -> None:
    """Set aside what reading a crash of this exact build takes. Not part of the release."""
    shutil.rmtree(symbols, ignore_errors=True)
    symbols.mkdir(parents=True)
    for binary in BINARIES:
        path = built(binary)
        if WINDOWS:
            shutil.copy(path.with_suffix(".pdb"), symbols)
        else:
            run("objcopy", "--only-keep-debug", path, symbols / f"{binary}.debug")
            run("strip", "--strip-unneeded", path)


def try_out(archive: Path, name: str) -> None:
    """Install from the finished archive into a temporary folder and take it out again."""
    with tempfile.TemporaryDirectory() as tmp:
        t = Path(tmp)
        if WINDOWS:
            with zipfile.ZipFile(archive) as z:
                z.extractall(t)
        else:
            with tarfile.open(archive) as z:
                z.extractall(t, filter="data")
        exe = t / name / INSTALL
        places = ["--home", t / "home", "--start-menu", t / "menu", "--discord", t / "no-discord"]
        run(exe, "install", *places)
        for file in (*BINARIES, "installed.json"):
            if not (t / "home" / file).is_file():
                sys.exit(f"trial install left out {file}")
        if not WINDOWS and not os.access(t / "home" / LAUNCHER, os.X_OK):
            sys.exit("the installed launcher can't be run")
        if not (t / "menu" / SHORTCUT).is_file():
            sys.exit("trial install made no shortcut")
        run(exe, "uninstall", *places)
        if (t / "home").exists():
            sys.exit(f"trial uninstall left {sorted((t / 'home').rglob('*'))}")


def main() -> None:
    ap = argparse.ArgumentParser(description="build a release into local/dist/")
    ap.add_argument("--allow-dirty", action="store_true", help="build with uncommitted changes, for trying things out")
    args = ap.parse_args()

    dirty = bool(git("status", "--porcelain"))
    if dirty and not args.allow_dirty:
        sys.exit("there are uncommitted changes; commit them, or pass --allow-dirty")
    commit = git("rev-parse", "HEAD") + ("-dirty" if dirty else "")
    version = re.search(r'\.version = "([^"]+)"', (ROOT / "build.zig.zon").read_text(encoding="utf-8"))[1]
    name = f"helicord-{version}-{TARGET}"

    notices = (ROOT / "install/licenses" / NOTICES).read_text(encoding="utf-8")
    frida = re.search(r"frida-gum-devkit-([\d.]+)-", (ROOT / "build.zig.zon").read_text(encoding="utf-8"))[1]
    if f"frida-gum {frida} " not in notices:
        sys.exit(f"build.zig.zon has frida-gum {frida}, install/licenses/{NOTICES} names another version")
    run(sys.executable, ROOT / "tools/release/wx.py")

    folder = DIST / name
    archive = DIST / f"{name}{ARCHIVE}"
    feed = DIST / f"helicord-{TARGET}.json"
    for d in (BUILD, folder):
        shutil.rmtree(d, ignore_errors=True)
    for f in (archive, feed):
        f.unlink(missing_ok=True)

    run("zig", "build", "test")
    run("zig", "build", "test", *ZIG_FLAGS)
    run("zig", "build", "install", "setup", *ZIG_FLAGS, "--prefix", BUILD)
    keep_symbols(DIST / f"{name}-symbols")
    if not WINDOWS:
        check_glibc()

    build_files = builds()
    text = (ROOT / "tools/release" / README).read_text(encoding="utf-8")
    for key, value in {"VERSION": version, "COMMIT": commit, "BUILDS": ", ".join(build_files)}.items():
        text = text.replace(f"@{key}@", value)
    (BUILD / "README.txt").write_text(text, encoding="utf-8", newline="\r\n" if WINDOWS else "\n")

    files = contents(build_files)
    for rel, src in files.items():
        dest = folder / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(src, dest)
        dest.chmod(0o755 if rel in BINARIES else 0o644)
    manifest = {
        "format": 1,
        "name": "helicord",
        "version": version,
        "target": TARGET,
        "commit": commit,
        "discord_builds": list(build_files),
        "files": [{"path": rel, "size": (folder / rel).stat().st_size, "sha256": sha256(folder / rel)}
                  for rel in sorted(files)],
    }
    dump(folder / "manifest.json", manifest)
    check(folder, files)

    make_archive(folder, archive, int(git("log", "-1", "--format=%ct")))
    try_out(archive, name)
    dump(feed, manifest | {"archive": {"name": archive.name, "size": archive.stat().st_size, "sha256": sha256(archive)}})

    shutil.rmtree(BUILD)

    print(f"\n{name} (commit {commit[:12]}{', dirty' if dirty else ''})")
    for path in (archive, feed):
        print(f"  {path.relative_to(ROOT)}  {path.stat().st_size:,} bytes  {sha256(path)}")


if __name__ == "__main__":
    main()
