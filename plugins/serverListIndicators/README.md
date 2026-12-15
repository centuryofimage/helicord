# ServerListIndicators

Shows how many friends are online, how many servers you are in, or both, under the home button.

Ported from Vencord's `src/plugins/serverListIndicators` (authors rini). Not ported: counting
servers you have asked to join.

Uses: the `server_list` slot; READY_SUPPLEMENTAL, PRESENCE_UPDATE, RELATIONSHIP_REMOVE,
GUILD_CREATE, GUILD_DELETE.
