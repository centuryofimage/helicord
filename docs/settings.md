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

`dumps/settings-tree.py <exe> <node>` prints a subtree.

## Adding a tab (plan, untested)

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
- **Panel key → page**, `0x1402bf805(out, state, key, len, cx)`: first a linear search of a small
  static table at `0x15163aba0` (24-byte entries: `&str` key, page byte; only `account_standing` → 6
  and `family_center` → 7), then a general lookup through the tree held by the state (`state+0x140`).
  On a hit it writes the page to `out[0]` and `-1` to `out+8`. Its caller `0x1402c04e9` stores the
  page at `0x1402c05ae` unless it's `0xff` or unchanged.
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

## Adding a page body (revised plan)

Borrow an existing page value rather than adding one, and keep code hooks at function entries:

1. **Tree:** data patch as above. Our sidebar item has its own key (`woycord_sidebar_item`,
   `woycord_panel`).
2. **Selection:** hook the entry of panel key → page (`0x1402bf805`). For `woycord_panel`, set a
   core flag, write the borrowed page value to `out[0]` and `-1` to `out+8`, and return. For
   anything else, clear the flag and call the original.
3. **Body:** the borrowed page's arm fetches its getter from the TypeId registry and calls the
   renderer the getter returns. Replace that registry value at runtime (a heap data patch, no code)
   with a getter that returns our renderer. Ours draws woycord's page when the flag is set and
   calls the original renderer otherwise.
4. **Page → key** (`0x1402be243`) will report the borrowed page's panel key, which may move the
   sidebar highlight back to that page. If so, hook its entry too: when our flag is set, call
   `0x1402be16a` with `woycord_panel` instead.

Borrow a simple page with no extra handling in the host, probably `language_and_time` (15). This
needs a live test.

Still unknown: the renderer signature (`rcx` out element, `rdx` settings context, `r8`/`r9`, a stack
argument). Phoenix is built with Control Flow Guard and calls our renderer indirectly, so it must
be a valid CFG target. A DLL built without CFG, or memory from `VirtualAlloc`, is.

## Open questions
- What do the `+0x00` and `+0x50` fields mean, and what do leaves need so that our own controls
  (toggles) read and write woycord state instead of Discord's settings store?
- Is the tree read directly every time, or copied or indexed at startup? `settings_search/index.rs`
  builds a search index from it at least.
- What does the general key → page lookup in `0x1402bf805` read from the tree? If the page byte
  comes from a field of our node, step 2 above becomes a data patch.
