# Woycord design

Status: draft, 2026-12-12. Based on static reading of build 2.0.101321 only. Nothing here has been
tested against a running client yet.

## Goals

- Plugins that survive Discord updates. Phoenix is in beta and its internals will move every week.
- Nothing of Discord's is redistributed. We ship our own loader, core and data, and patch the user's
  install in memory.
- Plugin authors can port Equicord plugins without learning Phoenix internals.

## How it loads

Discord is started through our launcher; the installer makes a Start menu shortcut to it.

1. `woycord-setup.exe` (a window) or `woycord-install install`, both on `install/setup.zig`, copies `woycord-launcher.exe`, the core
   (`woycord.dll`) and the build files to `%APPDATA%\woycord`. Nothing goes under
   `%LOCALAPPDATA%\Discord`.
2. `woycord-launcher.exe` (`launcher/main.zig`) picks the newest `phoenix-<version>\Discord.exe` and
   reads its identity from the PE headers: `pe_hash` (the COFF timestamp, which Discord's
   reproducible builds fill with a content hash), `pe_checksum` and `size_of_image`. It compares
   them with the `[build]` table of every build file (`launcher/build_id.zig`).
3. No match: it starts Discord normally, so an unsupported build runs unmodified.
4. Match (`launcher/windows.zig`): it starts Discord suspended, calls `LoadLibraryW(woycord.dll)` on
   a remote thread, then the core's `woycord_init` export on a second one, and resumes the main
   thread. `woycord_init` runs outside the loader lock and before any of Discord's own code. If a
   step fails, Discord is resumed without woycord. Arguments pass through, and the outcome goes to
   `launcher.log`.

Why a launcher: Phoenix's load config sets `DependentLoadFlags = 0x800`
(`LOAD_LIBRARY_SEARCH_SYSTEM32`), so its imports only load from System32 and a proxy DLL next to the
exe is never picked up. That's a hardening choice we respect. A `version.dll` shim was built on
2026-12-13 and dropped on 2026-12-14 for this reason; the installer removes any copy it left behind.

The cost of starting it ourselves: Discord's own relaunches (after an update, from autostart,
from the tray's restart) skip the launcher and start without woycord. Some antivirus products also
flag unsigned exes that load DLLs into a child process; proxy DLLs get flagged too, so there's no
quieter option.

Other platforms come later and get their own `launch` next to `windows.zig`: on Linux
probably `LD_PRELOAD` on the child we start, on macOS `DYLD_INSERT_LIBRARIES` if the hardened
runtime allows it. Keep the platform-neutral part (finding the install, matching the build,
logging) in `launcher/main.zig`.

Each Discord update creates a new `phoenix-<version>` folder. The launcher always takes the newest,
and starts it without woycord until a build file for it exists. Fetching build files from the web
and updating woycord itself come later.

The exe on disk is never modified, so updates, signature checks and the updater's `exediff` delta
patches keep working.

## Element watcher

The main way plugins add UI. Instead of hooking the function that renders a feature (inlined,
different in every build, found by hand), we watch GPUI's element tree as it's laid out and add
our elements to the ones a selector picks. Prototype: `tools/live/dom-watch.js`, which put a line
in the settings footer with `#settings-footer-version > 0` and no footer-specific addresses
(2026-12-14).

- **One hook:** the closure inside `Div::request_layout` runs once per `Div` per layout, before
  its children are laid out, with `&mut Div.children` in its environment. A child's call is nested
  inside its parent's, so a stack pushed on entry and popped on exit gives each `Div`'s ancestry.
- **Identity:** the `Div`'s `aria.author_id`, else its `element_id` (leyline components set only
  that). These strings come from Discord's source and are the stable part.
- **Selectors:** `#id` and `#id > N` (Nth `Div` child) so far. Elements without ids are reached
  through an ancestor that has one. Leyline text is a `Div` with id `mana-text`.
- **Mutation:** push an `AnyElement` onto `children` on entry. Layout, paint, hit-testing and the
  accessibility tree all walk the same list, so they all see it.
- **Per-build cost:** the closure, two field offsets, the push function and the builders we
  draw with. All generic, shared by every plugin.

Limits found so far: only `Div`s pass through the closure; a view is only laid out while it's on
screen (the footer showed up only after scrolling to it); elements we build during layout get no
`cx`, so anything stateful (click handlers) still needs more. Site hooks stay for behavior the
tree can't express.

## Drawing our own UI

Calling Discord's leyline builders (settings rows, switches) costs a hunt per component: the
switch row alone is four wrapper levels deep, keeps its state in a GPUI entity and needs a click
closure. That is per build and per platform. So our UI draws itself instead, through a handful
of GPUI primitives, and only placement goes through the element watcher.

`core/ui/element.zig` makes an `AnyElement` whose data and vtable are ours (decided 2026-12-14,
working the same day: a quad drawn under the settings footer). GPUI calls it like its own:

- `request_layout`: copy `gpui.style_template` (a plain 0x278-byte `Style` sampled live), set
  the size, call `Window::request_layout` with no children.
- `prepaint`: `Window::layout_bounds` for where layout put us.
- `paint`: `Window::paint_quad`.

Input: `core/ui/input.zig` hooks `Window::dispatch_event` and reads `PlatformInput` (tags in the build
file). Elements record clickable regions while painting. Settings views are cached, so a frame can be
drawn without calling our paint while we're still on screen. So the panel puts a GPUI hitbox over
itself in prepaint (`Window::insert_hitbox`; cached views replay hitboxes) and acts only while
GPUI's hit test (`Window.mouse_hit_test`) includes it. That also stops clicks through popups.
How each GPUI entry was found, and how to find it again: `docs/gpui.md`.

The GPUI entries are upstream functions, so they change less than Discord's own code, and
`lab/gpui-ref` has their source and layouts. Rust types shared by all of this are in
`core/rust.zig`.

Layout and widgets come from microui (`core/ui/microui`, MIT, compiled as C and read through
translate-c; host in `core/ui/mu.zig`). Its draw commands (rects, text, icons, clips, plus a
rounded-rect command of ours) become quads and text in Discord's font (`core/ui/text.zig`, GPUI's
shape_line and ShapedLine::paint; ProFont if those are missing). Frames run in the input hook, not
in GPUI's paint: an event runs microui, and the window is refreshed only if the command list
changed, so actions never run mid-frame and cached views can replay our last paint. microui measures
text through the same shaping, so its layout matches what's drawn. Keyboard input
(for textboxes) isn't wired yet.

## Resolving addresses per build

There's no PDB, so every address we use is found again for each build. In order of preference:

1. **Source anchors.** Panic and tracing sites embed `file:line` strings. "The function that
   references `crates/state-core/src/messages.rs`, nearest to line N" survives most rebuilds.
2. **String anchors.** Unique literals, such as log messages and analytics event names.
3. **Byte signatures**, short and wildcarded, used only to choose between candidates.
4. **Call-graph position**, e.g. "the third call in the function found by anchor X".

`tools/find-fn.zig` does 1, 2 and 4: a build file entry's `find` line lists facts that only one
function satisfies together, like the `find` strings in Vencord's patches.

    find = "file:client/src/ops/outbox.rs & calledby:find.poll_send & !text:..."

The facts come from Discord's source, so the same line works on other builds and on Linux x86_64.
Run `find-fn <exe> builds/2.0.101321.toml` on a new build and it prints every address. What we
learned writing them:

- Use the shortest path that's still unique. `poll_create.rs` moved to another crate between
  2.0.101321 and 2.0.101652, so `file:/poll_create.rs` holds and the full path doesn't.
- Don't use line numbers.
- Inlining differs per platform. Every line works on both Windows builds, but `client.send`,
  `events.decode` and the text functions still need their own for Linux. `builds-draft/` has what was found there.
- macOS and ARM aren't supported yet: that needs a Mach-O reader and arm64 reference scanning.

Functions without strings or paths of their own (most of `[gpui.*]`) can be found by where a known
function calls them: `call:4/9 find.draw_glyph` is the 4th of its 9 calls. The text functions are
found this way. If the caller has a different number of calls now, nothing is found, because the
count would point at the wrong function: the settings footer went from 50 calls to 89 in one update.

Byte signatures would be as fast but break with the compiled code and don't carry over to ARM.
Similarity matching (kuna's `bsim`, Diaphora, BinDiff) is too heavy here: `kuna bsim compare` on one
pair of functions had taken over 100 s of CPU and 10.8 GB without finishing when it was stopped.

Struct field offsets come from a reference build. We compile the matching GPUI commit with the
pinned rustc (`739adecd...`) and read the layouts out of its debug info. Rust reorders fields per
type, so we never declare a struct that "matches" a Rust struct. We read fields by offset from the
build file.

Calling Rust functions: Discord's internal functions use the unstable Rust ABI. On x86_64 Windows
that mostly follows win64, except that slices and `&str` are passed as two registers, large values
are returned through a hidden pointer, and so on. Each function entry in the build file carries an
argument shape, and the core generates a shim from it.

## Plugin model

A plugin is a folder:

```
plugins/message-logger/
  plugin.zig          behavior, uses only the woycord API (or .c)
  patches.toml        optional; anything that has to reach into Phoenix directly
  README.md           what it does, credits, source if ported
```

`patches.toml` is the "can't be abstracted" file. It plays the role of Vencord's
`find`/`replacement` patches. A sketch, not final:

```toml
[[patch]]
id = "keep-deleted-messages"
anchor = { source = "crates/state-core/src/messages.rs" }  # resolved per build
signature = "48 89 5C 24 ?? 57"                             # optional tie-breaker
action = "hook"                                             # hook | skip-call | return-const
handler = "on_message_delete"                               # exported from plugin.*
```

If a patch fails to resolve, that plugin is disabled with a visible notice. The client never
crashes because of it.

## API surfaces, most stable first

1. **Gateway events and REST.** The gateway protocol is public and versioned, so anything a plugin
   can do by watching `MESSAGE_CREATE` or sending a REST request is our most durable API. One hook
   on the client's dispatch path (`client/src/client/dispatch.rs`) feeds every plugin.
2. **Store reads.** `state-core` is a Flux-style store: domain modules, selectors, change sets. We
   expose read-only selectors (`users.get(id)`, `channels.current()`) and change notifications,
   like the old web client's stores and FluxDispatcher.
3. **UI slots**, named after Discord's own seams so the mapping stays obvious:
   - `composer.button` (`chat/composer_buttons.rs`, `composer_slots.rs`)
   - `message.accessory` (`chat/accessories/*_slots.rs`)
   - `menu.message`, `menu.channel`, `menu.guild`, `menu.user` (`*_menu.rs`, `app-api/src/menu.rs`)
   - `channel_list.item` (`channel_list_hooks.rs`)
   - `header.actions`, `settings.page` (`app-api/src/registry.rs`)

   Plugins describe elements (button with icon, label, on_click). The core builds them with
   `leyline` constructors, so they pick up Discord's theme.
4. **Commands.** `state-core/src/builtin_commands.rs` suggests local slash commands are registered
   in one place.
5. **Raw patches** through `patches.toml`, as a last resort.

## Language

Recommendation: Zig for the loader and core, pinned to one compiler version in `build.zig.zon`,
with the plugin boundary as a plain C header (`api/woycord.h`). Plugins can then be Zig or C, and we
can embed a JS runtime (QuickJS) later if porting Equicord plugins one-for-one turns out to matter.
If Zig's breakage gets painful, the C header keeps the boundary portable.

## Patch at dynamic-dispatch seams, not inlined code

Rust, LTO and generic GPUI code mean most of what we'd like to hook is inlined or duplicated per
type, so a logical function may exist in N copies or not at all. That affects code hooks and
restitching equally. What inlining can't remove, in order of preference:

1. **Registries.** Vecs or maps of `Box<dyn Fn>` that Discord fills at startup
   (`feature-registry`, `app-api/registry.rs`, `*_slots.rs`, `feature_hooks`). Adding an entry is a
   data patch that goes through Discord's own extension design.
2. **Vtables.** `AnyView`, `AnyElement`, trait objects. We swap a pointer in a copied vtable and
   never touch `.text`.
3. **Non-inlinable functions.** `#[cold]` panic and log paths, large functions, `extern` edges.
4. **Import table.** Calls into Windows DLLs.
5. **Inline code hooks**, only when nothing above reaches the behavior. These go in
   `patches.toml`, never in the core.

### The hook backend

Code hooks go through one small interface in the core (`core/hook.zig`: attach at a function
entry, replace a function, patch bytes or a pointer, undo all). The backend behind it is swappable.

**Chosen: frida-gum** (2026-12-14; C library, the engine under Frida; wxWindows licence, which is LGPL with a
static-linking exception and fine for GPL code). Ships as a "devkit": one static lib and one header,
usable from Zig through `@cImport`. What it gives us over a minimal hooker such as MinHook:

- `Interceptor` relocates prologues correctly on x64 and allocates trampolines within ±2 GB of
  the target, so `rel32` jumps work. Trampolines come from `VirtualAlloc`, which CFG accepts.
- `attach` works at any instruction with a CPU context we can read and write, not only at function
  entries. That covers mid-function spots, though changing control flow there is limited, so we
  still prefer function-entry hooks.
- Memory scanning with wildcard patterns (`gum_memory_scan`), for resolving short signatures at
  runtime when a build map is missing an entry.
- `Stalker` (code tracing), useful in development to find which functions run when the UI does
  something, without a debugger.

Costs: a few MB in the core DLL, and gum brings its own GLib runtime and threads. If that becomes a
problem, MinHook (BSD, tiny) covers function-entry hooks, which is all the settings page needs.

## Fallback if runtime hooking fails: rebuild and restitch

If Phoenix checks its own code in memory, or hooks are too fragile, the alternative is static. On
the user's machine we decompile the functions we need with kuna, recompile modified versions, and
stitch them into a locally patched copy of their own exe. That copy is regenerated after each update
and never leaves the machine. It is heavier, but nothing is resolved at runtime. Decide which way to
go once the integrity checks have been read.

## Open questions

- What do `runtime-modules` load, from where, and is their ABI a cleaner way in than injection?
- Is `test_control` (`DISCORD_DESKTOP_CDP_SOCKET`) live in stable builds? It would make automated
  slot verification much easier.
- Does `vendor/gpui-pre` match a public Zed commit? Closest found: `cd585371e8` (see AGENTS.md).
- Can the Flux-style change sets be observed with one hook, or does each domain need its own?
