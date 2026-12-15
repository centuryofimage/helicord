# UserVoiceShow

Shows a speaker next to people who are in a voice channel, crossed out if they are muted or
deafened.

Ported from Vencord's `src/plugins/userVoiceShow` (authors Nuckyz and LordElias). Not ported:
messages, profiles, the friends list, the tooltip, clicking, and the locked speaker. People in
channels you can't see get an icon too, which Vencord avoids.

Uses: the `member_name` and `dm_name` slots; READY_SUPPLEMENTAL, VOICE_STATE_UPDATE,
PASSIVE_UPDATE_V2, CHANNEL_CREATE.
