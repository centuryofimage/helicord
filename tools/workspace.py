# /// script
# requires-python = ">=3.12"
# ///
"""Recreate what git doesn't hold: local/, pinned to the versions we use.

    uv run tools/workspace.py                 what's here and what's missing
    uv run tools/workspace.py setup PART...   get it; `setup all` for everything

Building and testing Helicord needs none of it, only Zig and Visual Studio 2022 Build Tools:
`zig build` fetches frida-gum by itself.
"""

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REFS = ROOT / "local/ref"

# Read for porting and for GPUI's logic. Zed is huge, so only what GPUI needs is checked out.
REPOS = {
    "vencord": ("https://github.com/Vendicated/Vencord.git", "7d6d15f29979cd557232362909290060dbc22cdc", []),
    "equicord": ("https://github.com/Equicord/Equicord.git", "09159f4389993358e59238000783df574d0d1f45", []),
    "zed": ("https://github.com/zed-industries/zed.git", "cd585371e8bf275664f4ae3434bb1e0a7fe6b7e9",
            [f"crates/{c}" for c in (
                "bench_metrics", "collections", "gpui", "gpui_macros", "gpui_platform", "gpui_shared_string",
                "gpui_util", "gpui_windows", "http_client", "refineable", "scheduler", "sum_tree", "util", "zlog",
                "ztracing", "ztracing_macro")]),
}


def run(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, check=True, **kw)


def output(*cmd) -> str:
    if not shutil.which(cmd[0]):
        return ""
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, capture_output=True, text=True).stdout.strip()


# Each part: what it's for, is it here, get it.

def zig_version() -> str:
    return re.search(r'minimum_zig_version = "(.+?)"', (ROOT / "build.zig.zon").read_text(encoding="utf-8"))[1]


def has_zig() -> bool:
    return output("zig", "version") == zig_version()


def get_zig():
    sys.exit(f"install Zig {zig_version()} from https://ziglang.org/download and put it on PATH")


def builds() -> list[str]:
    return [p.stem for p in (ROOT / "builds").glob("*.toml")]


def has_discord() -> bool:
    return all((ROOT / "local/discord" / v / "win-x64").is_dir() for v in builds())


def get_discord():
    run("uv", "run", "tools/distro/distro.py", "fetch", "supported")


def has_refs() -> bool:
    return all((REFS / name).is_dir() and output("git", "-C", REFS / name, "rev-parse", "HEAD") == commit
               for name, (_, commit, _) in REPOS.items())


def get_refs():
    for name, (url, commit, folders) in REPOS.items():
        repo = REFS / name
        if not repo.is_dir():
            run("git", "init", "-q", repo)
            run("git", "-C", repo, "remote", "add", "origin", url)
        if folders:
            run("git", "-C", repo, "sparse-checkout", "set", *folders)
        run("git", "-C", repo, "fetch", "-q", "--depth=1", "--filter=blob:none", "origin", commit)
        run("git", "-C", repo, "checkout", "-q", "--detach", commit)


def has_wx() -> bool:
    return (ROOT / "local/deps/wxwidgets/stamp.json").is_file()


def get_wx():
    run("uv", "run", "tools/release/wx.py")


def rust() -> str:
    return re.search(r'channel = "(.+?)"', (ROOT / "lab/rust-toolchain.toml").read_text(encoding="utf-8"))[1]


def has_rust() -> bool:
    return f"{rust()}-" in output("rustup", "toolchain", "list")


def get_rust():
    run("rustup", "toolchain", "install", rust(), "--component", "rust-src", "--component", "llvm-tools")


PARTS = {
    "zig": ("build and test Helicord", has_zig, get_zig),
    "discord": ("make build files for new versions", has_discord, get_discord),
    "refs": ("port plugins, read GPUI", has_refs, get_refs),
    "wx": ("the installer window and releases (Visual Studio 2022)", has_wx, get_wx),
    "rust": ("lab/: Rust type layouts", has_rust, get_rust),
}


def main():
    ap = argparse.ArgumentParser(description="Recreate what git doesn't hold.")
    sub = ap.add_subparsers(dest="cmd")
    sub.add_parser("setup").add_argument("parts", nargs="+", choices=[*PARTS, "all"])
    a = ap.parse_args()
    if not a.cmd:
        for name, (purpose, here, _) in PARTS.items():
            print(f"{'ok     ' if here() else 'missing'} {name:8} {purpose}")
        return
    for name in PARTS if "all" in a.parts else a.parts:
        _, here, get = PARTS[name]
        if not here():
            print(f"{name}:", flush=True)
            get()


if __name__ == "__main__":
    main()
