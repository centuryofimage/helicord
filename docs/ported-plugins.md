# Ported plugins

Every plugin ported so far, what's missing from each, and how far it was tested. Update this with
each port. Vencord commit: `7d6d15f2`, checked out in `ref/vencord`.

"Seen live" means the core logged where the element landed in a running Discord, and
`tools/live/inspect.sh` agreed with the layout. Nobody has judged the looks yet unless it says so.

| Plugin | From | Works | Not done | Tested |
|--------|------|-------|----------|--------|
| GameActivityToggle | Equicord | button, icon states, click, tooltip | right-click Spotify menu, old icon option, location in the Toolbox | used by hand |
| CallTimer | Vencord | timer in the voice panel, both formats | other people's time in their hover card | unit tests only: **needs someone in a voice channel** to check the place (`voice_panel` slot) |
| MemberCount | Vencord | online, total and voice counts above the member list, tooltips | counts in the server tooltip | seen live, unit tests |
| MessageLatency | Vencord | icon and tooltip on late messages, clock ahead, old Android clients | `ignoreSelf`; the icon is left of the text, not before the name | icon seen live by the user, unit tests |
| MessageLogger | Vencord | deleted messages stay, with a red overlay; `ignoreBots` for messages seen since login | edits, deleted attachments, red text style, collapsing, the other ignore options, menu items to clear the log | overlay seen live; hiding a deletion only in unit tests. **Paused** until someone can delete test messages |
| PlatformIndicators | Vencord | icons in the member list and (ours) the DM list, in status colors, tooltips | profile badges, icons in messages, your own sessions, `colorMobileIndicator` | seen live, unit tests |
| ServerListIndicators | Vencord | online friends, servers, or both under the home button | servers you've asked to join; a new mode needs a resize or restart to lay out | seen live, unit tests |
| TypingIndicator | Vencord | dots on a channel's row, tooltip with names | avatars, `includeMutedChannels`, blocked and ignored users, threads | unit tests only |
| UserVoiceShow | Vencord | speaker, muted and deafened icons in the member and DM lists | messages, profiles, friends list, tooltip, click to open or join, locked speaker. People in channels you can't see get an icon too; Vencord hides those | seen live in both lists, unit tests |

## What's missing in the core

Most gaps above come down to a few things plugins can't do yet:

- **Who you are**: your own user id. READY_SUPPLEMENTAL doesn't give it away (checked), so options like
  `ignoreSelf` are missing.
- **Discord's stores**: users' names and avatars, permissions, muted channels, relationships. READY
  has most of it but isn't JSON on 2.0.101321, so plugins only know what later events say.
- **Profiles and messages**: no slots there yet.
- **Context menus**: no way to add items.
- **Images**: avatars.

## Next

RelationshipNotifier needs names for friends and servers, and a way to notify. NoF1 only if Phoenix
turns out to bind F1; no binding was found in its strings. MessageLogger when there is a channel to delete test messages in.

Plugins that change or send messages (SilentTyping, ClearURLs, SilentMessageToggle) need a hook on
outgoing requests and a channel where test messages are fine.
