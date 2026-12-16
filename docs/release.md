# Releases, installing and updating

Nothing is published yet. This is the local half: one command makes a release, and the installer
in it can install, update, roll back and uninstall.

## Make a release

    uv run tools/release/release.py

It refuses uncommitted changes (`--allow-dirty` overrides, and marks the commit `-dirty`). It runs
the tests in debug and in the release mode, builds, collects an explicit list of files, checks them,
zips them, and installs and uninstalls the zip once in a temporary folder. About two minutes the
first time, most of it wxWidgets; under a minute after that.

It makes the release for the system it runs on. For Linux, from here: `tools/live/linux.sh release`
(see "On Linux").

The version is `.version` in `build.zig.zon` and nowhere else: the core, the launcher, the installer
and the file names take it from there. To release, change it, commit, run the command.

Output, in `local/dist/` (gitignored):

| File | For |
|------|-----|
| `helicord-<version>-windows-x64.zip` | what users download |
| `helicord-windows-x64.json` | what the updater reads: the manifest plus the zip's name, size and hash |
| `helicord-<version>-windows-x64/` | the zip's contents, unpacked |
| `helicord-<version>-windows-x64-symbols/` | PDBs of this exact build, for crash dumps. Keep them, don't ship them |

Inside the zip: `helicord-setup.exe` (the window), `helicord-install.exe` (the same from a command
line), `helicord-launcher.exe`, `helicord.dll`, `builds/*.toml`, `README.txt`, `LICENSE.txt`,
`licenses/` and `manifest.json` (version, commit, supported Discord builds, and the size and sha256
of every file).

### On Linux

The same script gives `helicord-<version>-linux-x64.tar.gz` (tar, because it keeps which files can be
run), `helicord-linux-x64.json`, and a `-symbols/` folder with the debug information stripped from
what ships. The files are `helicord-setup`, `helicord-install`, `helicord-launcher` and `libhelicord.so`.

It has to run on Linux, because the window needs GTK 3's headers and libraries:

- Zig of the version `build.zig.zon` asks for, on the `PATH`
- Ubuntu: `apt install libgtk-3-dev cmake ninja-build binutils python3`

`linux.sh release` sends HEAD to the machine in `LINUX_HOST`, runs the script there in
`~/helicord-src`, and copies the result to `local/dist/`.

The launcher and the command line are static (musl) and need nothing. The window needs GTK 3, and
like the core it's built for glibc 2.31, whatever the machine it's built on has: Zig brings its own
list of what each glibc version contains. `release.py` checks the result.

GTK and GLib are different: the window takes their headers and libraries from the machine, and newer
headers can call functions that older systems don't have. So a release to publish comes from CI, which
builds in a `debian:12` container. One made on a newer system is fine for trying things there.

### On GitHub

`.github/workflows/build.yml` runs the script on both systems for every push and pull request, and
keeps the archives and symbols with the run. Pushing a tag `v<version>`, which has to match
`build.zig.zon`, also publishes them as a GitHub release, with the text in
`.github/release-notes.md`. Change the version, push, wait for that run to pass, then tag.

### What the script checks

- The folder holds exactly the files in `contents()`, and build files are taken from git, so a stray
  file or anything from `local/discord/` or `local/dumps/` can't get in. To ship a new file, add it there.
- Only our four binaries may be executables, and no file may be over 24 MB (Discord.exe is 500 MB).
- No file contains this machine's user name, home folder or repo path. This caught wxWidgets
  embedding its source and install paths, which is what the `/d1trimfile` and prefix in `wx.py` are for.
- The frida-gum in `build.zig.zon` is the version that `install/licenses/README.txt` names.

### Repeatability

Rebuilding the same commit gives the same files except for a build id in `helicord.dll` and
`helicord-setup.exe`: 20 bytes that the linker derives from the PDB, which isn't stable. The zip
is sorted and uses the commit's time, so it adds no differences of its own. Building without symbols
would probably fix the rest, but then crash dumps couldn't be read.

## Dependencies

- **frida-gum 17.31.1**: `zig build` downloads Frida's devkit and checks its hash, both from
  `build.zig.zon`.
- **Oniguruma 6.9.10**: the same way, and `build.zig` compiles it. Its repository is archived, so there
  won't be a newer one.
- **wxWidgets 3.4.0**: `uv run tools/release/wx.py` downloads the source release, checks its sha256
  and builds a static library into `local/deps/wxwidgets/` with Visual Studio 2022's own CMake and
  Ninja. The official binaries are DLLs only. `release.py` runs it when needed.

`zig build` and `zig build test` don't need wxWidgets. Only `zig build setup` does.

When a version changes, update `install/licenses/README.txt` and `README-linux.txt` too.

## The installer

`install/setup.zig` does the work. `install/main.zig` is the command line and `install/capi.zig`
with `install/gui/` the window (wxWidgets, C++), both thin.

Everything goes in `%APPDATA%\helicord`, and a copy of the launcher takes the place of the client
(`docs/design.md`, "Taking the client's place"). Only when that can't be done is there a "Helicord" shortcut in
the Start menu.
On Linux that's `~/.local/share/helicord` and `~/.local/share/applications/helicord.desktop`
(`XDG_DATA_HOME` counts). `install/windows.zig` and `install/linux.zig` hold what differs.
`installed.json` there is the release's manifest: it says which files are ours. Uninstalling removes
those and leaves `settings.json`, `dont-warn.txt`, logs and `plugins\`, unless asked (`--purge`, or the box in the window). Files the
new version no longer has are removed on update. A manifest may not name anything in `plugins\`,
`settings.json`, `dont-warn.txt`, a log, or a path outside the folder.

The installer refuses a home folder inside it, including
through a junction.

### Finding Discord on Linux

Packages put it in different places. `launcher/find_linux.zig`, which the launcher uses too, tries
`HELICORD_DISCORD`, then `discord.txt` in our folder, the `PATH`, and the folders and names that Equilotl
(Equicord's installer) looks through. It knows Discord by `bin/discord-phoenix`, or the newest
`phoenix-<version>` folder that has one. If that finds nothing, `--discord` or "Find Discord..." in the
window says where it is, and installing writes that to `discord.txt`.

Whether Phoenix's packages really use these places is a guess until there are some: Equilotl's
list is from the old client. Flatpak and Snap are left out: Discord runs in a sandbox there, without our files.

### How a change is applied

1. Every file of the release is checked against the manifest.
2. Files that differ from what's installed are copied to `.update-<n>\new` and hashed again.
   Unchanged ones are skipped. Build files are compiled into `helicord.dll`, so a release that only
   adds one still replaces the DLL.
3. If a file to be replaced is in use, it stops here: "Quit Discord". Linux has no such limit: a running
   Discord keeps the old file until it's restarted.
4. `journal.json` is written, then each old file moves to `.update-<n>\old` and the new one takes its
   place. `installed.json` is the last.
5. The journal is deleted. That's the moment the change counts.

If a step fails, everything moves back. If the process is killed, the next install, update or
uninstall finds the journal and moves everything back first.

Replacing or removing the installed `helicord-setup.exe` while it's the one running works (Windows
lets a running exe be renamed), but the old copy stays in `.update-<n>` until the next run. After an
uninstall started that way, that folder is left for the user to delete.

### Trying it without touching the real install

    helicord-install install --home T\home --start-menu T\menu

`--discord` and `--payload` work the same way, and each has a variable (`HELICORD_HOME`,
`HELICORD_START_MENU`, `HELICORD_DISCORD`, `HELICORD_PAYLOAD`), which is how to redirect the window. With
another home and no Start menu folder given, no shortcut is made or removed, and the client is
left alone unless `--discord` says which one. To try that, make a folder with a
`phoenix-<version>\Discord.exe` in it that a build file matches.

## Updates

`helicord-install check` and `update`, and the window's "Check for updates", read the `.json` file from
a URL or path, compare versions, download the zip named in it from the same place, check its size
and sha256, unpack it, check every file in it, and install as above.

Discord itself checks too (`core/updates.zig`): 20 seconds after it starts and then every six hours,
or from the button on the Helicord page's Updates tab. There the user also picks what happens by
itself, `"updates"` in `settings.json`:

| | |
|---|---|
| `notify` (default) | a notice in the corner offers the new version |
| `auto` | it's installed, then the notice offers to restart Discord |
| `off` | nothing, only the button |

The core doesn't connect to anything: it runs `helicord-install check --report` or `update --report`,
which writes what came of it to `update.json` beside it. So TLS stays out of Discord's process. Windows
uses WinHTTP, Linux Zig's own TLS with the system's certificates. The new version loads when Discord
restarts. When the launcher has no build file for the installed Discord, it looks for an update too,
before saying that this version isn't supported. Dev runs never check by themselves.

The location is `default_update_source` in `install/setup.zig`. `--from` and `HELICORD_UPDATE_URL`
override it. To try it:

    helicord-install update --from local\dist\helicord-windows-x64.json --home T\home

Only https is accepted (plain http only for localhost). The request carries `helicord-update/<version>`
as its User-Agent and nothing else about the user.

### Still open

Decide on signing. The sha256 comes from the same place as the zip, so it protects against a damaged
download, not against someone who can change the release. An Ed25519 signature over the `.json`,
with the public key in the installer, would (`std.crypto.sign.Ed25519`); copies installed before
that won't check it. With `auto`, such a change would reach people without a question. Separately,
unsigned exes get a SmartScreen warning, and a launcher that loads a DLL into another process may be
flagged by antivirus; a code signing certificate helps with the first.
