# Releases, installing and updating

Nothing is published yet. This is the local half: one command makes a release, and the installer
in it can install, update, roll back and uninstall.

## Make a release

    uv run tools/release/release.py

It refuses uncommitted changes (`--allow-dirty` overrides, and marks the commit `-dirty`). It runs
the tests in debug and in the release mode, builds, collects an explicit list of files, checks them,
zips them, and installs and uninstalls the zip once in a temporary folder. About two minutes the
first time, most of it wxWidgets; under a minute after that.

The version is `.version` in `build.zig.zon` and nowhere else: the core, the launcher, the installer
and the file names take it from there. To release, change it, commit, run the command.

Output, in `local/dist/` (gitignored):

| File | For |
|------|-----|
| `woycord-<version>-windows-x64.zip` | what users download |
| `woycord-windows-x64.json` | what the updater reads: the manifest plus the zip's name, size and hash |
| `woycord-<version>-windows-x64/` | the zip's contents, unpacked |
| `woycord-<version>-windows-x64-symbols/` | PDBs of this exact build, for crash dumps. Keep them, don't ship them |

Inside the zip: `woycord-setup.exe` (the window), `woycord-install.exe` (the same from a command
line), `woycord-launcher.exe`, `woycord.dll`, `builds/*.toml`, `README.txt`, `LICENSE.txt`,
`licenses/` and `manifest.json` (version, commit, supported Discord builds, and the size and sha256
of every file).

### What the script checks

- The folder holds exactly the files in `contents()`, and build files are taken from git, so a stray
  file or anything from `local/discord/` or `local/dumps/` can't get in. To ship a new file, add it there.
- Only our four binaries may be executables, and no file may be over 24 MB (Discord.exe is 500 MB).
- No file contains this machine's user name, home folder or repo path. This caught wxWidgets
  embedding its source and install paths, which is what the `/d1trimfile` and prefix in `wx.py` are for.
- `deps/frida-gum` is the version that `install/licenses/README.txt` names.

### Repeatability

Rebuilding the same commit gives the same files except for a build id in `woycord.dll` and
`woycord-setup.exe`: 20 bytes that the linker derives from the PDB, which isn't stable. The zip
is sorted and uses the commit's time, so it adds no differences of its own. Building without symbols
would probably fix the rest, but then crash dumps couldn't be read.

## Dependencies

Both go in `deps/` (gitignored).

- **frida-gum 17.31.1**: `frida-gum-devkit-17.31.1-windows-x86_64.tar.xz` from Frida's GitHub
  release, sha256 `5ee0f8d97842d39b01382806ba151fde14db632a14c2974b5b955ce0234ef291`, unpacked into
  `deps/frida-gum/`.
- **wxWidgets 3.4.0**: `uv run tools/release/wx.py` downloads the source release, checks its sha256
  and builds a static library with Visual Studio 2022's own CMake and Ninja. The official binaries
  are DLLs only. `release.py` runs it when needed.

`zig build` and `zig build test` don't need wxWidgets. Only `zig build setup` does.

When either version changes, update `install/licenses/README.txt` too.

## The installer

`install/setup.zig` does the work. `install/main.zig` is the command line and `install/capi.zig`
with `install/gui/` the window (wxWidgets, C++), both thin.

Everything goes in `%APPDATA%\woycord`, plus a "Woycord" shortcut to the launcher in the Start menu.
`installed.json` there is the release's manifest: it says which files are ours. Uninstalling removes
those and leaves `settings.json`, logs and `plugins\`, unless asked (`--purge`, or the box in the window). Files the
new version no longer has are removed on update. A manifest may not name anything in `plugins\`,
`settings.json`, a log, or a path outside the folder.

Nothing is written under Discord's folder. The installer refuses a home folder inside it, including
through a junction.

### How a change is applied

1. Every file of the release is checked against the manifest.
2. Files that differ from what's installed are copied to `.update-<n>\new` and hashed again.
   Unchanged ones are skipped, so a release that only adds a build file installs while Discord runs.
3. If a file to be replaced is in use, it stops here: "Quit Discord".
4. `journal.json` is written, then each old file moves to `.update-<n>\old` and the new one takes its
   place. `installed.json` is the last.
5. The journal is deleted. That's the moment the change counts.

If a step fails, everything moves back. If the process is killed, the next install, update or
uninstall finds the journal and moves everything back first.

Replacing or removing the installed `woycord-setup.exe` while it's the one running works (Windows
lets a running exe be renamed), but the old copy stays in `.update-<n>` until the next run. After an
uninstall started that way, that folder is left for the user to delete.

### Trying it without touching the real install

    woycord-install install --home T\home --start-menu T\menu

`--discord` and `--payload` work the same way, and each has a variable (`WOYCORD_HOME`,
`WOYCORD_START_MENU`, `WOYCORD_DISCORD`, `WOYCORD_PAYLOAD`), which is how to redirect the window. With
another home and no Start menu folder given, no shortcut is made or removed.

## Updates

`woycord-install check` and `update`, and the window's "Check for updates", read the `.json` file from
a URL or path, compare versions, download the zip named in it from the same place, check its size
and sha256, unpack it, check every file in it, and install as above. Nothing checks by itself.

The location is `default_update_source` in `install/setup.zig`. It's unset, so the window hides the
button. `--from` and `WOYCORD_UPDATE_URL` override it. To try it:

    woycord-install update --from dist\woycord-windows-x64.json --home T\home

Only https is accepted (plain http only for localhost). The request carries `woycord-update/<version>`
as its User-Agent and nothing else about the user.

### To go live

1. Pick a first version and make a release from a clean commit.
2. Upload the zip and the `.json` as assets of a GitHub release. The repository has to be public, or
   the files need another public place.
3. Set `default_update_source` to
   `https://github.com/centuryofimage/woycord/releases/latest/download/woycord-windows-x64.json`
   before building that release; installed copies only know the location they were built with. The
   zip's name resolves next to it.
4. Decide on signing. The sha256 comes from the same place as the zip, so it protects against a
   damaged download, not against someone who can change the release. An Ed25519 signature over the
   `.json`, with the public key in the installer, would (`std.crypto.sign.Ed25519`); it's easiest to
   add before the first release. Separately, unsigned exes get a SmartScreen warning, and a launcher
   that loads a DLL into another process may be flagged by antivirus; a code signing certificate
   helps with the first.
