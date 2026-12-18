# Plugins

## A plugin's folder

```
plugins/<id>/
  plugin.zig   the plugin: `pub const plugin: heli.Plugin`, its callbacks, the license header
  README.md    what it does, what it uses (slots, settings), what isn't ported
plugins/devs.zig  authors with their Discord ids, like Equicord's Devs
```

build.zig builds every folder in `plugins/` into the core, so adding a plugin means adding a
folder. A plugin module can import `helicord` (`api/helicord.zig`, the Zig side of
`api/helicord.h`), `devs` and, for regexes, `oniguruma` (TextReplace shows how). It has no access to
the core's files, so the header stays the only boundary, for our Zig plugins and for DLL plugins in
other languages alike.

Metadata is in `plugin`, like Equicord's `definePlugin`: `name`, `description`, `authors` (from
`devs`), `tags`. A ported plugin also keeps the original copyright, its authors and
`Ported from Vencord: src/plugins/<name>` (or Equicord) with the commit in its header comment
(AGENTS.md, "Porting"), and gets a line in `docs/ported-plugins.md`.

A plugin starts off unless it sets `enabled_by_default`. Its tests run with `zig build test`; they
can use the API's types and helpers but have no Discord behind them.

## What breaks when Discord ships a new build

GameActivityToggle, sorted by layer:

| What | Where it lives | Changes |
|------|----------------|---------|
| A button whose icon shows `status.show_current_game` and whose click flips it | `plugins/gameActivityToggle/plugin.zig` | when the plugin changes |
| The setting's name → kind byte (22) | build file, `[user_settings.kinds]` | if Discord reorders the settings enum |
| The user area: `#account-row > #el`, ours first | build file, `[slots.user_area]` | when Discord renames element ids |
| Getter, setter, state lock, `Arc<Client>` capture, the settings offset | build file `[user_settings.*]`, `core/user_settings.zig` | addresses every build, code rarely |
| Element hosting: layout, hit test, hover, clicks, redraw | `core/plugins.zig`, `core/watch.zig`, `core/ui/input.zig` and the `[gpui.*]` entries | addresses every build |
| Theme colors (icon, hover, danger) | `core/ui/theme.zig` | when Discord restyles; to be read from Discord later |

So on a new build the plugin itself doesn't change. The build file needs new addresses (as for
the rest of the core), and the slot and kind entries need checking: the inspector for the slot,
the Activity Privacy row's kind byte for the setting (see `how` in `core/entries.toml`).

## Slots instead of selectors

`add_element` takes a slot name such as `"user_area"`. Slots are `[slots.<name>]` in each build
file: a watcher selector and whether ours go first or last. A plugin can pass a raw selector
(`"#account-row > #el"`) while trying something out; once it works, add a slot so the selector
lives in the build file, where an update gets fixed in one place.

To add a slot: add its field to `slots` in `Build` (`core/builds.zig`), a `[slots.<name>]` entry
to every build file, a `how` in `core/entries.toml`, and its name to the list in `api/helicord.h`.

## Hiding parts of Discord

`hide` takes away a Div and its children, always or where a callback says so, and what's beside it
closes the gap. Slots with `at = "itself"` are for this and can't hold elements. Declutter and
HideQuests are nothing but a list of slots and options.

## Embedded players

Videos from YouTube, TikTok and others play in a browser (CEF) that runs in other processes, without
Helicord. `embed_script` returns JavaScript that runs in those pages before their own (`core/embeds.zig`).
`window.top.postMessage({discordEmbedDiag: 'text'}, '*')` in it writes to Discord's log, which is the
way to debug one. Only for some players: from Spotify's page nothing is logged, so debug that one by
drawing on the page. Discord gives up on CEF until it restarts if it fails to start once. On Linux it
needs user namespaces, which Ubuntu's AppArmor only allows to programs it has a profile for.

## User settings by name

`get_user_setting` and `set_user_setting` take the dotted name Equicord uses
(`status.show_current_game`). The build file's `[user_settings.kinds]` maps names to kinds, so
mapping another setting needs no code change: find its kind (docs/settings.md, "Reading and
writing user settings by kind") and add a line.

## Events

`events` lists gateway event names and `event` gets them, on the UI thread, with the payload as
JSON (`heli.payload(T, arena, e)` parses the fields you name). READY never comes: its payload isn't
JSON. `edit_event` can change a payload in place before Discord sees it (MessageLogger does).
READY_SUPPLEMENTAL, right after it, has friends' presences and voice states. That only comes once per login, so a plugin that keeps a cache sets
`events_when_off`, or it would be empty when someone turns the plugin on later.

Payloads hold other people's messages. Don't log them.

## Messages you send

`edit_message` gets the text of each message you send, before it's shown or sent, and can change it
in place, up to `room` bytes: if it gets longer, the core gives Discord a bigger string. It runs on a
worker thread, with the same limits as `edit_event`. Editing a sent message doesn't go through it.
ClearURLs uses it. `edit_flags` does the same for flags such as @silent (SilentMessageToggle).

`composing` gets the text in the message box on every change, on the UI thread (CharacterCounter).

These callbacks can't ask for options. `options_changed` can: it runs at the start and after every
change, and leaves what they need in an atomic or behind `heli.Lock` (TextReplace).

## Sounds

`sound` is asked before each of Discord's own sounds plays (`core/sounds.zig`) and can change its
volume or drop it. Names include the sound pack: in December, mute is `winter_mute`. Voices, the
soundboard and embedded players don't go through it.

## Links you click

`trusts_link` is asked before Discord shows its "Leaving Discord" dialog (`core/links.zig`,
AlwaysTrust). `opens_link` is asked before a link opens and can open it itself, usually with
`api.openUrl`, which returns false when no app handles the link's scheme (OpenInApp).

## Commands Discord sends

`edit_command` gets each command Discord sends on the gateway, as JSON (`{"op":3,"d":{...}}`), on
Discord's threads, and can change it in place up to `room` bytes (`core/outgoing.zig`). IDENTIFY,
RESUME and anything with a token never come here. Nothing uses it yet; CustomRPC and
IgnoreActivities could.

## Things Discord does on its own

`blocks` is asked whether to stop one of a short list of things: `"badge"`, the unread count on the
taskbar and tray icons (NoSystemBadge), and `"primary_paste"`, pasting the selection with the middle
button on Linux (NoMiddleClickPaste). `core/blocks.zig` has the hooks.

## Speech

`api.say(text, voice, volume, rate)` speaks with the system's voices (SAPI on Windows,
speech-dispatcher on Linux, `os.Speaker`), on a thread of its own, queued behind what's still being
said. It does nothing for a plugin that's off (VcNarrator).

## Context menus

`add_menu_item`, from `start`, puts an item under Discord's own in the menu for a message, a
channel in the channel list, or someone in the member list. `shown` decides per menu (MessageLogger
only offers "Remove Message History" for messages that have one), `click` gets the same key as the
slot of that name. `danger` makes it red, like Discord's Delete Message. The menu closes by itself
afterwards.

How it works (`core/menus.zig`): a menu is a Div of rows called `cm<n>-root-<item>`, and Discord
places it by the size it has in its first frame. Right after a right click, the watcher looks
through the children of each Div being laid out for those ids; the rows are components there, but
the Div each turns into is already built a little further on in GPUI's arena. What was clicked
comes from invisible elements over messages, channels and members: GPUI's hit test is still the
previous frame's when the menu is built. A text channel's row has no id of its own; the core takes it
from the buttons at the row's end (`text_channel_row`), which are at the same height. A press on our row reaches Discord as one just beside the
menu, which closes it. The message and channel menus have been tried live, the member list's not yet. A message's menu is told from the
author's or a picture's by its `mark-unread` and `copy-link` rows.

## Elements in lists

A slot such as `member_name` matches once per row. `measure` is called for each with the row's key
(a user, channel or server id, as the slot's comment in `helicord.h` says); return 0 to add nothing
there. `draw` gets the same key from `api.elementKey(self)`.

Key pitfalls, both seen live:

- The DM list's rows carry the **channel** id. `api.dmUser(channel)` gives the user, read
  from the row's avatar. READY_SUPPLEMENTAL's `lazy_private_channels` was empty when tried live.
- GPUI lists keep the height they first measured for an item. An element that makes an item taller
  has to take its space from the first frame, or the next item overlaps it. Adding to the side is
  safe.

## Tooltips

Set `tooltip` on an element and fill in the text with `heli.setTooltip`; return 0 for none. It gets
the cursor's place in the element, and `about_*` narrows the tooltip to a part, as MemberCount does
for each count. The core draws it over the whole window (`core/ui/tooltip.zig`).

## Options

`options` takes `boolOption`, `intOption`, `selectOption` and `stringOption`. The plugin's page on
the Helicord page shows a control for each, `api.optionBool(key)` and friends read them, and the core
saves them in `%APPDATA%\helicord\settings.json` next to whether the plugin is on.

## Trying things out

- `tools/live/reload.sh` builds and swaps the core, plugins included, in the running Discord
  (`core/reload.zig`). Use this, not a restart: each restart is another gateway login. Events since
  login are replayed to the new plugins, except messages.
- `tools/live/dev-run.sh` starts that Discord: builds, installs, restarts it with the core and logs
  to `local/dumps/dev-run.log`. Needed once, and after a crash or a change to the launcher. The log says
  where each plugin's element first showed up.
- `tools/live/testserver.sh` clicks and types in Discord, only while the server in
  `TEST_SERVER` in `.env` is open. `tools/live/bot.py` is a second person there: it posts, edits,
  deletes (also in bulk) and types, with the token in `.env` (gitignored). The client handles your
  own deletions differently. `uv run tools/live/bot-watch.py` prints the events it gets, which is
  what others see of you. `tools/live/shot.ps1` takes screenshots without the server list.
- `tools/live/inspect.sh member '^home' 'ch-wrap*'` prints the Div tree under an id with bounds:
  the first with that id, the parent of it (`^`), or the first 8 (`*`). Ids and positions only.
- `zig build preview -- out.html [plugin name | updates | about]` draws the Helicord page without Discord.
