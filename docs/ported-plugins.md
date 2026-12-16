# Ported plugins

Every plugin ported so far, what's missing from each, and how far it was tested. Update this with
each port. Vencord commit: `7d6d15f2`, checked out in `local/ref/vencord`; Equicord: `09159f4`.

"Seen live" means the core logged where the element landed in a running Discord, and
`tools/live/inspect.sh` agreed with the layout. Nobody has judged the looks yet unless it says so.

| Plugin | From | Works | Not done | Tested |
|--------|------|-------|----------|--------|
| BetterYouTubeEmbeds | Vencord | no ads in YouTube embeds (`blockAds`), videos UMG blocks play (`fixBlockedEmbeds`) | Watch Together. Ads are removed differently: Vencord's filter missed about half of them here, since YouTube also sends the player's data by XMLHttpRequest or one level deeper | Linux: 14 plays in a row without an ad, where most had one; a blocked Vevo video plays. Not on Windows yet |
| ClearURLs | Vencord | removes tracking parameters from links you send, before they're shown or sent | messages you edit; its own shorter list of parameters, where Vencord downloads the ClearURLs project's regexes | a YouTube link sent in the test server, checked by the bot; unit tests |
| Declutter | Equicord | gift button, server boosts, the arrows next to mute and deafen, the shop and (ours) Nitro above the DM list | decorations, nameplates, profile effects and frames, server tags, name styles, billing settings, locked emoji, tooltips, the account popout | every option seen live on Linux; unit tests for hiding |
| GameActivityToggle | Equicord | button, icon states, click, tooltip | right-click Spotify menu, old icon option, location in the Toolbox | used by hand |
| HideQuests | Equicord (Questify) | the Quests row above the DM list, the quest above the user panel | the badge on profiles, promotions in the friends and member lists, the sponsored banner; everything else Questify does | the row seen live on Linux; the quest above the user panel hasn't shown up to test |
| MemberCount | Vencord | online, total and voice counts above the member list, tooltips | counts in the server tooltip | seen live, unit tests |
| MessageLatency | Vencord | icon and tooltip on late messages, clock ahead, old Android clients, `ignoreSelf` | the icon is after the name and time, not before them | seen live, `ignoreSelf` too; unit tests; looks checked by hand |
| MessageLogger | Vencord | deleted messages stay, with a red overlay; earlier versions of edited messages above the text; `logDeletes`, `logEdits`, `ignoreBots`, `ignoreSelf` | deleted attachments, red text style, collapsing, the history window and edit times, markdown in old versions, the other ignore options, menu items to clear the log. Edits only for messages that arrived while Discord was running: others have no known earlier text. Your own deletions always go: the client removes them itself | single and bulk deletions and edits by the test bot, with `ignoreBots` off; `ignoreSelf` only in unit tests; checked by hand |
| PlatformIndicators | Vencord | icons in the member list and (ours) the DM list, in status colors, tooltips | profile badges, icons in messages, your own sessions, `colorMobileIndicator` | seen live, unit tests; looks checked by hand |
| ServerListIndicators | Vencord | online friends, servers, or both under the home button | servers you've asked to join; a new mode needs a resize or restart to lay out | seen live, unit tests |
| SilentTyping | Vencord | hides your typing, `showTypingIn`, a toggle button by the message box (`showIcon`) | the message box's context menu item, the `/silenttype` command | on and off live, with the test bot watching the gateway; the button and its tooltip seen; `showTypingIn` only in unit tests; checked by hand |
| TypingIndicator | Vencord | dots on a channel's row, tooltip with names | avatars, `includeMutedChannels`, blocked and ignored users, threads | dots and tooltip seen live on a text channel, with the test bot typing; voice channel rows only in unit tests |
| UserVoiceShow | Vencord | speaker, muted and deafened icons in the member and DM lists | messages, profiles, friends list, tooltip, click to open or join, locked speaker. People in channels you can't see get an icon too; Vencord hides those | seen live in both lists, unit tests; looks checked by hand in the member list |

## What's missing in the core

Most gaps above come down to a few things plugins can't do yet:

- **Discord's stores**: users' names and avatars, permissions, muted channels, relationships. READY
  has most of it but isn't JSON on 2.0.101321, so plugins only know what later events say.
- **Profiles and messages**: no slots there yet.
- **Context menus**: no way to add items.
- **Images**: avatars.

## Looked at, not ported

- **ReplyTimestamp** (Vencord): a reply's preview has no readable id of the message it answers, only
  hashes. MESSAGE_CREATE has it, but older messages would get no timestamp.
- **CallTimer** (Vencord): ported, then removed on 2026-12-15. Phoenix shows its own call timer next
  to the channel name.
- **NoF1** (Vencord): no F1 binding was found in Phoenix.

## Next

RelationshipNotifier needs names for friends and servers, and a way to notify.

SilentMessageToggle: `edit_message` is too late for it. By then Discord has taken `@silent` out of
the text and stored the flag somewhere we haven't found.
