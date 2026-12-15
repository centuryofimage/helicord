# MessageLatency

A small bar icon next to messages that took 2 seconds or more to send; hover it for how long. Also
spots senders whose clock is ahead and old Discord Android clients.

Ported from Vencord's `src/plugins/messageLatency` (author arHSM). Not ported: `ignoreSelf`. The
icon sits left of the text instead of before the name, so it also shows on grouped messages. Only
messages received while Discord is running have the needed data.

Uses: the `message` slot (overlay) and MESSAGE_CREATE.
