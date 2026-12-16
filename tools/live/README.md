# Live tools

For working on a running Discord. Python goes through uv; the scripts marked `python` need only the
standard library.

| script | what it does |
|--------|--------------|
| `dev-run.sh` | build, install and (re)start Discord with the core, logging to `local/dumps/dev-run.log` |
| `reload.sh [seconds]` | build and swap the core in that Discord without a restart |
| `linux.sh start\|reload\|log\|shot` | the two above for Discord on a Linux machine, over ssh |
| `inspect.sh ID...` | print the Div tree under an id, with bounds |
| `testserver.sh COMMAND` | click and type in Discord, only while the test server is open |
| `shot.ps1 OUT [x y w h]` | screenshot without the server list, test account only |
| `bot.py COMMAND` | a second person in the test server: send, edit, delete, type (`python`) |
| `bot-watch.py [SECONDS]` | the events that bot receives, so what others see of you (`uv run`) |
| `setopt.py PLUGIN:KEY:JSON...` | set plugin options in `settings.json` (`python`) |
| `jiggle.sh [rounds]` | scroll and switch servers so Discord repaints |
| `run.py SCRIPT.js` | attach frida to Discord and run a probe |

`lib.sh` and `env.py` hold what the others share.

## Probes

`uv run --project tools/live tools/live/run.py tools/live/probes/NAME.js [--seconds N] [--param KEY=VALUE]`

The addresses in them are 2.0.101321's. For another build, replace them with the ones in
`builds/<version>.toml` first: hooking the wrong address can crash Discord.

| probe | what it finds or shows |
|-------|------------------------|
| `events.js` | gateway events as Discord applies them |
| `shapes.js` | key paths and types of each event's payload, and element ids with their parents |
| `dom-watch.js` | the Divs under an id; can add a text to one |
| `a11y-tree.js` | the accessibility tree as the core reads it, names included |
| `uia-dump.py` | the same tree from outside, through UI Automation; run it directly, not with `run.py` |
| `trace-calls.js` | every function one call of a function reaches |
| `find-by-args.js` | `gpui.paint_quad`, by the shape of its arguments |
| `find-div-layout.js` | `gpui.div_layout_closure`, from who calls the layout engine most |
| `find-author-id.js` | where a Div keeps its `author_id` |
| `find-tree-update.js` | `a11y.send_update`, by the shape of its argument |
| `find-input.js` | `gpui.dispatch_event`, from the window procedure |
| `input-tags.js` | the tag and fields of each kind of input event |
| `find-hitbox-fields.js` | `next_hitbox_id` and `mouse_hit_test` in the Window, by their values |
| `style-sample.js` | a plain `Style` for `gpui.style_template`, and how sizes are encoded |
| `any-element.js` | the four words of an `AnyElement` and its vtable |
