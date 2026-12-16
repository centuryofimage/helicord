# SilentMessageToggle

A bell next to the message box's buttons. While it isn't crossed out, your messages are sent like with
`@silent`: nobody gets a notification. It turns itself off after one message (`autoDisable`) and when
you go to another channel (unless `persistState`).

Ported from Vencord's `src/plugins/silentMessageToggle`.

Uses: `edit_flags`, `options_changed` and the `composer_buttons` slot.
