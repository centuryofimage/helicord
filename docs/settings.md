# User settings tree (build 2.0.101321)

The settings sidebar and pages are described by static data in `.rdata`, not built in code. This is
our first native UI target: a woycord tab in the "Experience" section, after Phoenix.

Every address here is for 2.0.101321. `builds/2.0.101321.toml` has the same addresses in machine
form, and each entry says how it was found, so the chain can be repeated on a new build.

## Node layout

Every level of the tree uses the same 200-byte (`0xc8`) record:

| Offset | Field | Notes |
|--------|-------|-------|
| `+0x00` | route, 2 bytes | tag + index. `0xff` none; `0x08 nn` guild settings page `nn`; `0x0b`/`0x0c` channel pages; `0x06 nn` on voice_and_video, poggermode, phoenix, overlay (meaning unknown) |
| `+0x08` | pointer | only seen on `time_format_setting` (`+0x00` is `0xf` there) |
| `+0x38` | unknown | always `0xff` so far |
| `+0x40` | `&str` key | `language_and_time_sidebar_item` |
| `+0x50` | slice, 16 bytes | empty on containers; 1–3 entries on leaves (options or search terms?) |
| `+0x60` | `&[Node]` children | pointer + length |
| `+0x70` | `&str` translation key | `LANGUAGE_AND_TIME` |
| `+0x80` | `&str` default English label | `Language & Time` |
| `+0xc0` | kind | 2 sidebar item, 3 panel, 6 category, 13/17/19 leaf controls |

Siblings are stored as a contiguous array, and the parent points at the first one. There are other
tables keyed by the same `*_sidebar_item` strings (at `0x151d5dd80` and `0x154d63248`, 64- and
24-byte entries); what they hold is unknown.

## Addresses

- `app_section` ("Experience") node: `0x155ed0970`. Its children slice at `0x155ed09d0` points to
  `0x155ec3120`, with 11 entries: voice_and_video, appearance, accessibility, poggermode, system,
  language_and_time, phoenix, rn_web_browser, rn_phoenix, rn_chat, rn_typing_indicator.
- `phoenix_sidebar_item` `0x155ec35d0` → `phoenix_panel` → `phoenix_category` → `phoenix_client` (kind 13)
- `language_and_time_sidebar_item` `0x155ec3508` → panel → category → `language_select_setting`
  (kind 19), `time_format_setting` (kind 17)

`tools/settings-tree.py <exe> <node>` prints a subtree.

## Adding to the tree (for search only)

This was the first plan for adding a tab. The sidebar turned out to come from a separate section
table (see "How the sidebar is built"), so a tree entry only matters for settings search and panel
layout. Kept for when we want woycord's settings to be searchable.

1. Build a new 12-entry child array: the 11 originals plus our sidebar item after `phoenix`.
2. Our sidebar item is a copy of `phoenix_sidebar_item` with our own key, label and children
   (panel → category → leaves).
3. Point the `app_section` children slice (`0x155ed09d0`, pointer + length) at the new array. That
   memory is in `.rdata`, so it needs `VirtualProtect` first. No code is patched.
4. This must happen before the tree is first read, in case Discord copies it at startup. Injecting
   into a suspended process allows that.

## How a page is drawn

The tree drives the sidebar and search. Each page body is a hand-written render function.

1. **Render functions.** Language & Time is `0x14032f5b0`. It reads `"locale"` from the settings
   store, builds a select (`"language-select"`), and wraps it in a setting row keyed by the leaf node
   key (`sub_14d511628(out, "language_select_setting", len, element, cx)`). It does the same for
   `timestamp_hour_cycle` with an option table at `0x151645b90`, and returns a column
   (`j_sub_149cd5020`). Labels come from `sub_1495b21b0(out, tkey, len, hash, fallback)`.
   The Phoenix page body is `0x140323060`.
2. **Getters.** Tiny functions return the render function pointers: `0x1403bd2f0` returns the
   Language & Time renderer, and `0x1403bd3a0` a pair that includes Phoenix's.
3. **Registration.** `discord-desktop-user-settings/src/lib.rs:387` registers the page hooks (in
   `0x1402b8df6`) into the slot named `user_settings_pages_hooks` (`&str` at `0x151639868`). Each is
   a monomorphized `register::<Page>(registry, cx, getter, &Location)` that keys a
   `TypeId → Box<dyn …>` map. See "Page registry" below.
4. **Lookup.** Each arm calls a stub (`0x14022e930` and on, 0x23 bytes apart) that does
   `slot = 0x148292bda(cx)` and then `get::<Page>(slot)`, or a default if the slot is missing.
   `get::<Page>` finds the entry by `TypeId`, checks the downcast, and returns the getter.
5. **Dispatch.** The section host `0x1402c12f7` (`user/host/section.rs`) does
   `movzx eax, byte [state+0x65c]` and jumps through the table at `0x151652ed4`
   (at `0x1402c169e`). Each arm calls its page's lookup, calls the renderer through CFG, and jumps
   to `0x1402c171e`. Before the match, a path gated by `0x1402c12a9` renders through a function
   pointer from `0x148355f92`, with a panic location at `section.rs:596` (`0x15163b488`).
   Page 28 (`0x1c`) and page 26 (`0x1a`) get extra handling at the top of the host.

Binary Ninja's basic mode misses most of these calls. Use anchor-scan and fn-refs (which follow
`call rel32`) and `rizin -e scr.color=0 -c 'pd N @ addr'` for linear disassembly.

## The page enum (`HostState+0x65c`)

`discord_desktop_user_settings::nav::settings::user::host::state::HostState` holds the open page as
a one-byte enum at `+0x65c` (`0xff` is "none"). Values on 2.0.101321, taken from the page→panel-key
table below:

| # | panel key | # | panel key | # | panel key |
|---|-----------|---|-----------|---|-----------|
| 0 | (no panel) | 11 | appearance | 22 | experiments |
| 1 | account | 12 | accessibility | 23 | build_overrides |
| 2 | data_and_privacy | 13 | (no panel) | 24 | developer_options |
| 3 | messaging_permissions | 14 | system | 25 | (no panel) |
| 4 | sessions | 15 | language_and_time | 26 | nitro |
| 5 | account_mfa_nested | 16 | phoenix | 27 | premium_guild_subscriptions |
| 6 | account_standing | 17 | developer | 28 | subscriptions |
| 7 | (none here; `family_center` maps to it) | 18 | activity_privacy | 29 | gift |
| 8 | notifications | 19 | connected_apps | 30 | billing |
| 9 | clips | 20 | registered_games | | |
| 10 | voice_and_video | 21 | overlay | | |

Values are compiler-assigned and will shift when Discord adds a page, so never hard-code them in a
plugin. Re-derive the table per build from the page→key function.

Code that uses the byte:

- **Page → panel key**, `0x1402be243`: `movzx eax, byte [rbx+0x65c]` then the jump table at
  `0x151652e2c`. Each arm loads a `*_panel` key and length and calls `0x1402be16a(state, key, len, cx)`.
  The enum table above comes from here.
- **Sidebar key → page**, `0x148347113(key, len) -> u8` (`0xff` if unknown): linear search of a
  static table at `0x154d63270` (28 entries of 24 bytes: `&str` `*_sidebar_item` key, page byte).
  This table fills the gaps above: `0` profile, `13` poggermode. Table start and size are code
  constants (`lea`, `mov ebx, 0x2a0`), and the iterator constructor `0x14834715d` has them too.
  **Live: neither runs when the sidebar is built or clicked**, even from process start. Probably
  search or deep links.
- **Panel key → page**, `0x1402bf805(out, state, key, len, cx)`: first a linear search of a small
  static table at `0x15163aba0` (24-byte entries: `&str` key, page byte; only `account_standing` → 6
  and `family_center` → 7), then a general lookup through the tree held by the state (`state+0x140`).
  On a hit it writes the page to `out[0]` and `-1` to `out+8`. Its caller `0x1402c04e9` stores the
  page at `0x1402c05ae` unless it's `0xff` or unchanged. Live: not called on sidebar clicks either.
- **Setter**, `0x1402bda41(state, page, ...)`: writes `+0x65c` and clears `+0x65b`.
- **Section host match**, `0x1402c169e`, table `0x151652ed4` (31 entries, no bounds check).
- About 59 instructions in the settings crate touch offset `0x65c`, some in other structs. A value
  outside 0..30 would hit unchecked jump tables, so **don't invent a new enum value.**
- A second page → key map with more pages (profile, family_center) lives in another crate at
  `0x146445903`, enum from `0x1470f5f92`, table `0x154213ecc`. Probably navigation or deep links.

## Page registry

Each section-host arm calls a lookup stub, which calls `get::<P>`. `get::<P>` loads a 16-byte
slot `TypeId` (`movdqu`) and checks a 16-byte downcast `TypeId` (`pcmpeqb`). The matching
`register::<P>` functions start at `0x140040fc0`. On 2.0.101321:

| page | arm stub | `get::<P>` | slot TypeId | getter |
|------|----------|-----------|-------------|--------|
| 2 data_and_privacy | `0x14022e9bc` | `0x14003f8c1` | `0x1515fff90` | `0x1403bd360` |
| 3 messaging_permissions | `0x14022ea6b` | `0x14003faab` | `0x1515fffe0` | `0x1403bd350` (MessagingPage) |
| 8 notifications | `0x14022eaf7` | `0x14003fc33` | `0x151600020` | `0x1403bd300` |
| 9 clips | `0x14022e930` | `0x14003f739` | `0x1515fff50` | `0x1403bd2c0` |
| 12 accessibility | `0x14022ead4` | `0x14003fbd1` | `0x151600010` | not read yet |
| 13 (no panel) | `0x14022ea8e` | `0x14003fb0d` | `0x1515ffff0` | `0x1403bd320` |
| 14 system, 16 phoenix | `0x14022e953` | `0x14003f79b` | `0x1515fff60` | not read yet |
| 15 language_and_time | `0x14022ea48` | `0x14003fa49` | `0x1515fffd0` | `0x1403bd2f0` → `0x14032f5b0` |
| 18 activity_privacy | `0x14022ea02` | `0x14003f985` | `0x1515fffb0` | `0x1403bd2b0` |
| 19 connected_apps | `0x14022eab1` | `0x14003fb6f` | `0x151600000` | `0x1403bd2d0` |
| 20 registered_games | `0x14022e9df` | `0x14003f923` | `0x1515fffa0` | `0x1403bd390` (RegisteredGamesPage) |
| 21 overlay | `0x14022e976` | `0x14003f7fd` | `0x1515fff70` | `0x1403bd310` |
| 23, 24 build_overrides, developer_options | `0x14022ea25` | `0x14003f9e7` | `0x1515fffc0` | `0x1403bd2e0` (premium type override) |
| 25 (no panel) | `0x14022e999` | `0x14003f85f` | `0x1515fff80` | `0x1403bd330` (phoenix StaffUpdates) |

The getters were named by the strings their renderers use (`fn-refs --depth 2 <getter>`), so the
names in parentheses are hints rather than proof. Arms 1, 10, 11 and 27–30 call `0x148799e70` and
draw nothing in this host, so those pages are drawn elsewhere. The system/phoenix pair and arm 13
need a closer look. Registrations run in source order, and the last one (`0x1403bd3a0`, whose
renderer has the Phoenix strings) is the Phoenix page.

Page types have `std::any::type_name` strings in the binary
(`discord_desktop_user_settings::nav::settings::messaging::MessagingPage` and so on), which makes
renderers easy to name.

## How the sidebar is built (confirmed live, 2026-12-13)

The sidebar is **not** built from the settings tree. The tree serves search and panel layout. The
sidebar comes from a static section table, and every row is identified by its page value alone.

- **Section table** `0x15163ace0`: 6 entries of `0x40` bytes. `+0x08` translation key `&str`,
  `+0x18` English title `&str`, `+0x30` `&[Page]` slice (pointer + length).

  | entry | section | pages |
  |-------|---------|-------|
  | `0x15163ace0` | General | 1, 2, 3, 8 |
  | `0x15163ad20` | Billing | 26, 27, 28, 29, 30 |
  | `0x15163ad60` | Experience | 10, 11, 12, 13, 14, 15, 16 |
  | `0x15163ada0` | Games & Apps | 20, 18, 9, 21, 19 |
  | `0x15163ade0` | Staff Only | 22, 23, 24 |
  | `0x15163ae20` | Other | 17, 25 |

- **Sidebar render** `0x1402f45a7` (about 15 KB) loops over the 6 sections (`cmp rsi, 0x180`). For
  each it collects visible pages with `0x140340707` (`pages.iter().filter(visible).collect()`; the
  check is `0x14037cef8(env, &page) -> bool`, called once per page), then loops over the result
  (`byte [rbp+0x19d1]` is the current page). A table at `0x151652638` (2 bytes per page) is read
  per row, probably icon or label data.
- **Rows** are built by `0x14009842b`, which boxes a 0x60-byte click closure environment. The page
  is stored at env `+0x48`. Rows and closures are rebuilt on every render.
- **Click**: closure `0x14010d430` (GPUI `entity.update` on `HostState`) runs `0x1400f7910`, which
  reads the captured page, asks `0x1402c0196(state, page, cx)` whether to switch (returns 2 for
  yes), then calls `set_page`. Afterwards page → key (`0x1402be16a`) reports the panel key.

Live results with frida (`tools/live/`):

- The page enum table above is correct: clicks produced 2, 8, 10, 12, 15, 16, 18 and 28 with the
  expected panel keys.
- **Reordering works as a pure data patch.** Pointing Experience's slice at a copy starting with
  16 moved Phoenix to the top of the section (`tools/live/reorder-section.js`).
- Page 13 (poggermode) is in the Experience slice but filtered out by the visibility check.
- Making the key → page lookups return another page changed nothing, since the sidebar never
  calls them.

## The enum problem, and the plan

A row's identity is its page value. Selection, highlight, label, panel key and body are all keyed
by that one byte through compiled `match`es with unchecked jump tables, so:

- a new value (31 and up) would index past the end of every per-page table and jump table;
- borrowing a visible page's value gives two rows that select and highlight together.

What's left is to **claim a page that exists but stays hidden for normal users**. Poggermode (13)
fits. It has a registry-backed body (section-host arm 13 goes through `get::<P>` for slot TypeId
`0x1515ffff0`), no panel key, and the visibility check filters it out. Candidates if 13 ever becomes
visible: 25 (in "Other", hidden, no panel) or the Staff Only pages for non-staff accounts. Only one
page can be claimed this way, so woycord gets a single page, with plugin sections inside it.

Steps:

1. **Placement (data):** point the Experience slice at our copy `[10, 11, 12, 14, 15, 16, 13]`
   (13 moved after Phoenix).
2. **Visibility (hook):** at the entry of `0x14037cef8`, return true for page 13.
3. **Label and icon:** find what turns a page into its row label (likely through `0x151652638` or a
   translation lookup in the render) and return "Woycord" for 13.
4. **Body (data):** swap page 13's getter in the TypeId registry for one that returns our renderer.
5. **Panel key:** page → key returns no key for 13. Check whether that breaks scrolling or
   search, and if so hook `0x1402be243` for 13.
6. **Settings tree:** optional. Only needed if woycord's settings should show up in settings search.

Step 3 is done with a hook on the page → label function `0x1483260a5`, and step 4 by replacing
page 13's renderer `0x1403217a0` instead of the getter: both live in `tools/live/woy-page.js`, which
draws a Woycord page from Discord's own components (`docs/ui-components.md`).

Steps 1 and 2 are confirmed live (`tools/live/claim-page.js`): the visibility check returns 0 for
page 13, forcing it to 1 shows the row after Phoenix, and clicking it calls `set_page 13` and draws
Discord's Poggermode page (a "power mode" easter egg: screen shake and combos while typing). The
hidden page's body renders normally, so swapping its getter (step 4) should be enough for the body.

### Rejected along the way

- Adding a child to `app_section` in the tree: the tree doesn't drive the sidebar.
- Hooking key → page (`0x1402bf805`, `0x148347113`): not on the click path.
- A detour at the section host match (`0x1402c169e`): page 13's arm already calls a replaceable
  getter, so no mid-function patch is needed.
- Replacing the table iterator `0x14834715d` with a NativeCallback: never called, and the run
  ended with Discord crashing. Three frida sessions overlapped then, which is the likelier cause.

Still unknown: the renderer signature (`rcx` out element, `rdx` settings context, `r8`/`r9`, a stack
argument). Phoenix is built with Control Flow Guard and calls our renderer indirectly, so it must
be a valid CFG target. A DLL built without CFG, or memory from `VirtualAlloc`, is.

## Live tools

`tools/live/` is a uv project with frida (`uv run --project tools/live tools/live/run.py <script>`).
It attaches to the running Discord by default; `--spawn <exe>` starts it suspended so hooks see
startup (quit Discord first). Only one session runs at a time (`.session.lock`). Discord logs to
stdout under `--spawn`, including its build identity (`build=<git sha>`, `client_build_number`,
`native_build_number`), which can key the build maps.

## Open questions
- What do the `+0x00` and `+0x50` fields mean, and what do leaves need so that our own controls
  (toggles) read and write woycord state instead of Discord's settings store?
- Is the tree read directly every time, or copied or indexed at startup? `settings_search/index.rs`
  builds a search index from it at least.
- What does the visibility check `0x14037cef8` test for page 13: an experiment, a platform check, a
  user flag? If it reads a flag we can set, step 2 becomes a data patch.
- Is page 13's body drawable while hidden, and what does `0x1402c0196` (switch allowed?) say for it?

## Reading and writing user settings by kind (2.0.101321)

Settings rows that toggle a Discord user setting carry a one-byte **kind** (an enum over bool
user settings), and one getter and one setter handle every kind. Found from the Activity
Privacy page ("Share my activity", element id `ap-share`, setting id `activity_privacy_setting`,
`activity_page.rs`), whose row is built at `0x140341f29` with kind `0x16`.

- Kind 22 (`0x16`) is `status.show_current_game`, what Equicord's GameActivityToggle flips.
- Row builder `0x1402a9488(out, &env, label.., kind)`: reads the value with `0x140245f04`, and
  makes the switch's click closure (vtable `0x151629ad0`: size 0x18, call `0x140295fe0`).
- **Getter** `0x14c7b47bd(settings, kind) -> bool`, a 48-arm match. `settings` is the state's
  `+0x2b0`. Kind 22 reads the bool at `settings+0x160`, present when `settings+0xd0 != 2`.
- State: `0x140245f04` does `client = x + 0x20` (`0x14a0cfbc0`), read-locks with
  `0x14b721310(&guard, client, &Location)` (the lock is `*(*client + 0x7b0) + 0x10`), passes
  `guard[0] + 0x2b0` to the getter, and drops the guard with `0x140069b6e`.
- **Click closure** `0x140295fe0` calls `0x1482558b0(kind, value, handle.., cx)`
  (`discord-desktop-app-api/src/nav.rs:4117`). It looks the handle up in `cx`, clones the
  `Arc<Client>`, sends analytics (`0x14b746b50`, builds an event; changes nothing), then runs the
  async block `nav::settings::user::set_toggle::{{closure}}` (`0x14829bad7`, an entity update;
  vtable `0x154d4ce80`, data `(Arc<Client>, kind, value)`). Its poll `0x1481f2c50` calls the
  **setter** `0x14b70b320(&result, &arc_client, kind, value)`; `result`'s first i32 is -1 on
  success. Calling the setter directly works (confirmed live: the settings page follows).
- The core gets the `Arc<Client>` from the first call to `0x14b721310` (`core/user_settings.zig`).
