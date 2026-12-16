# Reading Discord's exe and experimenting on it

How to find things in Phoenix, by task. Addresses are for 2.0.101321 unless it says otherwise.

## The exe

- Discord installs each version in a new folder, `%LOCALAPPDATA%\Discord\phoenix-<version>\`. Read
  our own copies instead: `uv run tools/distro/distro.py fetch` downloads the versions we support,
  and `distro.py exe <version>` prints the path. Old versions can be downloaded too.
- No PDB ships. The compiler is `rustc 739adecd444342128b4ef32cbbd8352856cb1651`, which is exactly
  `nightly-2026-11-25`, pinned in `lab/rust-toolchain.toml`.
- Source paths start with `external/+desktop_crates+...`, so Discord builds with Bazel (rules_rust).
  Small constants are loaded with `push imm8; pop reg`, which LLVM only does for minsize code, so the
  release profile is probably `opt-level = "z"`.
- `std::any::type_name` strings are in the binary
  (`discord_desktop_user_settings::nav::...::MessagingPage`). Search for a crate path prefix to list
  a crate's named types.
- `local/dumps/strings-2.0.101321/` has lists made early on: `srcfiles.txt` (embedded Rust source
  paths), `envvars.txt` (`DISCORD_*` variables) and `pe.txt` (headers and imports). `workspace.py`
  doesn't recreate them.

## Which tool

Start with the cheapest one that can answer the question.

| Question | Tool | Time |
|----------|------|------|
| Which gateway event does this feature react to? | `probes/events.js` (`docs/observers.md`) | live |
| Which element ids does this view have? | the inspector, below | live |
| Who refers to this string or address? | `anchor-scan` | 1 s |
| What does this function use? | `fn-refs` | 1 s |
| Where is this build file entry in another exe? | `find-fn`, `port-build` (`docs/new-build.md`) | seconds |
| What does this function do? | `kuna decompile` at its address | 20-25 s |
| What are the exact instructions here? | rizin `pd` | 5 s |
| How big is this Rust type, and where are its fields? | the lab, below | a compile |

**Never run whole-program analysis.** Binary Ninja's full analysis ran out of memory at about 40 GB,
and even the basic-mode database held 40 GB across two processes until the machine had to be
restarted. Don't start Binary Ninja without asking, and check free memory first. The user may buy
IDA later.

### Our scanners

Build them with `zig build -Doptimize=ReleaseFast`. `anchor-scan`, `fn-refs` and `vtables` read
Windows exes only; `find-fn` also reads Linux x86_64, where `objdump -d --start-address=` shows the code.

- `anchor-scan` finds code and data that point at an address or a string, following Rust's `&str` and
  location records one hop. It maps hits to functions through `.pdata`. The `delta` column is 0 for
  an exact reference.
- `fn-refs` is the reverse: the strings, panic locations, calls and function pointers a function
  uses, following calls `--depth N` levels. Use it to name an unknown function by the setting keys,
  translation keys or type names it touches.
- `find-fn` finds build file entries from their `find` lines in `core/entries.toml` (`docs/design.md`,
  "Resolving addresses per build"). Check a new line on every version in `builds/`.
- `port-build` finds the last build's addresses in a new one by matching code. `port.py` runs both.
- `cross-port` finds them in the same version for another platform (`docs/new-build.md`).
- `vtables` lists Rust trait-object vtables by the size of the type behind them.

### perf (Linux)

`sudo perf record -F 2999 -g -p <pid> -- sleep 9`, then `perf report --no-children --sort dso,symbol`,
shows how much of Discord's time is ours. frida-gum's trampolines are under `[JIT]` on the main
thread; `[JIT]` on other threads is the software renderer. Profile a core built with
`-Doptimize=safe`, as releases are: `linux.sh` builds a slower one.

For the time per frame, put a uprobe and a uretprobe on GPUI's `draw_roots` (0x151091a0 in the Linux
2.0.101652) through `/sys/kernel/tracing/uprobe_events` and subtract the timestamps. That needs no
change to the core, so it compares two cores fairly.

Uprobes are also the quickest way to see what a function gets: `+0(%di):string`, `+72(%di):x32` in the
event line print its arguments. They take file offsets, not addresses. Put them behind a function the
core hooks, not on it.

### rizin

    rizin -q -e scr.color=0 -e asm.bytes=false -c 'pd N @ addr' <exe>

Linear disassembly with no analysis. Several `pd` commands go in one `-c` string, separated by `;`.

### kuna

`~/.local/bin/kuna.exe` is a Ghidra-like command line; `kuna docs` explains it. Use it to read code,
not to find it:

    kuna decompile <exe> 0xADDR --addr > local/dumps/kuna/ADDR.c

It keeps nothing between runs. `kuna strings --no-xrefs` takes 20 s, but every `kuna xrefs` analyzes
the image again (about 5 minutes), and `decompile-project` would take around 28 hours. `kuna bsim
compare` on one pair of functions was stopped after 100 s of CPU and 10.8 GB.

## Rust type layouts

When a layout question comes up (enum niches, field order), ask the compiler rather than guessing.
It puts niches *below* the valid range: `Option<String>::None` stores -1 in the capacity word, not
`0x8000…`.

- `lab/layout.sh [pattern]` prints the layouts of the types in `lab/probe`, with Phoenix's compiler.
  `lab/asm.sh [symbol]` dumps its asm and LLVM IR. Neither links anything.
- GPUI's types: `lab/gpui-ref/assemble.py` copies gpui and its path dependencies out of
  `local/ref/zed`, and `lab/gpui-ref/build-types.sh` writes every layout to `out/gpui-types.txt`. It
  uses the `x86_64-pc-windows-gnu` toolchain and MSYS2's binutils in `/c/msys64/ucrt64/bin`.
  `lab/offsets.py <types.txt> <Type> <field.path>` gives an offset. Discord's fork differs in places,
  so confirm live.
- `local/ref/zed` is checked out at `cd585371e8` (2026-11-25), only the crates GPUI needs. Discord's
  `vendor/gpui-pre` was forked between 2026-11-12 (it has `path_winding.rs`) and about 2026-11-30
  (it uses taffy 0.15, and lacks a string added that day). The fork adds many `discord_*` modules
  plus HDR, video, damage and rect-culling code. GPUI moved to `zed-industries/gpui` on 2026-12-09.

## Live experiments

`tools/live/` is a uv project with frida. Its README lists the scripts; the frida ones are in
`probes/`, with 2.0.101321's addresses in them, so replace those first on another build:

    uv run --project tools/live tools/live/run.py <script.js> [--param k=v] [--seconds N]

It attaches to the running Discord. `--spawn <exe>` starts it suspended, so hooks see startup; quit
Discord first. Parameters reach `rpc.exports.init`.

- **One session at a time.** Overlapping sessions crashed Discord once, so `run.py` takes a lock.
- **Don't hook a function the core hooks too.** Two interceptors on one function fight.
- **`Interceptor.attach` can crash small leaf functions.** It overwrites the first 5 bytes, and a
  loop that jumps back into them runs garbage (crashed Discord at `0x149c3996f`). Only hook functions
  that start with a normal prologue; `find-by-args.js` checks.
- **Keep hooks on hot paths cheap.** Layout runs thousands of times a second on the UI thread, and a
  probe doing thousands of guarded reads per call made Discord stall. Sample, and read only what you
  need.
- Undo data patches in `rpc.exports.dispose`. Return summaries from `rpc.exports.finish()`: messages
  sent from `dispose` get lost.
- Scripts only see their hooks. Ask the user what they see, or drive Discord with `agent-desktop`,
  within the limits in AGENTS.md, "Working with the user".
- `tools/live/jiggle.sh [rounds]` makes Discord repaint: it raises the window, scrolls and switches
  servers. It stops as soon as Discord isn't focused, so input never lands in another app.

## Finding where to add UI

Try the inspector before reading render code (`core/ui/inspect.zig`, dev runs only). Ctrl+Shift+click
in Discord, then move the mouse: the log lists every Div under the cursor as a selector (`#id > N`),
innermost first, with bounds, and the innermost one's children. Ids and positions only, no text.
`tools/live/inspect.sh <id>` does it without the mouse (`docs/plugins.md`, "Trying things out").

Where the core doesn't run yet, `probes/dom-watch.js --param dump=<id>` prints the same tree, and
`--param "append=#id > N"` tests adding to it. The view has to be on screen. Hooking a render function
is the fallback for what the tree can't express.

## Dev runs, logs and crashes

- `tools/live/dev-run.sh` builds, installs and restarts Discord with `HELICORD_DEV=1`. Discord then
  shares the launcher's output, in `local/dumps/dev-run.log`: its own logs (`DISCORD_DESKTOP_LOG`
  filters them, like `RUST_LOG`), Rust panics, the core's lines (prefixed `helicord`), and the
  launcher's, ending with Discord's exit code. After that use `tools/live/reload.sh`.
- The core also logs to `helicord.log` next to `helicord.dll` (`%APPDATA%\helicord` when installed).
- A native fault leaves no panic line. Look for a dump in `%LOCALAPPDATA%\Discord\phoenix\crashes`
  and open it with `cdb -z <dump>`. `cdb` is in the WinDbg Store package's `amd64` folder; in
  PowerShell, `(Get-AppxPackage Microsoft.WinDbg).InstallLocation` finds the package.
- Discord's logs name its build (`build=<git sha>`, `client_build_number`, `native_build_number`).
- Other variables it reads: `DISCORD_DESKTOP_DEVTOOLS_OPEN`, `DISCORD_DESKTOP_PLAYGROUND_OPEN`,
  `DISCORD_GPUI_DAMAGE`. It listens on `127.0.0.1:6463` (RPC) and `\\.\pipe\discord-ipc-0`;
  `app.port` is only for handing off to a running instance.

## Hooks and Control Flow Guard

- `core/hook.zig` uses **frida-gum** (decided 2026-12-14; why is in `docs/design.md`), the official
  Windows x86_64 devkit, linked statically. It's an MSVC `/MT` library, so the core is built for
  `x86_64-windows-msvc` and needs Visual Studio 2022 Build Tools. `hook.zig` declares the few functions it uses by hand rather than
  translating a 2 MB header.
- Phoenix is built with Control Flow Guard. Only indirect calls are checked (through
  `__guard_dispatch_icall_fptr`), so jumps we patch in are unaffected. Code Discord calls through a
  pointer must be a valid target: a DLL built without CFG and `VirtualAlloc` memory both are.
- There's no `SetProcessMitigationPolicy` import, so no signed-DLL-only or no-dynamic-code policy.

## Landmarks in Discord's source

- **State is Flux/Redux-shaped.** `crates/state-core` (`selector.rs`, `change_set.rs`, `cache.rs`,
  `domains/{guilds,presence,relationships,...}.rs`), `crates/reducers`,
  `crates/client/src/client_selectors.rs`, `client/state_access.rs`, `client/dispatch.rs`,
  `dispatch_watch.rs`. Actions look like they live in the `ops-*` crates. This is the equivalent of
  the old web client's FluxDispatcher and stores.
- **`crates/dispatch` is unrelated to state.** It has parcels, journals and manifests and is probably
  the game distribution system.
- **Discord has UI slots of its own:**
  `discord-desktop-chat/src/chat/{composer_slots,composer_buttons,context_menu}.rs`,
  `chat/accessories/{attachment,embed}_slots.rs`, `discord-desktop-app-api/src/{registry,menu}.rs`,
  `feature-registry/src/ordered.rs`.
- **`feature_hooks` modules**, where features register with the rest of the app:
  - `discord-desktop-app-api/src/feature_hooks.rs` (+ `checkpoint`, `emoji_art`, `page_state`, `safety`)
  - `discord-desktop-chat/src/feature_hooks/{chat,clips,expressions,safety,shop}.rs`
  - `discord-desktop-chat/src/message_preview_hooks.rs`, `card_chat_hooks.rs`
  - `discord-desktop-workspace/src/channel_list_hooks.rs`
  - `discord-desktop/src/feature_hooks/mod.rs`
- **Component library:** `desktop/leyline` (avatar, badge, button_group, combo_box, ...) and the
  `mana_*` list hosts. See `docs/ui-components.md`.
- **Native module loader:** `crates/runtime-modules/src/{abi,load,manifest,fetch}.rs`. Not yet
  investigated.
- **Heap.** Rust strings come from the process heap on Windows and glibc's malloc on Linux, so ours can
  replace one that Discord will free (`rust_heap` in `os/os.zig`, which checks first on Windows).
- **Sounds.** `voice sound` and `notification sound` in the log are `0x148c3906d` and `0x148c3c076`
  (2.0.101652), which both end in `sound.play`. The `call-sounds` thread does the playing.
- **The media engine** is a library of its own (`discord_media_core.dll`, `libdiscord_media_core.so`)
  that exports only `dme_get_interface(&guid)`, which returns a table of functions without names. It
  runs in Discord's process for now; `media_mode` in the log suggests that may change.
- **Self-checks: none found so far.** `hook-host/src/integrity.rs` belongs to Discord's game-capture
  injector and compares Windows process integrity levels. `WinVerifyTrust` has three callers, and all
  of them check files on disk, never Discord's own code in memory:
  - `0x1501c3067`: `games-scan/src/executable.rs`, Authenticode check of detected game executables.
  - `0x14faadf45`: refuses an NVIDIA overlay DLL (`OverlayInstallPath`) unless NVIDIA signed it.
  - `0x14dd15c20`: a worker that batch-verifies a list of files. Which files is unknown.
