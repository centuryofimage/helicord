# Plugins

## A plugin's folder

```
plugins/<id>/
  plugin.zig   the plugin: `pub const plugin: woy.Plugin`, its callbacks, the license header
  README.md    what it does, what it uses (slots, settings), what isn't ported
plugins/devs.zig  authors with their Discord ids, like Equicord's Devs
```

build.zig builds every folder in `plugins/` into the core, so adding a plugin means adding a
folder. A plugin module can import `woycord` (`api/woycord.zig`, the Zig side of
`api/woycord.h`) and `devs`. It has no access to the core's files, so the header stays the only
boundary, for our Zig plugins and for DLL plugins in other languages alike.

Metadata is in `plugin`, like Equicord's `definePlugin`: `name`, `description`, `authors` (from
`devs`), `tags`. A ported plugin also keeps the original copyright, its authors and
`Ported from Equicord: src/plugins/<name>` with the commit in its header comment (AGENTS.md,
"Porting").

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
the Activity Privacy row's kind byte for the setting (see `how` in the build file).

## Slots instead of selectors

`add_element` takes a slot name such as `"user_area"`. Slots are `[slots.<name>]` in each build
file: a watcher selector and whether ours go first or last. A plugin can pass a raw selector
(`"#account-row > #el"`) while trying something out; once it works, add a slot so the selector
lives in the build file, where an update gets fixed in one place.

To add a slot: add its field to `slots` in `Build` (`core/builds.zig`), a `[slots.<name>]` entry
with a `how` to every build file, and its name to the list in `api/woycord.h`.

## User settings by name

`get_user_setting` and `set_user_setting` take the dotted name Equicord uses
(`status.show_current_game`). The build file's `[user_settings.kinds]` maps names to kinds, so
mapping another setting needs no code change: find its kind (docs/settings.md, "Reading and
writing user settings by kind") and add a line.
