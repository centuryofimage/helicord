# Observers: the element tree and the event stream

Most plugins should need only two things from Phoenix: notice when something
appears or happens, then add or change something in response. On the web client
that was a MutationObserver plus FluxDispatcher.subscribe. Phoenix has a
choke point for each, found on 2.0.101321. Addresses are in
`builds/`, under `[a11y.*]` and `[events.*]`.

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
  `prune` exists for the case where it doesn't. The core doesn't install this
  hook itself yet: `tools/live/probes/a11y-tree.js` does, with a copy of
  `helicord.dll`, and prints the tree.
- **From outside:** Windows UI Automation shows the same tree, since AccessKit
  serves it. `tools/live/probes/uia-dump.py` dumps it with nothing injected. It's
  slower and reads only what the adapter exposes, but it's useful for exploring
  and for tests.

Limits:

- Only elements with an ID and a role are in the tree. Plain layout `div`s are
  not, so the tree gives a skeleton with anchors, not every box.
- The tree is for reading. UI is added with the element watcher
  (`docs/design.md`), which sees every `Div`, with or without a role.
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
Phoenix layout. `tools/live/probes/events.js` logs names, sequence numbers and
optionally payloads.

What it doesn't cover yet:

- **Local actions** (user did X in the UI, without a gateway event). Typing and
  sending a message have hooks of their own (`core/outgoing.zig`). The
  observer fan-out `events.observers` handles "local state events" too, but it
  calls a fixed list of functions directly, so it has no registry we could add
  to. Next: find where local events are created (`ops-*` crates, `client/ops/*`)
  and whether they share one entry point.
- **Reading state** (the stores). For many plugins the event stream plus their
  own cache is enough, the way many Vencord plugins only listen to Flux. What
  a first look on 2.0.101652 found:
  - The UI reads through typed selectors, memoized views over the state, each
    named in the exe: `libdiscord_state::people::User`, `people::Member`,
    `people::Roles`, `selectors::ChannelPermissions`, `GuildPermissions`, about
    260 in all. Views hold them as
    `Model<libdiscord::selector_router::Of<libdiscord_state::people::User>>`;
    the router looks a selector up by its params ("a client selector's own
    params, inserted once", `client_selectors.rs:368`). Calling one means
    building its params, which are Rust values with no stable layout.
  - Underneath is one `State` behind a lock (`client/state_access.rs`, with
    `cache_lock.rs`, which panics when locks are taken in the wrong order).
    The core already reads it for user settings: `user_settings.state_read`
    gives `&State`, `own_user` was found by scanning State for a known id.
  - So the likely path for names and channels is the same as `own_user`: from
    `&State`, find the users and channels maps by scanning for the test bot's
    id next to its name, then record the offsets per build with a `find` line.
    Reads must happen on the UI thread under the read guard, and must not hold
    it across a call back into Discord.
  - `client/diagnostics/stores.rs` (function `0x14c578210`) only writes a
    diagnostics section; it lists no stores by name.
- **Changing events** works when the length stays the same: plugins' `edit_event`
  gets the raw JSON in place, on Discord's worker threads. It's called from a
  hook on `events.decode`, which turns the JSON into typed changes;
  dispatch_apply is too late, the chat goes by those. Dropping an event isn't
  possible, but pointing it at an id that doesn't exist has the same effect
  (MessageLogger). Longer JSON would need the buffer's ownership rules.

## Commands going out

What Discord sends on the gateway is JSON too, even though it can decode ETF (READY isn't JSON). The
whole command (`{"op":3,"d":{"status":"invisible",...}}`) passes through `gateway.command_json`
before it's sent, which `core/outgoing.zig` hooks for plugins' `edit_command`.

## What plugins get

- Gateway events by name, on the UI thread, and `edit_event` to change one first
  (`docs/plugins.md`, "Events"). One hook each in the core, shared by every plugin.
- Places in the UI through slots and the element watcher, not through this tree.
- Not built: a callback for elements that appear, change or go, by `author_id`.

## Practical notes

- Running the scripts, and what to watch out for: `docs/reverse-engineering.md`,
  "Live experiments".
- Discord keeps every loaded DLL file open. `a11y-tree.js` loads a renamed copy
  (`helicord-live-<time>.dll`) so `zig build` can still replace `helicord.dll`.
  Delete the copies after Discord exits.
- Payloads and labels contain other people's messages and names. Don't paste
  them into anything that leaves the machine.
