# /// script
# requires-python = ">=3.12"
# dependencies = ["brotli==1.2.1"]
# ///
"""Write the build file for a new Discord version from the last one we support.

    uv run tools/distro/port.py [VERSION] [--from OLD] [--out FILE]

VERSION is the latest by default. Fetches both versions, carries the addresses over two ways
(port-build compares code, find-fn searches by description), checks what it can about the rest,
and runs the tests. Prints what's left for a person, and exits with 1 if anything is.

The report is also in local/dumps/port-<version>.txt, with port-build's table next to it.
docs/new-build.md says what to do with it.
"""

import argparse
import re
import struct
import subprocess
import sys
import tomllib
from pathlib import Path

import distro

ROOT = distro.ROOT
ENTRIES = ROOT / "core/entries.toml"
BIN = ROOT / "local/tools/bin"
WORK = ROOT / "local/dumps"


def tool(name: str, *args) -> list[list[str]]:
    """Run one of our TSV tools. find-fn exits with 1 when it misses one, which isn't an error here."""
    r = subprocess.run([BIN / name, *args], cwd=ROOT, capture_output=True, text=True, encoding="utf-8")
    if not r.stdout:
        sys.exit(f"{name} failed: {r.stderr.strip()[-500:]}")
    return [line.split("\t") for line in r.stdout.splitlines()]


class Exe:
    """Just enough of a PE file to read its identity and the data at an address."""

    def __init__(self, path: Path):
        self.bytes = path.read_bytes()
        pe = self.u32(0x3C)
        sections, optional = struct.unpack_from("<H12xH", self.bytes, pe + 6)
        self.base = struct.unpack_from("<Q", self.bytes, pe + 48)[0]
        # What launcher/build_id.zig compares.
        self.identity = {
            "pe_hash": self.u32(pe + 8),
            "pe_checksum": self.u32(pe + 24 + 64),
            "size_of_image": self.u32(pe + 24 + 56),
        }
        self.sections = [struct.unpack_from("<III", self.bytes, pe + 24 + optional + 40 * i + 12) for i in range(sections)]

    def u32(self, at: int) -> int:
        return struct.unpack_from("<I", self.bytes, at)[0]

    def read(self, va: int, size: int) -> bytes:
        for rva, raw_size, raw in self.sections:
            if rva <= va - self.base < rva + raw_size:
                at = raw + va - self.base - rva
                return self.bytes[at : at + size]
        return b""


class Port:
    def __init__(self, old: str, new: str):
        self.old, self.new = old, new
        self.old_file = ROOT / f"builds/{old}.toml"
        self.old_exe, self.new_exe = distro.exe(old), distro.exe(new)
        self.addresses: dict[str, int] = {}
        self.values: dict[str, int] = {}
        # What a person has to look at, and what went by itself.
        self.todo: list[str] = []
        self.done: list[str] = []

    def find_addresses(self) -> None:
        rows = tool("port-build", self.old_exe, self.old_file, self.new_exe)
        (WORK / f"port-{self.new}.tsv").write_text("\n".join("\t".join(r) for r in rows), encoding="utf-8")
        split = rows.index(next(r for r in rows if r[0] == "value"))
        found = {r[0]: int(r[2], 16) for r in tool("find-fn", self.new_exe, ENTRIES) if r[1] in ("same", "moved", "new")}

        both = by_code = by_find = 0
        for name, verdict, _, new, *_ in (r for r in rows[1:split] if len(r) > 3):
            code = int(new, 16) if verdict == "sure" else None
            find = found.get(name)
            if code and find and code != find:
                self.todo.append(f"{name}: port-build says 0x{code:x}, find-fn 0x{find:x}; left out")
            elif code or find:
                self.addresses[name] = code or find
                both += bool(code and find)
                by_code += not find
                by_find += not code
            else:
                guess = f"; port-build's guess is {new}" if new != "-" else ""
                self.todo.append(f"{name}: not found{guess}")
        self.done.append(f"addresses: {both} found both ways, {by_code} by code only, {by_find} by description only")
        self.check_values(rows[split + 1 :])

    def check_values(self, rows: list[list[str]]) -> None:
        """Struct offsets, where the code that still matches now has another number in their place."""
        unchecked = []
        for name, old, votes in (r for r in rows if len(r) == 3):
            counts = [(int(v, 16), int(n)) for v, n in re.findall(r"0x([0-9a-f]+) \((\d+)\)", votes)]
            if not counts:
                unchecked.append(name)
                continue
            (best, n), was = counts[0], int(old, 16)
            if best != was:
                self.values[name] = best
                self.todo.append(f"{name}: was 0x{was:x}, {n} function(s) now use 0x{best:x}; written, but check it")
            elif n < 5:
                self.todo.append(f"{name}: only {n} function(s) confirm 0x{was:x}")
        self.done.append(f"offsets: the rest confirmed by code; too common to check, so kept: {', '.join(unchecked)}")

    def check_names(self, old: Exe, new: Exe, build: dict) -> None:
        """Element ids the slots look for have to exist in the new exe."""
        ids = {i for slot in build["slots"].values() for i in re.findall(r"#([a-z][\w-]*)", slot["selector"])}
        gone = [i for i in sorted(ids) if i.encode() in old.bytes and i.encode() not in new.bytes]
        self.todo += [f"slots: no element is called {i} any more" for i in gone]
        self.done.append(f"slots: {len(ids) - len(gone)} of {len(ids)} element ids are in the new exe")

    def check_kinds(self, old: Exe, new: Exe, build: dict) -> None:
        """Setting numbers: get_bool is a jump table, and a setting's case should read as before."""
        name = "user_settings.get_bool"
        if name not in self.addresses:
            return
        before = cases(old, build["user_settings"]["get_bool"]["va"])
        after = cases(new, self.addresses[name])
        for key, number in build["user_settings"]["kinds"].items():
            if number >= min(len(before), len(after)):
                self.todo.append(f"user_settings.kinds: can't read {key}'s case in get_bool")
            elif before[number] != after[number]:
                same = [str(i) for i, c in enumerate(after) if c == before[number]]
                self.todo.append(f"user_settings.kinds: {key} isn't {number} any more; maybe {', '.join(same) or 'gone'}")
            else:
                self.done.append(f"settings: {key} is still {number}")

    def write(self, out: Path, identity: dict) -> None:
        """The old file with new numbers. What wasn't found is left out, so the core won't build without it."""
        lines = [f"# Addresses for Discord Phoenix {self.new}. core/entries.toml says what each entry is."]
        for table in re.split(r"\n(?=\[)", self.old_file.read_text(encoding="utf-8"))[1:]:
            name = table[1 : table.index("]")]
            if name == "build":
                table = "\n".join(["[build]", f'version = "{self.new}"', *(f"{k} = 0x{v:x}" for k, v in identity.items())])
            elif "\nva = " in table:
                if name not in self.addresses:
                    continue
                table = re.sub(r"\nva = .*", f"\nva = 0x{self.addresses[name]:x}", table)
            elif name in self.values:
                table = re.sub(r"\nvalue = .*", f"\nvalue = 0x{self.values[name]:x}", table)
            lines += ["", table.strip()]
        out.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="")

    def test(self) -> None:
        r = subprocess.run(["zig", "build", "test"], cwd=ROOT, capture_output=True, text=True, encoding="utf-8")
        if r.returncode == 0:
            self.done.append("the core builds with it and the tests pass")
        else:
            errors = [line for line in r.stderr.splitlines() if "error:" in line]
            self.todo.append("zig build test fails: " + (errors[0] if errors else r.stderr.strip()[-300:]))


def cases(exe: Exe, va: int) -> list[bytes]:
    """The start of each case of a `match` compiled to a table of 32-bit offsets."""
    code = exe.read(va, 64)
    lea = re.search(rb"[\x48\x4c]\x8d[\x05\x0d\x15\x1d\x25\x2d\x35\x3d]", code)
    if not lea:
        return []
    table = va + lea.start() + 7 + struct.unpack_from("<i", code, lea.start() + 3)[0]
    out = []
    while len(out) < 256:
        target = table + struct.unpack("<i", exe.read(table + 4 * len(out), 4))[0]
        if abs(target - va) > 0x3000:
            break
        # Enough for the load of the setting's field, not for the jump after it.
        out.append(exe.read(target, 9))
    return out


def main() -> None:
    ap = argparse.ArgumentParser(description="Write the build file for a new Discord version.")
    ap.add_argument("version", nargs="?", default="latest")
    ap.add_argument("--from", dest="old", help="the version to start from (default: the newest one before it)")
    ap.add_argument("--out", type=Path, help="write there instead of builds/, and don't run the tests")
    a = ap.parse_args()

    new = distro.latest("win-x64")["version"] if a.version == "latest" else a.version
    out = a.out or ROOT / f"builds/{new}.toml"
    if out.exists():
        print(f"{out} is already there")
        return
    as_numbers = lambda v: [int(n) for n in v.split(".")]
    old = a.old or max((v for v in distro.supported() if as_numbers(v) < as_numbers(new)), key=as_numbers, default=None)
    if not old:
        sys.exit(f"no build file older than {new} to start from")

    for version in (old, new):
        distro.fetch(version)
    subprocess.run(["zig", "build", "tools", "-Doptimize=ReleaseFast", "--prefix", BIN.parent], cwd=ROOT, check=True)
    WORK.mkdir(parents=True, exist_ok=True)

    port = Port(old, new)
    build = tomllib.loads(port.old_file.read_text(encoding="utf-8"))
    old_exe, new_exe = Exe(port.old_exe), Exe(port.new_exe)
    port.find_addresses()
    port.check_names(old_exe, new_exe, build)
    port.check_kinds(old_exe, new_exe, build)
    port.write(out, new_exe.identity)
    if not a.out:
        port.test()

    report = [f"{old} -> {new}: {out}", "", *port.done, "", "To do:" if port.todo else "Nothing left but a live run."]
    report += [f"- {t}" for t in port.todo]
    (WORK / f"port-{new}.txt").write_text("\n".join(report) + "\n", encoding="utf-8")
    print("\n" + "\n".join(report))
    if port.todo:
        sys.exit(1)


if __name__ == "__main__":
    main()
