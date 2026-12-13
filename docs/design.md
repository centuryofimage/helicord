# Woycord design

Status: draft, 2026-12-12. Based on static reading of build 2.0.101321 only. Nothing here has been
tested against a running client yet.

## Goals

- Plugins that survive Discord updates. Phoenix is in beta and its internals will move every week.
- Nothing of Discord's is redistributed. We ship our own loader, core and data, and patch the user's
  install in memory.
- Plugin authors can port Equicord plugins without learning Phoenix internals.

## How it loads

1. `woycord-loader.exe` (ours) finds the newest `%LOCALAPPDATA%\Discord\phoenix-*` folder, starts
   `Discord.exe` suspended, injects `woycord.dll` and resumes it. Users point their shortcut at the
   loader.
2. `woycord.dll` identifies the build: folder version, PE timestamp, and a hash of `.text`.
3. It loads `builds/<version>.toml`. If there's no file, or the hash doesn't match, it runs the
   resolver (below) against the live image and caches the result under `%APPDATA%\woycord\builds\`.
4. Hooks are installed in memory. The exe on disk is never modified, so updates, signature checks and
   the updater's `exediff` delta patches keep working.

The exe imports `version.dll`, so a proxy `version.dll` would load us with no launcher. The catch is
that every update creates a new `phoenix-<ver>` folder, so the proxy has to be redeployed after each
update. We start with the launcher and keep this as an option.

## Resolving addresses per build

There's no PDB, so every address we use is found again for each build. In order of preference:

1. **Source anchors.** Panic and tracing sites embed `file:line` strings. "The function that
   references `crates/state-core/src/messages.rs`, nearest to line N" survives most rebuilds.
2. **String anchors.** Unique literals, such as log messages and analytics event names.
3. **Byte signatures**, short and wildcarded, used only to choose between candidates.
4. **Call-graph position**, e.g. "the third call in the function found by anchor X".

`tools/` runs this statically (r2 or Ghidra scripts) to produce `builds/<version>.toml`. The core
runs a smaller version at startup for builds we haven't seen yet. Each resolved symbol records which
method found it, so the diff pipeline can tell whether a match was confident or a guess.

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

Rust is out: almost everything here is raw pointer work against someone else's binary.

| | Zig | C | D |
|---|---|---|---|
| Offset accessors and ABI shims from build data | comptime, in the language | separate codegen script | templates/CTFE, good |
| C interop, building C deps (MinHook, QuickJS) | first class, `zig cc` | native | ok |
| Stability of the language itself | pre-1.0, breaks between releases | stable forever | stable |
| Contributors who can read it | some | everyone | few |
| Windows DLL / injection tooling | good | best | thin |

D adds little that Zig doesn't, has the smallest community, and the thinnest Windows hooking
ecosystem.

Decided 2026-12-12: Zig. Plugins are native for now, and an embedded script language (Lua, Dyon or
Gluon) comes later. The original recommendation follows.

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

**Proposed: frida-gum** (C library, the engine under Frida; wxWindows licence, which is LGPL with a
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
