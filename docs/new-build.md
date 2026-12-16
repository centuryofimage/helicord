# When Discord ships a new build

The launcher starts an unknown build without Woycord, so until there's a build file nothing works
but nothing breaks either.

1. Get the new exe. `tools/distro/distro.py check` shows the latest version on every platform and
   `fetch` downloads it, without touching the installed Discord.
2. Write the build file from the newest one we have (a few seconds):

       zig build -Doptimize=ReleaseFast
       zig-out/bin/port-build <old exe> builds/<old>.toml <new exe> <new> builds/<new>.toml > local/dumps/port.tsv

3. `zig build` names the first address the core needs and `port-build` wasn't sure of. Look at that
   entry's line in `local/dumps/port.tsv`, and find it with its `find` line (`find-fn <new exe>
   builds/<old>.toml <entry>`) or its `how`. Add it, and improve the `find` or `how` if it misled
   you. Repeat until it builds.
4. Check the struct offsets at the end of `local/dumps/port.tsv`. One clear winner with many votes that
   equals the old value is fine. For the rest, the `constants` column of functions that use the same
   struct shows whether its fields moved.
5. Try it live: `tools/live/dev-run.sh` on that build, then the Woycord page, a plugin with a button,
   one in a list, a tooltip, sending a message.

A wrong address usually crashes Discord or does nothing. A wrong offset can fail quietly, so step 4
matters more than it looks.

## How it went: 2.0.101321 to 2.0.101652

Of the 26 addresses the core uses, 23 were found and marked sure. The 3 left were all on the
settings page: Discord recompiled that crate differently, with more inlined. One offset had moved
(`user_settings.own_user`).

Run live on 2026-12-15, and every address worked: the Woycord page and its switches, the version
line, buttons and tooltips, the member list, typing dots, deleted and edited messages, hiding
typing, changing a sent message, the activity setting, and the call timer. The one thing that
looked broken, typing dots missing on a channel, was an old bug of ours (`ownKey` in
`core/watch.zig`).

## Other platforms

`port-build` needs two builds for the same platform, so it can't make the first Linux or macOS file.
That one comes from `find-fn`, which works on Linux x86_64 today; `lab/drafts/` has what it found.
What else a port needs:

- Linux: a launcher (`launcher/linux.zig`; `LD_PRELOAD` may be enough), the core's Windows calls
  (`VirtualProtect`, `VirtualQuery`, module lookup) behind small interfaces, and frida-gum's Linux
  devkit. Rust's calling convention follows System V there, so functions that take or return
  structs need checking one by one.
- macOS: a Mach-O reader and arm64 reference scanning in `tools/binary.zig`. Loading into a signed,
  hardened app is an open question.
