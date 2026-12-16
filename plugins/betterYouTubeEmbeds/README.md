# BetterYouTubeEmbeds

No ads in YouTube videos played in Discord, and videos that YouTube doesn't let Discord show (music
from UMG, for example) play anyway. Off by default. A change applies to videos opened after it.

Ported from Vencord's `src/plugins/betterYoutubeEmbeds.desktop` (authors coolelectronics, ImLvna and
V). Its two scripts are in `plugin.zig`, shortened: there's room for about 900 bytes. Not ported:
blocking ads in the Watch Together activity.

Uses: the `embed_script` callback.
