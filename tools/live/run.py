"""Attach to a running Discord Phoenix and load a frida script.

    uv run --project tools/live tools/live/run.py <script.js> [--seconds N] [--pid PID]
    uv run --project tools/live tools/live/run.py <script.js> --spawn <Discord.exe>
    ... --param KEY=VALUE     for the script's rpc.exports.init

--spawn starts Discord suspended, loads the script, then resumes it, so hooks
see startup. Quit Discord fully first (tray icon, Quit): a second instance
hands off to the running one and exits.

Messages the script sends are printed one per line. The process is left as it
was when we detach: frida removes its hooks.

This is a development tool only. Helicord itself never ships frida scripts; the
core does its hooking from the injected DLL.
"""

import argparse
import msvcrt
import sys
import time
from pathlib import Path

import frida

# Two frida sessions hooking the same functions crashed Phoenix once (one
# detached while the other still held hooks), so only one runs at a time.
# The second once Helicord is installed (docs/design.md, "Taking the client's place").
NAMES = ("discord.exe", "discord.original.exe")

# Windows drops the lock when the process ends, however it ends.
lock = open(Path(__file__).with_name(".session.lock"), "w")


def take_lock() -> None:
    try:
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
    except OSError:
        sys.exit("another run.py is attached; stop it first")


def find_phoenix(device: frida.core.Device) -> int:
    procs = [p for p in device.enumerate_processes() if p.name.lower() in NAMES]
    if not procs:
        sys.exit("Discord.exe is not running")
    if len(procs) > 1:
        names = ", ".join(str(p.pid) for p in procs)
        sys.exit(f"several Discord.exe processes ({names}); pass --pid")
    return procs[0].pid


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("script")
    ap.add_argument("--pid", type=int)
    ap.add_argument("--spawn", metavar="EXE", help="start this exe suspended instead of attaching")
    ap.add_argument("--seconds", type=float, default=60, help="how long to stay attached")
    ap.add_argument(
        "--param", action="append", default=[], metavar="KEY=VALUE",
        help="passed to the script's rpc.exports.init(params), if it has one",
    )
    args = ap.parse_args()
    # Element labels are user content: emoji, CJK, anything.
    sys.stdout.reconfigure(encoding="utf-8")
    params = dict(p.split("=", 1) for p in args.param)

    take_lock()
    device = frida.get_local_device()
    if args.spawn:
        pid = device.spawn([args.spawn])
    else:
        pid = args.pid or find_phoenix(device)
    session = device.attach(pid)
    with open(args.script, encoding="utf-8") as f:
        script = session.create_script(f.read())

    def on_message(message, data):
        if message["type"] == "send":
            print(message["payload"], flush=True)
        else:
            print(message.get("stack") or message, file=sys.stderr, flush=True)

    script.on("message", on_message)
    script.load()
    if "init" in script.list_exports_sync():
        script.exports_sync.init(params)
    if args.spawn:
        device.resume(pid)
    print(f"attached to {pid}, listening for {args.seconds:g}s", file=sys.stderr, flush=True)
    try:
        time.sleep(args.seconds)
    except KeyboardInterrupt:
        pass
    finally:
        try:
            # Messages sent from dispose() are lost in the unload, so scripts
            # put their summaries in finish(), which returns text.
            if "finish" in script.list_exports_sync():
                print(script.exports_sync.finish(), flush=True)
            script.unload()
            session.detach()
        except frida.InvalidOperationError:
            print("target went away before detach", file=sys.stderr)


if __name__ == "__main__":
    main()
