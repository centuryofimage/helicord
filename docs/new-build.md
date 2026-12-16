# When Discord ships a new build

The launcher starts an unknown build without Helicord, so until there's a build file nothing works
but nothing breaks either.

    uv run tools/distro/port.py

That fetches the latest version and the newest one we support (into `local/discord/`, without
touching the installed Discord), writes `builds/<new>.toml`, and runs the tests. It takes about half
a minute plus the download. A version can be named, and an existing build file is never overwritten.

It prints what it couldn't settle, under "To do". For each kind:

- **An address not found, or found in two places.** It's left out of the file, so `zig build` fails
  until it's there. Its `how` in `core/entries.toml` says what it is; `local/dumps/port-<new>.tsv` has
  what `port-build` saw. Add the address, then fix its `find` line, or give it one, so the next port
  finds it by itself.
- **An offset that moved or has few votes.** The number in the file is the best guess. The `constants`
  column of functions that use the same struct shows whether its fields moved.
- **An element id or a setting number that's gone.** Look at the new one with
  `tools/live/inspect.sh`, or at the cases of `user_settings.get_bool`.

Then try it live: `tools/live/dev-run.sh` on that build, then the Helicord page, a plugin with a
button, one in a list, a tooltip, sending a message. The core checks struct offsets as it uses them
(`core/offsets.zig`): look for `offsets:` lines. Each entry it checks says `ok` once it's been used,
or `wrong for this build` and what doesn't work because of it.

Nothing checks `settings.claimed_page`, `user_settings.settings_field`, the
`gpui.input_*` tags other than the mouse move, or where a slot puts things. Those take a look at the
screen: click and type on the Helicord page, and see that the activity button shows the real setting.

## How it went: 2.0.101321 to 2.0.101652

Done by hand with `port-build`, before `port.py`. 3 of the 31 addresses weren't found, all on the
settings page: Discord recompiled that crate differently, with more inlined. They have `find` lines
now, and `port.py` writes the same file by itself. One offset had moved (`user_settings.own_user`),
which is the one thing it still asks about.

Run live on 2026-12-15, and every address worked: the Helicord page and its switches, the version
line, buttons and tooltips, the member list, typing dots, deleted and edited messages, hiding
typing, changing a sent message, and the activity setting. The one thing that
looked broken, typing dots missing on a channel, was an old bug of ours (`ownKey` in
`core/watch.zig`).

## Other platforms

`port-build` needs two builds for the same platform, so it can't make the first Linux or macOS file.
That one comes from `cross-port`, which takes the exe and build file of a finished platform and the
exe of the new one, both of the same Discord version:

    cross-port <Discord.exe> builds/2.0.101652.toml <discord-phoenix>

It pairs functions by the strings and panic locations they use, and then by their calls. From Windows
to Linux it found 20 of our 26 addresses. It can't tell identical copies of a function
apart, and either will do. The rest were near a known one: `--address` lists a function's calls and
callers with their pairs. Data, and the jump in front of the claimed page's renderer, come from
`find-fn`.

What else a port needs:

- Linux: `zig build core launcher -Dtarget=x86_64-linux-musl` makes both. `tools/live/linux.sh` runs
  them on another machine over ssh, and reloads the core there like `reload.sh`.
  Rust's calling convention follows
  System V there, so compare the start of a function with the Windows one before hooking it:
  arguments come in rdi, rsi, rdx, rcx, r8, r9. Struct
  offsets are the same as on Windows, except GPUI's `Window`: its fields past 0x3990 are 0x20 further
  on. `insert_hitbox` shows that, since it uses many of them in the same order.
- macOS: a Mach-O reader and arm64 reference scanning in `tools/binary.zig`. Loading into a signed,
  hardened app is an open question.
