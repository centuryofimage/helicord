# MessageLogger

Keeps deleted messages in the chat, marked red, until Discord loads the channel again. Off by
default and paused: not tested with a real deletion yet.

Ported from Vencord's `src/plugins/messageLogger`. Not ported: edits, deleted attachments, the red
text style, collapsing, most ignore options and the menu items.

Uses: the `message` slot (overlay), MESSAGE_CREATE, and `edit_event` on MESSAGE_DELETE and
MESSAGE_DELETE_BULK.
