# MessageLogger

Keeps deleted messages in the chat, marked red, and shows what edited messages said before in grey
above their text, until Discord loads the channel again (deletions) or restarts (edits). Off by
default.

Ported from Vencord's `src/plugins/messageLogger`. Not ported: deleted attachments, the red text
style, collapsing, the history window, the other ignore options and the menu items. Messages you
delete yourself always go, because the client removes them without waiting for the event. An edit
only shows if the message arrived while Discord was running, since the event has just the new text.

Uses: the `message` slot (overlay) and `message_text`, MESSAGE_CREATE, MESSAGE_UPDATE, and
`edit_event` on MESSAGE_DELETE and MESSAGE_DELETE_BULK.
