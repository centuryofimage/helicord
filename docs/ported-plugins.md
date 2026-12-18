# Ported plugins

Every plugin ported so far, what's missing from each, and how far it was tested. Update this with
each port. Vencord commit: `7d6d15f2`, checked out in `local/ref/vencord`; Equicord: `09159f4`.

"Seen live" means the core logged where the element landed in a running Discord, and
`tools/live/inspect.sh` agreed with the layout. Nobody has judged the looks yet unless it says so.

| Plugin | From | Works | Not done | Tested |
|--------|------|-------|----------|--------|
| AlwaysTrust | Vencord | no "Leaving Discord" dialog for links to other sites | its `file` option, for the dialog about dangerous downloads; links that open a program still ask, as in Vencord | Linux: the same masked link asked with the plugin off and opened in the browser with it on |
| BetterYouTubeEmbeds | Vencord | no ads in YouTube embeds (`blockAds`), videos UMG blocks play (`fixBlockedEmbeds`) | Watch Together. Ads are removed differently: Vencord's filter missed about half of them here, since YouTube also sends the player's data by XMLHttpRequest or one level deeper | Linux: 14 plays in a row without an ad, where most had one; a blocked Vevo video plays. Not on Windows yet |
| CharacterCounter | Vencord | characters typed so far and the limit, by the message box, red near the limit (`colorEffects`) | the box for editing a message. Vencord knows whether you have Nitro; here it's an option (`nitro`) | seen live on Linux, unit tests |
| ClearURLs | Vencord | removes tracking parameters from links you send, before they're shown or sent | messages you edit; its own shorter list of parameters, where Vencord downloads the ClearURLs project's regexes | a YouTube link sent in the test server, checked by the bot; unit tests |
| Declutter | Equicord | gift button, server boosts, the arrows next to mute and deafen, the shop and (ours) Nitro above the DM list | decorations, nameplates, profile effects and frames, server tags, name styles, billing settings, locked emoji, tooltips, the account popout | every option seen live on Linux; unit tests for hiding |
| FixSpotifyEmbeds | Vencord | volume of Spotify embeds | applies when playback starts, so an embed that is already playing keeps its volume | the page's volume went from 0.8 to 0.1 live on Linux |
| GameActivityToggle | Equicord | button, icon states, click, tooltip | right-click Spotify menu, old icon option, location in the Toolbox | used by hand |
| HideQuests | Equicord (Questify) | the Quests row above the DM list, the quest above the user panel | the badge on profiles, promotions in the friends and member lists, the sponsored banner; everything else Questify does | both seen live on Linux |
| MemberCount | Vencord | online, total and voice counts above the member list, tooltips | counts in the server tooltip | seen live, unit tests |
| MessageLatency | Vencord | icon and tooltip on late messages, clock ahead, old Android clients, `ignoreSelf` | the icon is after the name and time, not before them | seen live, `ignoreSelf` too; unit tests; looks checked by hand |
| MessageLogger | Vencord | deleted messages stay, with a red overlay; earlier versions of edited messages above the text; `logDeletes`, `logEdits`, `ignoreBots`, `ignoreSelf` | deleted attachments, red text style, collapsing, the history window and edit times, markdown in old versions, the other ignore options, the "Clear Message Log" item for users. Discord's rows that make no sense for a deleted message (pin, delete, ...) stay. Clearing a deleted message hides it, where Vencord removes it from Discord's store. Edits only for messages that arrived while Discord was running: others have no known earlier text. Your own deletions always go: the client removes them itself | single and bulk deletions and edits by the test bot, with `ignoreBots` off; "Toggle Deleted Highlight", "Clear Message History" (edited and deleted) and the channel's "Clear Message Log" clicked live on Linux; `ignoreSelf` only in unit tests; checked by hand |
| NoMiddleClickPaste | Vencord | Linux: the middle button doesn't paste the selection | | Linux: a middle click pasted nothing with the plugin, the selection without it |
| NoSystemBadge | Vencord | no unread count on the taskbar and tray icons | on 2.0.101321 only the tray icon (no taskbar entry found); changes with the next message, not when turned on | Linux: the count Discord sent went from 232 to 0 and hidden, the tray icon stayed plain. Not on Windows yet |
| NotificationVolume | Vencord | a separate volume for Discord's sounds; 0 doesn't play them | | Linux: the volume sent to the sound thread at 100, 25 and 0, for mute, unmute and a mention. Ringing not tried |
| OpenInApp | Vencord | Spotify, Steam, Epic Games, Tidal and Apple Music links open in their apps, each an option; the browser when the app is missing | short links (`spotify.link`, `s.team`), profile connections | Linux: Spotify and Steam links went to stand-in apps once each, not the browser. A missing app only checked on Windows, outside Discord |
| PlatformIndicators | Vencord | icons in the member list and (ours) the DM list, in status colors, tooltips | profile badges, icons in messages, your own sessions, `colorMobileIndicator` | seen live, unit tests; looks checked by hand |
| SendTimestamps | Vencord | `` `23:30` `` becomes a timestamp when you send it | the button and its dialog to pick a date | seen live on Linux, unit tests |
| ServerListIndicators | Vencord | online friends, servers, or both under the home button | servers you've asked to join; a new mode needs a resize or restart to lay out | seen live, unit tests |
| SilentMessageToggle | Vencord | a button by the message box that sends without notifying, `persistState`, `autoDisable` | | live on Linux: the bot read flag 4096 on the message and 0 on the next one |
| SilentTyping | Vencord | hides your typing, `showTypingIn`, a toggle button by the message box (`showIcon`) | the message box's context menu item, the `/silenttype` command | on and off live, with the test bot watching the gateway; the button and its tooltip seen; `showTypingIn` only in unit tests; checked by hand |
| TextReplace | Vencord | replaces text in messages you send, also with regexes: JavaScript's syntax and replacements, run by Oniguruma | "only if includes", a list to edit: rules are two options, `find=>replace|...` and `/find/flags=>replace|...`. Invalid regexes are only reported in the log | seen live on Linux, unit tests |
| TypingIndicator | Vencord | dots on a channel's row, tooltip with names | avatars, `includeMutedChannels`, blocked and ignored users, threads | dots and tooltip seen live on a text channel, with the test bot typing; voice channel rows only in unit tests |
| Unindent | Vencord | removes the shared indentation from code blocks you send | | seen live on Linux, unit tests |
| UserVoiceShow | Vencord | speaker, muted and deafened icons in the member and DM lists | messages, profiles, friends list, tooltip, click to open or join, locked speaker. People in channels you can't see get an icon too; Vencord hides those | seen live in both lists, unit tests; looks checked by hand in the member list |
| VcNarrator | Vencord | joins, leaves and moves in your voice channel, your mute and deafen, through the system's voices; the messages, voice, volume and rate are options | channel names ("your channel" or "another channel"), stage channels aren't skipped, your other clients aren't told apart, the rate is 30-300 % | Linux: "joined", "deafened", "undeafened", "left" reached speech-dispatcher in order. On Windows only `os.Speaker` alone, at volume 0 |

## What's missing in the core

Most gaps above come down to a few things plugins can't do yet:

- **Discord's stores**: users' names and avatars, permissions, muted channels, relationships. READY
  has most of it but isn't JSON on 2.0.101321, so plugins only know what later events say.
- **Profiles and messages**: no slots there yet.
- **Context menus**: items at the end of the message, channel and member menus only, not inside
  submenus or at a chosen place, and Discord's own rows can't be hidden. The member menu hasn't been
  tried.
- **Images**: avatars.

## Looked at, not ported

- **ReplyTimestamp** (Vencord): a reply's preview has no readable id of the message it answers, only
  hashes. MESSAGE_CREATE has it, but older messages would get no timestamp.
- **CallTimer** (Vencord): ported, then removed on 2026-12-15. Phoenix shows its own call timer next
  to the channel name.
- **HideAttachments** (Vencord): the block of a message's attachments has no id, and by position it
  can't be told from the toolbar that shows on hover.
- **OnePingPerDM** (Vencord): `sound` says which sound plays, not for which channel, and plugins don't
  know what you've read.
- **NoF1** (Vencord): no F1 binding was found in Phoenix.

## Next

RelationshipNotifier needs names for friends and servers, and a way to notify.

DisableCallIdle: look for who uses the text `idle call disconnect` (`CallIdleManager`). Testing it
takes a DM call left alone for 3 minutes. Being moved to the AFK channel is in
`ops-voice/src/guild_afk_timeout.rs`.

CustomIdle: the thread at `0x148a7a9fb` (2.0.101652) only reports activity, from `GetLastInputInfo`.
What compares it with 10 minutes hasn't been found; `client/src/ops/presence.rs` is the place to look.

SecretRingToneEnabler: `call_ringing_beat` and `call_ringing_snow_halation` are in the exe. `sound`
gets its samples already loaded, so it can't swap them; the lookup by name before it
(`0x148c393fe` on 2.0.101652) could.
