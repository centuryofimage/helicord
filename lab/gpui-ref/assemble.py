"""Assemble a minimal cargo workspace holding upstream gpui and the crates it needs.

    uv run --no-project python lab/gpui-ref/assemble.py

Zed's own workspace lists 263 members, and our clone of it (local/ref/zed) is sparse
and blobless, so building gpui in place would fetch most of Zed. This copies
just the path-dependency closure of gpui (Windows deps only) into
lab/gpui-ref/crates, writes a root Cargo.toml whose [workspace.dependencies]
are Zed's minus crates we don't have, and reuses Zed's Cargo.lock so versions
match the commit. Missing crates are added to local/ref/zed's sparse checkout.

dev-dependencies are dropped from the copies: cargo resolves them for every
workspace member, and they pull in test-only crates we never build.
"""

import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path

HERE = Path(__file__).resolve().parent
ZED = HERE.parent.parent / "local/ref/zed"
OUT = HERE / "crates"
ROOT_CRATES = ["gpui"]


def git(*args: str) -> None:
    subprocess.run(["git", "-C", str(ZED), *args], check=True)


def zed_path_deps(root: dict) -> dict[str, str]:
    """Workspace dependency name -> crate dir, for path dependencies."""
    out = {}
    for name, spec in root["workspace"]["dependencies"].items():
        if isinstance(spec, dict) and "path" in spec:
            out[name] = spec["path"]
    return out


def dep_tables(manifest: dict):
    for key in ("dependencies", "build-dependencies"):
        yield manifest.get(key, {})
    for cfg, table in manifest.get("target", {}).items():
        # Keep Windows and unconditional cfgs; skip ones that only name other OSes.
        if re.search(r"windows|not\(", cfg) or not re.search(r"macos|linux|freebsd|wasm|android|ios|unix", cfg):
            for key in ("dependencies", "build-dependencies"):
                yield table.get(key, {})


def strip_dev_deps(text: str) -> str:
    """Remove [dev-dependencies] and [target.'...'.dev-dependencies] tables."""
    lines = text.splitlines(keepends=True)
    out, skipping = [], False
    for line in lines:
        header = re.match(r"\s*\[([^\]]+)\]\s*$", line)
        if header:
            skipping = header.group(1).strip().endswith("dev-dependencies")
        if not skipping:
            out.append(line)
    return "".join(out)


def main() -> None:
    root_text = (ZED / "Cargo.toml").read_text(encoding="utf-8")
    root = tomllib.loads(root_text)
    paths = zed_path_deps(root)
    by_dir = {v: k for k, v in paths.items()}

    needed: set[str] = set()
    queue = [f"crates/{c}" for c in ROOT_CRATES]
    while queue:
        d = queue.pop()
        if d in needed:
            continue
        needed.add(d)
        manifest_path = ZED / d / "Cargo.toml"
        if not manifest_path.exists():
            git("sparse-checkout", "add", d)
        manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
        for table in dep_tables(manifest):
            for name, spec in table.items():
                real = spec.get("package", name) if isinstance(spec, dict) else name
                if isinstance(spec, dict) and spec.get("workspace") and real in paths:
                    queue.append(paths[real])
                elif isinstance(spec, dict) and "path" in spec:
                    queue.append(str(Path(d, spec["path"]).as_posix()))
    needed = {str(Path(p).as_posix()) for p in needed}
    print(f"{len(needed)} crates: {', '.join(sorted(by_dir.get(p, p) for p in needed))}")

    if OUT.exists():
        shutil.rmtree(OUT)
    for d in sorted(needed):
        dst = HERE / d
        shutil.copytree(ZED / d, dst, ignore=shutil.ignore_patterns("target", "tests", "benches", "examples"), dirs_exist_ok=True)
        m = dst / "Cargo.toml"
        m.write_text(strip_dev_deps(m.read_text(encoding="utf-8")), encoding="utf-8")

    # Root manifest: Zed's, with members limited to what we copied and path
    # workspace deps that we don't have removed.
    keep = root_text
    keep = re.sub(r"(?s)^members = \[.*?\n\]", "members = [\n" + "".join(f'    "{d}",\n' for d in sorted(needed)) + "]", keep, count=1, flags=re.M)
    keep = re.sub(r"^default-members = \[[^\]]*\]\n?", "", keep, count=1, flags=re.M)
    out_lines = []
    for line in keep.splitlines(keepends=True):
        m = re.match(r'^([A-Za-z0-9_-]+)\s*=\s*\{[^}]*path\s*=\s*"([^"]+)"', line)
        if m and m.group(2) not in needed:
            continue
        out_lines.append(line)
    (HERE / "Cargo.toml").write_text("".join(out_lines), encoding="utf-8")
    shutil.copy(ZED / "Cargo.lock", HERE / "Cargo.lock")
    print(f"wrote {HERE / 'Cargo.toml'}")


if __name__ == "__main__":
    sys.exit(main())
