# Helicord

Helicord is a mod for Discord's Phoenix client, the new native desktop app. It adds plugins, many of
them ported from [Vencord](https://github.com/Vendicated/Vencord) and
[Equicord](https://github.com/Equicord/Equicord). It's written in Zig.

It's still in alpha, and Windows x64 only. The installer works, but there is no release to download
yet, so you have to build it.

Helicord loads into Discord when you start it from the Helicord shortcut. It doesn't change Discord's
files. Discord versions it doesn't know start without it; the ones it knows are in `builds/`.

## Build and try it

You need the Zig version named in `build.zig.zon`, and Visual Studio 2022 Build Tools.

    zig build
    zig build test
    zig-out\bin\helicord-install.exe install

Quit Discord, then start "Helicord" from the Start menu. Plugins are turned on and off on the Helicord
page in Discord's settings. `helicord-install.exe uninstall` removes it.

## Docs

- [docs/plugins.md](docs/plugins.md): writing a plugin
- [docs/ported-plugins.md](docs/ported-plugins.md): the plugins there are, and what they can't do yet
- [docs/design.md](docs/design.md): how it works
- [AGENTS.md](AGENTS.md): rules for working on it, and a list of the other docs
- [todo.md](todo.md): what's left

License: GPL-3.0-or-later, see [LICENSE](LICENSE).
