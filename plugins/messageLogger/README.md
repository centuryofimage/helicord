# MessageLogger

Keeps deleted messages in the chat, marked red, until Discord loads the channel again. Off by
default.

Ported from Vencord's `src/plugins/messageLogger`. Not ported: edits, deleted attachments, the red
text style, collapsing, the other ignore options and the menu items. Messages you delete yourself
always go, because the client removes them without waiting for the event.

Uses: the `message` slot (overlay), MESSAGE_CREATE, and `edit_event` on MESSAGE_DELETE and
MESSAGE_DELETE_BULK.
