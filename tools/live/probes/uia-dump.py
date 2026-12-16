"""Dump Phoenix's accessibility tree through Windows UI Automation.

    uv run --project tools/live tools/live/probes/uia-dump.py [--depth N] [--match TEXT] [--names]

Read-only: nothing is injected. GPUI reports every element that has an ID and
a role to AccessKit, and AccessKit's Windows adapter serves it over UIA, so
this is the closest thing Phoenix has to a DOM. Columns: control type,
AutomationId (GPUI's accessibility_id / author_id). --names adds each element's
name, which holds people's names and messages: test account only.
"""

import argparse
import subprocess
import sys

import uiautomation as uia


def discord_pids() -> set[int]:
    out = subprocess.run(
        ["tasklist", "/FI", "IMAGENAME eq Discord*", "/FO", "CSV", "/NH"],
        capture_output=True, text=True,
    ).stdout
    return {int(row.split('","')[1]) for row in out.splitlines() if row.startswith(('"Discord.exe"', '"Discord.original.exe"'))}


def find_window() -> uia.Control:
    pids = discord_pids()
    if not pids:
        sys.exit("Discord.exe is not running")
    for w in uia.GetRootControl().GetChildren():
        if w.ProcessId in pids:
            return w
    sys.exit(f"no top-level window belongs to Discord.exe ({sorted(pids)})")


def walk(ctrl: uia.Control, depth: int, max_depth: int, match: str | None, names: bool, out: list[str]) -> None:
    line = f"{'  ' * depth}{ctrl.ControlTypeName[:-7] if ctrl.ControlTypeName.endswith('Control') else ctrl.ControlTypeName}"
    if ctrl.AutomationId:
        line += f"  #{ctrl.AutomationId}"
    if names and ctrl.Name:
        line += f"  {ctrl.Name!r}"
    if match is None or match.lower() in line.lower():
        out.append(line)
    if depth >= max_depth:
        return
    for child in ctrl.GetChildren():
        walk(child, depth + 1, max_depth, match, names, out)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--depth", type=int, default=40)
    ap.add_argument("--match", help="only print lines containing this text")
    ap.add_argument("--names", action="store_true", help="print element names too")
    args = ap.parse_args()

    win = find_window()
    print(f"window: {win.ClassName!r} pid {win.ProcessId}", file=sys.stderr)
    out: list[str] = []
    walk(win, 0, args.depth, args.match, args.names, out)
    sys.stdout.reconfigure(encoding="utf-8")
    print("\n".join(out))
    print(f"{len(out)} nodes", file=sys.stderr)


if __name__ == "__main__":
    main()
