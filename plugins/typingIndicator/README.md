# TypingIndicator

Shows animated dots on a channel while someone is typing in it.

Ported from Vencord's `src/plugins/typingIndicator` (authors Nuckyz, fawn and Sqaaakoi). Not ported:
avatars, and the muted, blocked and ignored options.

Uses: the `channel_row` (voice) and `text_channel_row` slots; TYPING_START and MESSAGE_CREATE.
