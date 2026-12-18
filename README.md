# Helicord

A client mod for Discord Phoenix. It's written in Zig, and most of its
plugins are ported from [Vencord](https://github.com/Vendicated/Vencord) and
[Equicord](https://github.com/Equicord/Equicord).

Alpha software

## Install

Get the [latest release](https://github.com/centuryofimage/helicord/releases/latest) 

- **Windows:** quit Discord and run `helicord-setup.exe`
- **Linux:** quit Discord and run `./helicord-setup`, which needs GTK 3, or `./helicord-install install`
  in a terminal. Discord from Flatpak or Snap isn't supported yet.

Helicord loads into Discord while it runs. On Windows it takes the place of `Discord.exe` in the folder
of the current version, so your usual shortcuts work; uninstalling puts the original back. After an
update of Discord, run the installer again.

Helicord tells you when there is a new version; the Updates tab on its page in Discord's settings can
install it, or make that automatic.

## Plugins

 - AlwaysTrust
 - BetterYouTubeEmbeds
 - CharacterCounter
 - ClearURLs
 - Declutter
 - FixSpotifyEmbeds
 - GameActivityToggle
 - HideQuests
 - MemberCount
 - MessageLatency
 - MessageLogger
 - NoMiddleClickPaste
 - NoSystemBadge
 - NotificationVolume
 - OpenInApp
 - PlatformIndicators
 - SendTimestamps
 - ServerListIndicators
 - SilentMessageToggle
 - SilentTyping
 - TextReplace
 - TypingIndicator
 - Unindent
 - UserVoiceShow
 - VcNarrator

## Building

`zig build` and `zig build test`, with the Zig version in `build.zig.zon`, plus Visual Studio 2022 Build
Tools on Windows. [docs/release.md](docs/release.md) covers releases, and
[docs/plugins.md](docs/plugins.md) writing a plugin.

## License

GPL-3.0-or-later. Helicord isn't made or endorsed by Discord, and client mods are against its terms of
service.
