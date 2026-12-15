# CallTimer

How long you've been in a voice channel, in the voice panel.

Ported from Vencord's `src/plugins/callTimer` (author V). Not ported: the time other people have
been connected, in their hover card.

Uses: the `voice_panel` slot; READY_SUPPLEMENTAL, VOICE_STATE_UPDATE and VOICE_SERVER_UPDATE. If
someone else joins a channel of the same server within the same moment as you, the timer can follow
them until you leave and join again.
