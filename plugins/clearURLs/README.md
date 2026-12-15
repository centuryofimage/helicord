# ClearURLs

Removes tracking parameters (`utm_source`, `fbclid`, YouTube's `si`) from links in messages you
send, before they're shown or sent. Off by default.

Ported from Vencord's `src/plugins/clearURLs`. Vencord downloads the ClearURLs project's rules;
this has a shorter list of its own in `plugin.zig`, so nothing is downloaded. Messages you edit
aren't cleaned yet.

Uses: the `edit_message` callback.
