# GPUI entry points for our own UI

What `core/ui/element.zig`, `core/ui/input.zig` and `core/ui/panel.zig` call or read in Discord's GPUI fork
(`vendor/gpui-pre`), how each was found on Windows x64 build 2.0.101321, and what should give it
away again on a new build or another platform. Addresses are in `builds/`, and
`core/entries.toml` has a `how` for each. The scripts named here are in `tools/live/probes/`.

## What carries over and what doesn't

- **Logic** is upstream GPUI's: `local/ref/zed/crates/gpui/src` (window.rs, elements/div.rs,
  interactive.rs). Read the upstream function first; the fork adds code but keeps the shape.
- **Type layouts** (Style, PaintQuad, Hitbox, HitTest, PlatformInput, SmallVec) come from the
  compiler: `lab/gpui-ref/build-types.sh` and `lab/offsets.py`. Rust lays out a struct the same way
  on every 64-bit target, so these should hold on macOS, Linux and arm64. Rebuild the types for the
  target anyway (`--target aarch64-apple-darwin` and so on): a field behind `cfg(target_os)` changes
  sizes.
- **Window field offsets** (`+0x3ff0`, `+0x4050`, `+0x37a8`, ...) are found per build. `Window` has
  platform-specific fields, so expect different offsets on each OS even for the same Discord
  version.
- **Enum tags** (PlatformInput) follow the declaration order in interactive.rs, offset by the
  niche: on this build MouseDown, MouseUp, MousePressure, MouseMove are 0xa, 0xb, 0xc, 0xd. Re-read
  them live (`input-tags.js`) when the fork adds a variant.
- **Calling convention**: `callconv(.c)` is right for these functions on x64 Windows and should be
  on arm64 (AAPCS64) and x64 System V, since they take and return pointers and integers. The naked
  stubs in element.zig (two-word returns in rax:rdx) need an arm64 version (x0:x1).
- **Across builds of one platform**, `port-build` matches functions by their code
  (`docs/new-build.md`); try it before repeating a search. It doesn't match across architectures.
- **Across platforms**, `cross-port` finds most of them from a finished build of the same version.

## Entry points

| entry | upstream | giveaway |
|-------|----------|----------|
| `gpui.paint_quad` | `Window::paint_quad(&PaintQuad)` | called thousands of times per frame with the Window and a 0x8c-byte struct with bounds at +0x4c. `find-by-args.js` from one Div paint |
| `gpui.paint_svg` | `Window::paint_svg(bounds, path, data, transform, color, cx)` | static anchors only, no live run: the string `discord_mask_coverage` (a fork-only file in svg_renderer) leads to the mask helper; follow its only callers up to `render_alpha_mask` ("can't render at a zero size"), whose caller is a closure; the one function that loads that closure's vtable is paint_svg. resvg 0.50 is in every platform's build. We pass the SVG bytes as `data` and an inline SharedString hash as the cache key |
| `gpui.font`, `gpui.shared_string_new`, `gpui.shape_line`, `gpui.shaped_line_paint`, `gpui.shaped_line_drop`, `gpui.window_text_system` | `font()`, `SmolStr::new`, `WindowTextSystem::shape_line`, `ShapedLine::paint`, its drop, `Window.text_system` | one function holds all six: leyline's `ai/glyph.rs` (string "AI Visual Identity Glyphs"). It builds a `TextRun` at upstream's offsets (None underline and strikethrough are 2, None background 0; lab/probe `probe_no_*`), shapes, paints, drops. `core/ui/text.zig` checks the first shaped line's font size and falls back to ProFont if it's off |
| `gpui.layout_bounds` | `Window::layout_bounds(LayoutId)` | called from Div's prepaint (the vtable's prepaint slot jumps to it first) |
| `gpui.window_request_layout` | `Window::request_layout(Style, children)` | takes a 0x278-byte Style; `style-sample.js` hooks it to sample `gpui.style_template` |
| `gpui.dispatch_event` | `Window::dispatch_event(PlatformInput)` | every OS input event goes through it with the same Window: arg1 is a tag then the cursor position in logical pixels. `find-input.js` starts from the window procedure (Windows: the class procedure of `Zed::Window`; on macOS and Linux start from the platform's input callback instead) and looks for the position |
| `gpui.window_refresh` | `Window::refresh` | about 80 bytes: invalidator from a Window field, borrow check (`cmp [inv+0x10], 0x7fff...`), draw phase test (`add dl, 0xfd; cmp dl, 0xfd`), a byte store of 1 (`refreshing`), tail call to `set_dirty(inv, true)`. It's the smallest caller of set_dirty, which dispatch_event calls with true |
| `gpui.insert_hitbox` | `Window::insert_hitbox(bounds, behavior)` | the only code that does `id = w[N]; w[N] = id + 1; out.id = id` and then pushes a 0x30-byte record. Find N first: the Window u64 that grows every frame by the number of hitboxes (`find-hitbox-fields.js`, look for a counter in the hundreds of thousands), then the store to it in GPUI's code |
| `gpui.mouse_hit_test` | `Window.mouse_hit_test: HitTest` | 80 bytes: 8 id slots, length, hover count, with ids just below next_hitbox_id (`find-hitbox-fields.js`). Confirm with the inlined `HitboxId::is_hovered`: a captured_hitbox check, then `cmp len, 9` (spilled SmallVec) on the field's +0x40 |

## Hazards

- `insert_hitbox` and `content_mask()` are inlined at hundreds of sites; the function exists too.
  Searching for reads of the content-mask stack finds every drawing call, not just hitboxes.
- Frida's `Interceptor.attach` on a small looping function crashes Discord; only hook functions
  with a prologue (the scripts check). Hooking every function a mouse move reaches hangs it:
  restrict to GPUI's range and drop functions that haven't matched after a few hundred calls.
- Settings views are cached: a frame can replay our last paint without calling us. Anything that
  asks "are we on screen" must go through GPUI (hitboxes), not through our paint calls.
