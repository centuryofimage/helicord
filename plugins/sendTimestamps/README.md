# SendTimestamps

A time in backticks in a message you send, such as `` `12:30` `` or `` `3:51 PM` ``, becomes a
timestamp that everyone sees in their own time zone. It means the next time it's that late.

Ported from Vencord's `src/plugins/sendTimestamps`. Not ported: the button that opens a date picker,
and messages you edit.

Uses: `edit_message`, `unix_time` and `local_offset`.
