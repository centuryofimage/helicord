# MemberCount

Shows how many members are online, in total and in voice, above the member list.

Ported from Vencord's `src/plugins/memberCount` (authors V, Commandtechno and Apexo). Not ported:
the counts in the server tooltip and the tooltips.

Uses: the `member_list` slot; GUILD_MEMBER_LIST_UPDATE for the counts; READY_SUPPLEMENTAL,
VOICE_STATE_UPDATE and PASSIVE_UPDATE_V2 for voice.
