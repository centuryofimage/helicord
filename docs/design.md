# Helicord design

How Helicord works and why. It started on 2026-12-12 as a plan from static reading of 2.0.101321; the
loader, element watcher, our own UI and the plugin API have since been built and run live, on
2.0.101652 too. Where something is still only a plan, it says so.

## Goals

- Plugins that survive Discord updates. Phoenix is in beta and its internals will move every week.
- Nothing of Discord's is redistributed. We ship our own loader, core and data, and patch the user's
  install in memory.
- Plugin authors can port Equicord plugins without learning Phoenix internals.

## How it loads

Discord is started through our launcher, which on Windows takes the place of Discord's own starter.

1. `helicord-setup.exe` (a window) or `helicord-install install`, both on `install/setup.zig`, copies
   `helicord-launcher.exe`, the core (`helicord.dll`) and the build files to `%APPDATA%\helicord`.
   Details: `docs/release.md`.
2. `helicord-launcher.exe` (`launcher/main.zig`) takes the client Discord's starter picks, or by itself
   the newest `phoenix-<version>\Discord.exe`, and reads its identity from the PE headers: `pe_hash` (the COFF timestamp, which Discord's
   reproducible builds fill with a content hash), `pe_checksum` and `size_of_image`. It compares
   them with the `[build]` table of every build file (`launcher/build_id.zig`).
3. No match: it starts Discord normally, so an unsupported build runs unmodified. Then a
   message says so, with a "Don't show again" that holds until Helicord has loaded again.
4. Match (`launcher/windows.zig`): it starts Discord suspended, calls `LoadLibraryW(helicord.dll)` on
   a remote thread, then the core's `helicord_init` export on a second one, and resumes the main
   thread. `helicord_init` runs outside the loader lock and before any of Discord's own code. If a
   step fails, Discord is resumed without helicord. Arguments pass through, and the outcome goes to
   `launcher.log`.

Why a launcher: Phoenix's load config sets `DependentLoadFlags = 0x800`
(`LOAD_LIBRARY_SEARCH_SYSTEM32`), so its imports only load from System32 and a proxy DLL next to the
exe is never picked up. That's a hardening choice we respect. A `version.dll` shim was built on
2026-12-13 and dropped on 2026-12-14 for this reason; the installer removes any copy it left behind.

### Discord's starter

`%LOCALAPPDATA%\Discord\Discord.exe` is a small program that picks a client (the old one or Phoenix,
and which version) and starts it. Every shortcut, `discord://` links and autostart go through it, and
Phoenix points shortcuts back at it, so editing those wouldn't last. The installer renames it to
`Discord.original.exe` and puts a copy of our launcher there (`Starter` in `install/windows.zig`), with
the path of our folder in a resource. That copy:

1. starts the original with the same arguments and the core in it, where the export
   `helicord_starter` (`core/starter.zig`) only hooks `CreateProcessW`;
2. gets each process the original creates, still suspended, and loads the core if it's a Phoenix we
   support. The old client and the updater are left alone;
3. exits with the original's exit code.

Without our folder it just runs the original, and without the original it starts the newest Phoenix.

Phoenix restarts itself through this file only if it contains
`discord-launcher-capability-version=<n>;`, and Discord's updater reads a resource in it,
`launcher.conf`. The copy gets both, and the icon, from the user's own original. What an update does
with it hasn't been seen yet. If one puts Discord's file back, Helicord is off until it's installed
again, and the installer says so: we don't fight the updater.

Some antivirus products also
flag unsigned exes that load DLLs into a child process; proxy DLLs get flagged too, so there's no
quieter option.

Each system has its own file next to `launcher/main.zig` that finds Discord and starts it; matching
the build, logging and the message stay in `main.zig`.

- **Linux** (`launcher/linux.zig`, tried on Ubuntu 26.04, X11): `LD_PRELOAD`.
  The loader runs the core's constructor on the main thread before Discord's own code. Discord's
  children inherit the variable, down to the browser when a link is clicked, so the core has to put it
  back first thing, to what `HELICORD_LD_PRELOAD` says it was. The build is matched by the exe's GNU
  build id (`gnu_build_id` in `[build]`). Discord is found on the `PATH` or through `HELICORD_DISCORD`.
- **macOS**: nothing yet. `DYLD_INSERT_LIBRARIES`, if the hardened runtime allows it.

Native things more than one of our programs could use go in `os/`: `os/os.zig` has the functions,
`os/<system>.zig` does them, so a port adds one file there. It has the message box and everything
the core asks of the system: files, the log, memory checks, clocks, libraries, and being called on
the UI thread between events. The installer's Windows calls are still in `install/windows.zig`.

That last one, `os.Loop`, is the least alike. On Windows it's a message-only window, which Discord's
message loop serves like any other. On Linux Discord's loop is calloop, which makes its system calls
itself, so replacing glibc's `epoll_wait` catches only worker threads. There, a hook on
`loop.dispatch` runs our code at the start of each round, and two descriptors of ours in Discord's
epoll make it go round when we need it to. `/proc/self/task/<id>/syscall` says which epoll that is.

A build file with `partial = "yes"` may lack entries: `core/main.zig` leaves out what needs them and
logs the first one missing. That's for a platform still being ported; on Windows a missing entry
doesn't compile.

Each Discord update creates a new `phoenix-<version>` folder. It starts without helicord until a
build file for it exists (`docs/new-build.md`). Build files are also compiled into the core, so supporting a new build means a new release of helicord.

The client's exe on disk is never modified, so updates, signature checks and the updater's `exediff` delta
patches keep working.

## Element watcher

The main way plugins add UI. Instead of hooking the function that renders a feature (inlined,
different in every build, found by hand), we watch GPUI's element tree as it's laid out and add
our elements to the ones a selector picks. It's in `core/watch.zig`;
`tools/live/probes/dom-watch.js` is the prototype it came from.

- **One hook:** the closure inside `Div::request_layout` runs once per `Div` per layout, before
  its children are laid out, with `&mut Div.children` in its environment. A child's call is nested
  inside its parent's, so a stack pushed on entry and popped on exit gives each `Div`'s ancestry.
- **Identity:** the `Div`'s `aria.author_id`, else its `element_id` (leyline components set only
  that). These strings come from Discord's source and are the stable part.
- **Selectors:** a chain of direct children joined by `>`, starting with an id: `#id`, `#id-*` for
  ids that end in numbers, or `N` for the Nth `Div` child. Elements without ids are reached through
  an ancestor that has one. Leyline text is a `Div` with id `mana-text`.
- **Mutation:** push an `AnyElement` onto `children` on entry, last or moved to the front. Layout,
  paint, hit-testing and the accessibility tree all walk the same list, so they all see it.
- **The full tree:** Discord leaves out `author_id`, and some `Div`s in between, until something asks
  for the accessibility tree. `core/full_tree.zig` sets GPUI's flag for that, so selectors see the
  same tree everywhere. Without it, messages and channels have no ids.
- **Time:** scrolling a channel on Linux (release build, `perf` at 3 kHz), our library and frida-gum's
  trampolines took about 5% of the UI thread's time, most of it entering and leaving hooks.
- **Per-build cost:** the closure, two field offsets, the push function and the builders we
  draw with. All generic, shared by every plugin.

Limits found so far: only `Div`s pass through the closure; a view is only laid out while it's on
screen (the footer showed up only after scrolling to it). Elements built during layout get no `cx`,
so Discord's stateful components can't be made there; ours handle clicks themselves (next section).
Site hooks stay for behavior the tree can't express.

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
text through the same shaping, so its layout matches what's drawn. Key presses go to the text field
that has focus, and Discord doesn't see the ones it uses.

### Redrawing

`api.redraw()` redraws only the GPUI views the plugin has elements in (`core/ui/views.zig`): the
watcher notes the view each plugin is asked for elements in, and `App::notify` marks those as
changed. `Window::refresh` draws everything again without GPUI's caches. With the typing dots
calling it every 150 ms, a frame took 22 ms in the Linux VM; now it takes about 4, as when idle.
It's still what happens when the offsets for the views are wrong, and for our own page.

## Threads

Nearly all our state belongs to Discord's UI thread and has no locks. `core/thread.zig` makes that a
matter of types: a function that touches such state takes a `thread.Ui`, and only `thread.enter` hands
one out, after checking the thread. A worker hook has none to pass, so calling one of these from there
doesn't compile.

- Each hook says which thread Discord calls it on (`pub const thread: hook.Thread`). `.ui` hooks get
  a Ui; if Discord calls one from another thread after all, it's skipped and the log says so.
- The UI thread is the first one a `.ui` hook runs on. The log names it (`ui thread:`).
- `core/plugins.zig` makes the plugin API from two lists: functions that need a Ui, checked on every
  call, and the few that work anywhere. Adding one to `helicord.h` without choosing doesn't compile.

Two things it can't stop: keeping a Ui in a global, and touching another file's `pub var` directly.

## Resolving addresses per build

There's no PDB, so every address we use is found again for each build. In order of preference:

1. **Source anchors.** Panic and tracing sites embed `file:line` strings. "The function that
   references `crates/state-core/src/messages.rs`, nearest to line N" survives most rebuilds.
2. **String anchors.** Unique literals, such as log messages and analytics event names.
3. **Byte signatures**, short and wildcarded, used only to choose between candidates.
4. **Call-graph position**, e.g. "the third call in the function found by anchor X".

`tools/find-fn.zig` does 1, 2 and 4: an entry's `find` line in `core/entries.toml` lists facts that only one
function satisfies together, like the `find` strings in Vencord's patches.

    find = "file:client/src/ops/outbox.rs & calledby:find.poll_send & !text:..."

The facts come from Discord's source, so the same line works on other builds and on Linux x86_64.
`find-fn` prints every address it finds in a new build; the kinds of facts are listed at the top of
its source. What we learned writing them:

- Use the shortest path that's still unique. `poll_create.rs` moved to another crate between
  2.0.101321 and 2.0.101652, so `file:/poll_create.rs` holds and the full path doesn't.
- Don't use line numbers.
- Inlining differs per platform. Every line works on both Windows builds, but `events.decode` and the
  text functions still need their own for Linux. `cross-port` finds them from the Windows build.
- Linux builds make most calls through a pointer in data (`call *x(%rip)`). `find-fn` follows those.
- macOS and ARM aren't supported yet: that needs a Mach-O reader and arm64 reference scanning.

Functions without strings or paths of their own (most of `[gpui.*]`) can be found by where a known
function calls them: `call:4/9 find.draw_glyph` is the 4th of its 9 calls. The text functions are
found this way. If the caller has a different number of calls now, nothing is found, because the
count would point at the wrong function: the settings footer went from 50 calls to 89 in one update.

Three more kinds of facts came from the settings page, whose functions have nothing of their own to
go by: being a bare jump to a known function, being called from exactly N places, and for data, a
record that holds a known string. `port.py` runs `find-fn` and `port-build` together and leaves out
whatever they disagree on (`docs/new-build.md`).

Struct offsets can't be searched for. `port-build` checks them by vote, and the core checks them
again while Discord runs: code that reads through one tells a `Check` (`core/offsets.zig`) whether
what it found looks right. Where a wrong one would crash, the feature is turned off.

Byte signatures would be as fast but break with the compiled code and don't carry over to ARM.
Similarity matching (kuna's `bsim`, Diaphora, BinDiff) is too heavy here: `kuna bsim compare` on one
pair of functions had taken over 100 s of CPU and 10.8 GB without finishing when it was stopped.

Struct field offsets come from a reference build. We compile the matching GPUI commit with the
pinned rustc (`739adecd...`) and read the layouts out of its debug info. Rust reorders fields per
type, so we never declare a struct that "matches" a Rust struct. We read fields by offset from the
build file.

Calling Rust functions: Discord's internal functions use the unstable Rust ABI. On x86_64 Windows
that mostly follows win64, except that slices and `&str` are passed as two registers, large values
are returned through a hidden pointer, and so on. The core declares each function it calls by hand,
with `callconv(.c)` and those rules applied.

## Plugin model

A plugin is a folder with a `plugin.zig` that uses only the helicord API, and a README
(`docs/plugins.md`). One that has to reach into Phoenix directly would also get a `patches.toml`.
That part is a plan: no plugin has needed it so far, and nothing reads the file yet.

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

If a patch fails to resolve, that plugin is to be disabled with a visible notice. The client must
never crash because of it.

## API surfaces, most stable first

Events and UI slots exist. Store reads, commands and raw patches don't yet.

1. **Gateway events and REST.** The gateway protocol is public and versioned, so anything a plugin
   can do by watching `MESSAGE_CREATE` or sending a REST request is our most durable API. One hook
   on the client's dispatch path feeds every plugin (`docs/observers.md`). There's no REST call in
   the API yet.
2. **Store reads.** `state-core` is a Flux-style store: domain modules, selectors, change sets. The
   idea is read-only selectors (`users.get(id)`, `channels.current()`) and change notifications,
   like the old web client's stores and FluxDispatcher. Bool user settings are all there is now.
3. **UI slots**, named places in Discord's UI (`docs/plugins.md`, "Slots instead of selectors"; the
   list is in `api/helicord.h`). Plugins draw their own elements there with the API's rects, text and
   SVG icons. Menus have no slot yet; Discord's are in `*_menu.rs` and `app-api/src/menu.rs`.
4. **Commands.** `state-core/src/builtin_commands.rs` suggests local slash commands are registered
   in one place.
5. **Raw patches** through `patches.toml`, as a last resort.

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

**Chosen: frida-gum** (2026-12-14; C library, the engine under Frida; wxWindows licence, which is
LGPL with a static-linking exception and fine for GPL code). Ships as a "devkit": one static lib and
one header; `zig build` downloads it. What it gives us over a minimal hooker such as MinHook:

- `Interceptor` relocates prologues correctly on x64 and allocates trampolines within ±2 GB of
  the target, so `rel32` jumps work. Trampolines come from `VirtualAlloc`, which CFG accepts.
- `attach` works at any instruction with a CPU context we can read and write, not only at function
  entries. That covers mid-function spots, though changing control flow there is limited, so we
  still prefer function-entry hooks.
- Memory scanning with wildcard patterns (`gum_memory_scan`), for resolving short signatures at
  runtime when a build map is missing an entry.
- `Stalker` (code tracing), useful in development to find which functions run when the UI does
  something, without a debugger.

Costs: a few MB in the core DLL, and gum brings its own GLib runtime and threads. Dobby was
considered: it has no exit callbacks and no `xmm` registers, and we need both.

## Fallback if runtime hooking fails: rebuild and restitch

Not needed so far: hooks work, and no self-checks were found (`docs/reverse-engineering.md`). If
Phoenix starts checking its own code in memory, the alternative is static. On
the user's machine we decompile the functions we need with kuna, recompile modified versions, and
stitch them into a locally patched copy of their own exe. That copy is regenerated after each update
and never leaves the machine. It is heavier, but nothing is resolved at runtime.
