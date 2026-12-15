# Building UI from Discord's components (build 2.0.101321)

Woycord's own UI (the settings page first) is built by calling the same compiled builders Discord's
pages call, so it is themed and laid out like the rest of the client. We never construct GPUI types
by hand beyond plain strings. `tools/live/woy-page.js` is the working prototype: it claims the
hidden settings page 13 (see `docs/settings.md`) and draws a heading, a description and a card with
a button.

The reference for all of this is the Phoenix settings page (`system_page.rs`, renderer
`0x140323060`), decompiled with kuna into `dumps/kuna/140323060.c` and its callees into
`dumps/kuna/settings-callees/`.

## Calling convention

These are Rust functions, but for the shapes used here they behave like Win64 C:

- The result is written through a pointer in `rcx` (`out`), which is also returned.
- Structs are passed by pointer to a copy the callee moves from. Treat the source as consumed and
  never reuse it. Each step in a builder chain gets a fresh buffer.
- Floats go in the positional xmm register (`gap`'s third argument is in `xmm2`).
- `#[track_caller]` functions (`div()`) take a `&'static Location` as an extra argument. Any
  existing Location from the binary works.

## Types

| type | size | notes |
|------|------|-------|
| `Div` | 0x88 | `+0x00` arena flag, `+0x08` `*Interactivity` (0x4f0 bytes), `+0x40` children `SmallVec<[AnyElement; 2]>` |
| `AnyElement` | 0x20 | what page renderers return and what `children` holds |
| `Interactivity` | 0x4f0 | `+0xd0` `aria.author_id`, `+0x410` `*StyleRefinement` (the base style) |
| `SharedString` | 0x18 | a `SmolStr`; first byte 0..=23 inline length, 24 static (`&str` at +8), 25 heap (`Arc<str>`), 0xff `None` in an `Option`. The text builders don't take one, see `String` |
| `String` | 0x18 | `{cap, ptr, len}`. The text builders (`0x1463cf851` and the like) take `impl Into<SharedString>` as a String by value: they copy the bytes and then drop it, freeing `ptr` when `cap != 0`. Pass `cap = 0` with a pointer to our own text |
| text element | 0x310 | from `0x149665e00` |
| `Button` | 0x330 | from `Button::new` |

A static `SharedString` is just `{ 24u8, pad, ptr, len }` pointing at text that outlives the UI.

## Builders

| address | call | what it does |
|---------|------|--------------|
| `0x149df0510` | `(out Div, &Location)` | `div()` |
| `0x149e16740` | `(out, Div)` | `.flex()`, sets style `+0x277` |
| `0x149e16ae0` | `(out, Div)` | `.flex_col()`, style `+0x278` |
| `0x149a68ea0` | `(out, Div)` | sets style `+0x279 = 4` (alignment, unconfirmed) |
| `0x14d90866c` | `(u8) -> f32` | spacing token to pixels (used with 1, 4, 8, 12, 16) |
| `0x14839479c` | `(u8) -> f32` | a second scale (0..6), used for padding |
| `0x1494dd3f0` | `(out, Div, f32)` | `.gap()`, style `+0x1b8/+0x1c0` |
| `0x149a42870` | `(out, Div, f32)` | one padding/margin edge, style `+0x1a8` |
| `0x149665e00` | `(out Text, variant u16, &SharedString, &color)` | leyline text; variant 8 page heading, 0xf description |
| `0x1476079bb` | `(out, &SharedString)` | page heading (variant 8, then `0x149810f30(.., 2)`) |
| `0x14d510af4` | `(out, &SharedString)` | description text (variant 0xf) |
| `0x1494de1a0` | `(out Div, Div, Text)` | `.child(text)` |
| `0x149d6a570` | `(out Div, Div, Div)` | `.child(div)` |
| `0x149cd5020` | `(out AnyElement, Div)` | `into_any_element` |
| `0x148799e70` | `(out AnyElement)` | an empty element (what a page returns when it has nothing) |
| `0x1484898bf` | `(out Button, id ptr, id len, &label)` | `Button::new(id, label)` |
| `0x14002da42` and similar | `(out Button, Button, &env)` | `.on_click(closure)`: boxes the closure and stores `Rc<dyn Fn>` at `+0x2c0` (ptr) / `+0x2c8` (vtable) |
| `0x1403217f5` | `(out Div, &title, &subtitle, Button)` | settings row: title and subtitle on the left, button on the right |
| `0x1402555c1` | `(out Div, Div)` | wraps a row in the settings card (padding, rounded background) |
| `0x14d511628` | `(out, key ptr, key len, Div, cx)` | ties a row to a settings-tree leaf key (`phoenix_client`), for search and scroll-to |

## Settings footer

`0x14644d1c0` (`discord-desktop/src/nav/settings/user/footer.rs`) builds the footer: the version
button (`settings-footer-version`, click copies the text from `0x14db4370d`), Privacy Policy,
Terms of Service and More. The version button holds a row `Div` with one child per line, each
made by the same four calls:

| address | call | what it does |
|---------|------|--------------|
| `0x1463cf851` | `(out 0x310, &mut String)` (moved in) | small text (calls `0x14cf0f036` with variant 0x18) |
| `0x1499cce90` | `(out 0x20, text, &Location)` | into an element |
| `0x1463cf89b` | `(out, &f32, element)` | wraps it in a div with that gap |
| `0x149a432b0` | `(out Div, Div, child)` | `.child()` |

Line 2's `.child()` returns at `0x14644d75f` with the new row `Div` at `rbp+0xe40` and the
gap at `rbp+0x1750`. `tools/live/footer-version.js` stops there and adds a third line the same
way (working, 2026-12-14). That's the pattern for adding to any view: stop after the view's last
`.child()`, build ours with the same calls, `.child()` it onto the same `Div`.

## Page renderer

`fn(out: *mut AnyElement, rdx, r8, r9) -> *mut AnyElement`. The Phoenix page reads app state
through `r8`/`r9` and passes `r9` on as `cx`. A renderer that needs no state can ignore them.
Page 13's renderer is `0x1403217a0` (a `jmp`); replacing it swaps the page body.

## Not found yet

- Toggles and selects. Leyline has `choice.rs`, `select.rs`, `slider.rs`, `hosted/select.rs`; the
  Language & Time page (`0x14032f5b0`) builds a select and is the next reference.
- Our own click handlers: an `Rc` allocation with Discord's allocator and a vtable we build.
- Reading state (`r8`/`r9`), so a toggle can show its current value.
