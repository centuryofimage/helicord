# Observers: the element tree and the event stream

Most plugins should need only two things from Phoenix: notice when something
appears or happens, then add or change something in response. On the web client
that was a MutationObserver plus FluxDispatcher.subscribe. Phoenix has a
choke point for each, found on 2.0.101321. Addresses are in
`builds/2.0.101321.toml` under `[a11y.*]` and `[events.*]`.

## The element tree (UI watching)

GPUI builds an accessibility tree every frame. Any element with an ID and a
role becomes an AccessKit node, and GPUI sends an `accesskit::TreeUpdate` to the
Windows adapter. Phoenix uses accesskit 0.25.2 from crates.io unmodified, so we
can measure its layout in `lab/` with the same compiler.

What a node carries that matters to us:

- **`author_id`**: the ID Discord's code gave the element. Examples:
  `chat-composer`, `rail-guild`, `rail-folder`, `sidebar-channel`,
  `user-panel-settings`, `message-content-<message id>`,
  `chat-messages-<channel>-<message>`, `channel-actions-<channel>`. These come
  from Discord's source, so they are the most stable selectors we have. They
  survive layout changes and only break when someone renames an element.
- role, label (accessible name), children, bounds (window coordinates).
- Node IDs are hashes of the element's `GlobalElementId` path and stay the same
  across frames.

How we read it:

- **In process:** hook `a11y.send_update`, whose third argument is the update.
  `core/a11y.zig` mirrors the layouts and keeps a `Tree` of elements. Every
  update seen so far carried the whole tree (246 nodes in a chat view), so
  `prune` exists for the case where it doesn't. `tools/live/a11y-tree.js` loads
  `woycord.dll` into Discord and prints the tree.
- **From outside:** Windows UI Automation shows the same tree, since AccessKit
  serves it. `tools/live/uia-dump.py` dumps it with nothing injected. It's
  slower and reads only what the adapter exposes, but it's useful for exploring
  and for tests.

Limits:

- Only elements with an ID and a role are in the tree. Plain layout `div`s are
  not, so the tree gives a skeleton with anchors, not every box.
- The tree is for reading. To add UI we still go through Discord's slots or
  registries, using the tree to know when and where: "the settings sidebar is
  open", "message X is on screen at these bounds".
- GPUI builds the update only while accessibility is active, which starts when
  a UIA client first asks. In the session where this was found, `uia-dump.py`
  ran before the hook, so it may be what turned it on. Unchecked: whether a
  fresh Discord with no screen reader sends updates at all. If not, the core
  has to activate it, for example by making one UIA query of its own at
  startup.

## The event stream (state watching)

Every gateway event passes through `events.dispatch_apply` before Discord's
reducers and observers run. Events come in **batches**: its second argument is a
`Vec` (capacity, pointer at +0x08, length at +0x10) of 0xb0-byte records. It runs
on Discord's worker threads, not the UI thread. A record:

| offset | field |
|-------:|-------|
| +0x08 | u64 gateway sequence number |
| +0x10 | `String` event name: `MESSAGE_CREATE`, `PRESENCE_UPDATE`, `TYPING_START`, ... |
| +0x38 | pointer to the raw JSON payload |
| +0x40 | payload length |

That's the same (type, payload) shape a Flux action had, and the payload is the
documented gateway JSON, so plugins can parse it without depending on any
Phoenix layout. `tools/live/events.js` logs names, sequence numbers and
optionally payloads.

What it doesn't cover yet:

- **Local actions** (user did X in the UI, without a gateway event). The
  observer fan-out `events.observers` handles "local state events" too, but it
  calls a fixed list of functions directly, so it has no registry we could add
  to. Next: find where local events are created (`ops-*` crates, `client/ops/*`)
  and whether they share one entry point.
- **Reading state** (the stores). `state-core` selectors and
  `client/diagnostics/stores.rs` are the leads. For many plugins the event
  stream plus their own cache is enough, the way many Vencord plugins only
  listen to Flux.
- **Changing events** works when the length stays the same: plugins' `edit_event`
  gets the raw JSON in place, on Discord's worker threads, before dispatch_apply.
  Dropping one isn't possible, but pointing it at an id that doesn't exist should
  have the same effect (MessageLogger, not tested with a real deletion). Longer
  JSON would need the record's ownership rules.
- **The user's own id.** Not in READY_SUPPLEMENTAL's merged_members. State (from
  `user_settings.state_read`) holds user ids at +0x2588 and +0x3778 on
  2.0.101321, unidentified: compare them with CallTimer's `me` after joining a
  voice channel.

## What a plugin looks like on top of this

```
on_event("MESSAGE_CREATE", fn(json))          -> event stream
on_element("#chat-composer", fn(el, change))  -> element tree, appeared/changed/gone
add_to_page(page, builder)                    -> settings registry (docs/settings.md)
```

The first two use one hook each in core, shared by every plugin. Only the
third kind (adding UI) still needs per-surface work in `patches.toml` and core.

## Practical notes

- Live scripts take parameters with `--param key=value`, passed to
  `rpc.exports.init`. Summaries go in `rpc.exports.finish()`, which `run.py`
  prints before detaching. Messages sent from `dispose` are lost in the unload.
- Discord keeps every loaded DLL file open. `a11y-tree.js` loads a renamed copy
  (`woycord-live-<time>.dll`) so `zig build` can still replace `woycord.dll`.
  Delete the copies after Discord exits.
- Payloads and labels contain other people's messages and names. Don't paste
  them into anything that leaves the machine.
