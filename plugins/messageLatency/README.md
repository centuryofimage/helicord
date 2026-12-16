# MessageLatency

A small bar icon next to messages that took 2 seconds or more to send; hover it for how long. Also
spots senders whose clock is ahead and old Discord Android clients.

Ported from Vencord's `src/plugins/messageLatency` (author arHSM). The
icon comes after the name and time instead of before it, so only the first message of a group can have one. Only
messages received while Discord is running have the needed data.

Uses: the `message_name` slot and MESSAGE_CREATE.
