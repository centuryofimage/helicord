# PlatformIndicators

Shows where someone is online (desktop, web, mobile, console, VR) next to their name.

Ported from Vencord's `src/plugins/platformIndicators` (authors kemo, sunnie, Nuckyz and V). Not
ported: profile badges, icons in messages, your own sessions, tooltips and `colorMobileIndicator`.
The DM list is our addition.

Uses: the `member_name` and `dm_name` slots; READY_SUPPLEMENTAL, PRESENCE_UPDATE,
GUILD_MEMBER_LIST_UPDATE, CHANNEL_CREATE.
