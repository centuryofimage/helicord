/*
 * Helicord plugin API.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Helicord's own plugins are Zig (plugins/<id>/plugin.zig, through the binding
 * in api/helicord.zig) and are built into the core. A plugin can also be a DLL
 * in any language in Helicord's plugins folder that exports
 *
 *     const HeliPlugin *helicord_plugin(void);
 *
 * The core loads it at startup, checks api_version, and calls start() with
 * the API table. Everything here is build-independent: the core maps it to
 * the running Discord build, and a plugin that only uses this header keeps
 * working across Discord updates.
 *
 * Threads: start() runs while Discord is starting, before its UI exists. Every
 * callback that gets the API table runs on Discord's UI thread, so a plugin
 * needs no locks. edit_event and edit_message don't get it: they run on
 * Discord's own threads. Called from any other thread, the API's functions do
 * nothing and log that, except log, theme_color and the clocks.
 * Don't keep a HeliDraw or a HeliEvent past the callback that got it.
 */
#ifndef HELICORD_H
#define HELICORD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define HELICORD_API_VERSION 2

typedef struct HeliApi HeliApi;
/* Drawing in progress; only valid inside a draw callback. */
typedef struct HeliDraw HeliDraw;
/* One element a plugin added. */
typedef struct HeliElement HeliElement;

/* Colors are 0xRRGGBBAA. */
typedef uint32_t HeliColor;

/* Colors from Discord's theme, by role, for api->theme_color. */
typedef enum HeliThemeColor {
    HELI_COLOR_ICON,       /* an icon button at rest */
    HELI_COLOR_ICON_HOVER, /* ... under the cursor */
    HELI_COLOR_DANGER,     /* red: off, muted, destructive */
    HELI_COLOR_HOVER_BG,   /* the background of a hovered button */
    HELI_COLOR_TEXT,       /* names, headings */
    HELI_COLOR_TEXT_MUTED, /* secondary text */
    HELI_COLOR_ONLINE,     /* status colors */
    HELI_COLOR_IDLE,
    HELI_COLOR_DND,
    HELI_COLOR_OFFLINE,
} HeliThemeColor;

/* A tooltip, filled in by an element's `tooltip` callback. */
typedef struct HeliTooltip {
    /* In: where the cursor is, from the element's top left. */
    float x, y;
    /* In: the whole element. Change them to point at a part of it. */
    float about_x, about_y, about_w, about_h;
    /* Out: NUL-terminated UTF-8; \n starts a new line. */
    char text[512];
} HeliTooltip;

typedef struct HeliElementDesc {
    /* Size in logical pixels, unless `measure` is set. A negative width is as
     * wide as the place allows; element_size tells draw what that came to. */
    float width, height;
    /* Handed back to the callbacks. */
    void *user;
    /* Draw at (0, 0) to (width, height). */
    void (*draw)(void *user, const HeliApi *api, HeliElement *self, HeliDraw *d);
    /* A left click on the element (button pressed and released on it). */
    void (*click)(void *user, const HeliApi *api, HeliElement *self);
    /* For a raw selector: nonzero puts it first among the Div's children
     * instead of last. A slot decides this itself. */
    int prepend;
    /* Optional. Called before layout for each place the slot matches. `key` says
     * which one: the user, channel or guild id Discord gave the row (0 if it
     * has none). Set the size and return nonzero, or return 0 to add nothing
     * there. Slots whose place repeats, such as "member_name", need this. */
    int (*measure)(void *user, const HeliApi *api, uint64_t key, float *width, float *height);
    /* Nonzero: covers the Div it's added to and takes no space, so the size is
     * ignored. element_size gives the real one. Doesn't block clicks. */
    int overlay;
    /* Optional. What to show over the element while the cursor is on it.
     * Return 0 for nothing. Called often: on mouse moves and while drawing. */
    int (*tooltip)(void *user, const HeliApi *api, HeliElement *self, HeliTooltip *tip);
} HeliElementDesc;

/* A gateway event: https://docs.discord.com/developers/events/gateway-events,
 * plus the ones only Discord's own clients get. */
typedef struct HeliEvent {
    const char *name; /* "MESSAGE_CREATE" */
    const char *json; /* the payload (`d`), NUL-terminated */
    size_t json_len;
    uint64_t sequence;
} HeliEvent;

typedef enum HeliOptionKind {
    HELI_OPTION_BOOL,
    HELI_OPTION_INT,    /* between min and max */
    HELI_OPTION_SELECT, /* an index into `choices` */
    HELI_OPTION_STRING,
} HeliOptionKind;

/* A setting of the plugin, shown on its page and saved by the core. */
typedef struct HeliOption {
    const char *key; /* in settings.json and for option_*; NULL ends the list */
    const char *description;
    HeliOptionKind kind;
    int default_value; /* BOOL, INT, SELECT */
    const char *default_string;
    int min, max;
    const char *const *choices; /* SELECT; ends with NULL */
} HeliOption;

/* An item in one of Discord's context menus, under its own. */
typedef struct HeliMenuItem {
    /* What was right-clicked:
     *     "message"  a message; key: message id
     *     "channel"  a channel in the channel list; key: channel id
     *     "user"     someone in the member list; key: user id */
    const char *menu;
    const char *label;
    const char *icon; /* an SVG document as for api->svg, or NULL */
    int danger;       /* red, like Discord's Delete Message */
    void *user;       /* handed back to the callbacks */
    /* Optional. Return 0 to leave the item out. Called for every frame. */
    int (*shown)(void *user, const HeliApi *api, uint64_t key);
    /* The menu closes by itself. */
    void (*click)(void *user, const HeliApi *api, uint64_t key);
} HeliMenuItem;

struct HeliApi {
    uint32_t version; /* HELICORD_API_VERSION the core was built with */
    uint32_t size;    /* sizeof(HeliApi) on the core's side */

    /* A line in helicord.log, prefixed with the plugin's name. */
    void (*log)(const char *message);

    /* Add an element to a place in Discord's UI. `where` is a slot name:
     *
     *     "user_area"        the row with mute, deafen and settings
     *     "settings_footer"  under the version lines in settings
     *     "member_list"      above the member list
     *     "member_name"      after a name in the member list; key: user id
     *     "dm_name"          after a name in the DM list; key: channel id
     *     "channel_row"      the right end of a voice channel in the channel
     *                        list; key: channel id
     *     "text_channel_row" the same for text channels
     *     "channel"          a channel's whole row in the channel list;
     *                        key: channel id
     *     "voice_panel"      under the channel's name while in voice
     *     "server_list"      above the server list
     *     "message"          a message in the chat; key: message id
     *     "message_name"     after the author's name and the time, which only
     *                        the first of a group of messages has. As tall as
     *                        that line and takes no room; key: message id
     *     "message_text"     above a message's text; key: message id
     *     "composer_buttons" the buttons right of the message box, 32 by 32
     *
     * Slots are mapped per Discord build, so prefer them. `where` can also be
     * a raw watcher selector for trying things out: a chain of `#id`, or the
     * child index of a Div without one, joined by '>', such as "#account-row > #el", as the inspector
     * (Ctrl+Shift+click in dev runs) prints them. A raw selector can break
     * on any Discord update; ask for a slot once it works.
     * NULL if the slot is unknown or off on this build, the selector doesn't
     * parse, or there's no room. */
    HeliElement *(*add_element)(const char *where, const HeliElementDesc *desc);

    /* Whether the cursor is over the element, by GPUI's own hit test. */
    int (*hovered)(HeliElement *e);

    /* Drawing, in the element's coordinates. */
    void (*rect)(HeliDraw *d, float x, float y, float w, float h, HeliColor color, float radius);
    /* One line in Discord's font (gg sans, 14 px, an 18 px line), top left
     * at (x, y). */
    void (*text)(HeliDraw *d, float x, float y, const char *text, HeliColor color);

    /* Discord's bool user settings by name, e.g. "status.show_current_game".
     * get: 1 or 0, or -1 if unknown or not available yet.
     * set: 0 on success, -1 otherwise. Not from measure or draw. */
    int (*get_user_setting)(const char *name);
    int (*set_user_setting)(const char *name, int value);

    /* Redraw your elements, when what they show has changed. Only the parts of
     * the window they're in, so it's fine for an animation. Not from measure or
     * draw. */
    void (*redraw)(void);

    /* A color of Discord's current theme. */
    HeliColor (*theme_color)(HeliThemeColor which);

    /* An SVG document (NUL-terminated text) in one color, as wide as the box
     * and centered in it. Only its shape counts, not its own colors, as
     * with Discord's icons: draw it twice for two colors. Rendered by
     * Discord's resvg and cached after the first draw. The height
     * isn't fitted: a tall, narrow viewBox comes out taller than `h`. */
    void (*svg)(HeliDraw *d, float x, float y, float w, float h, const char *svg, HeliColor color);

    /* --- since version 2 --- */

    /* The key `measure` got for this element. */
    uint64_t (*element_key)(HeliElement *e);

    /* Text at another size (12 to 20) and weight (400 to 700); text() is 14 and 400.
     * The line is 1.3 times the size high. */
    void (*text_styled)(HeliDraw *d, float x, float y, const char *text, HeliColor color, float size, float weight);
    /* Its width in logical pixels. From measure or draw. */
    float (*text_width)(const char *text, float size, float weight);

    /* The plugin's own options by key. A wrong key gives 0 or "". The string
     * is valid until the option changes. */
    int (*option_int)(const char *key);
    const char *(*option_string)(const char *key);

    /* Call `f` once, `ms` from now. Skipped if the plugin is off by then.
     * 0 on success. Not from start(). */
    int (*set_timer)(uint32_t ms, void (*f)(void *user, const HeliApi *api), void *user);

    /* The server and channel last shown; 0 if none yet. */
    uint64_t (*current_guild)(void);
    uint64_t (*current_channel)(void);

    /* An element's size as laid out. From draw. */
    void (*element_size)(HeliElement *e, float *width, float *height);

    /* Milliseconds on a clock that only goes forward, for measuring time. */
    uint64_t (*now_ms)(void);

    /* The logged-in user's id, or 0 while it isn't known yet. */
    uint64_t (*current_user)(void);

    /* Change one of the plugin's own BOOL, INT or SELECT options, as if on its
     * page. Saved right away. Not from measure or draw. */
    void (*set_option_int)(const char *key, int value);

    /* The other user in a DM, by its channel id, which is what rows in the DM
     * list carry. 0 for groups, and until the row has been on screen. */
    uint64_t (*dm_user)(uint64_t channel);

    /* Hide a part of Discord's UI while the plugin is on; what's beside it
     * closes the gap. From start(). `where` is a raw selector or one of these:
     *
     *     "composer_gift"    the gift button by the message box
     *     "boost_row"        "Server Boosts" above the channel list
     *     "mute_menu"        the arrow next to mute
     *     "deafen_menu"      the arrow next to deafen
     *     "dm_nitro"         rows above the DM list
     *     "dm_shop"
     *     "dm_quests"
     *     "quest_bar"        the quest above the user panel
     *
     * `hidden` is optional: called before layout each time, with the key as for
     * `measure`; return 0 to leave it. 0 on success, -1 if this build doesn't
     * have that part. */
    int (*hide)(const char *where, int (*hidden)(void *user, const HeliApi *api, uint64_t key), void *user);

    /* Seconds since 1970 in UTC, and how many seconds local time is ahead of
     * that at a given moment. From any thread. */
    int64_t (*unix_time)(void);
    int64_t (*local_offset)(int64_t at);

    /* Open a link in the app for its scheme, such as "steam://...". 0 if there
     * is one, -1 if not. From any thread. */
    int (*open_url)(const char *url);

    /* Say something with the system's voices (SAPI, speech-dispatcher), after
     * what's still being said. `voice` is one of their names, "" for the
     * default. Volume 0 to 1; rate 1 is normal, 2 twice as fast. At most 400
     * bytes. 0 if it's queued, -1 also while the plugin is off. From any
     * thread. */
    int (*say)(const char *text, const char *voice, float volume, float rate);

    /* Add an item to a context menu. From start(); it shows while the plugin is
     * on. The strings must stay valid. 0 on success, -1 if this build doesn't
     * have that menu. */
    int (*add_menu_item)(const HeliMenuItem *item);
};

/* An author, as Equicord lists them (Devs in src/utils/constants.ts). */
typedef struct HeliAuthor {
    const char *name;
    uint64_t discord_id; /* 0 if unknown */
} HeliAuthor;

typedef struct HeliPlugin {
    uint32_t api_version; /* HELICORD_API_VERSION */
    const char *name;
    const char *description;
    /* Ends with an entry whose name is NULL. */
    const HeliAuthor *authors;
    /* Ends with NULL; may itself be NULL. Short words for search, such as
     * "Activity", like Equicord's tags. */
    const char *const *tags;
    /* Add elements here. Runs whether or not the plugin is on; what it adds
     * only shows while it is. 0 on success. */
    int (*start)(const HeliApi *api);

    /* --- since version 2; all optional --- */

    /* Ends with an entry whose key is NULL. */
    const HeliOption *options;
    /* Gateway events to get, by name; ends with NULL. */
    const char *const *events;
    void (*event)(const HeliApi *api, const HeliEvent *e);
    /* Nonzero: get events while the plugin is off too, so that it has what
     * it needs when it's turned on. For plugins that keep a small cache. */
    int events_when_off;
    /* The plugin was turned on (1) or off (0) on the Helicord page. */
    void (*toggled)(const HeliApi *api, int on);
    /* Nonzero: on until the user turns it off. Others start off. */
    int enabled_by_default;
    /* Change an event from `events` before Discord sees it, in place: the JSON
     * has to stay valid and keep its length. `event` still gets the original.
     * Runs on Discord's own threads, several at once, with Discord waiting: be
     * quick, share state only through atomics, and don't call the API. Neither
     * string is NUL-terminated. Only while the plugin is on. */
    void (*edit_event)(const char *name, size_t name_len, char *json, size_t json_len);
    /* You're typing in a channel. Return nonzero to keep Discord from telling
     * the others. Called for every change to the text. */
    int (*typing)(const HeliApi *api, uint64_t channel);
    /* Change a message you're sending, in place, before it's shown or sent.
     * Return its length after that, at most `room`; keep it valid UTF-8.
     * Discord turns down more than 2000 characters (4000 with Nitro). Not
     * called for edits. The same threads and limits as edit_event. */
    size_t (*edit_message)(char *text, size_t len, size_t room);
    /* The same for the message's flags, before edit_message and also for
     * messages without text: return them, changed or not. 1 << 2 is no embeds,
     * 1 << 12 is @silent. Others are ignored. */
    uint32_t (*edit_flags)(uint32_t flags);
    /* JavaScript for the pages of embedded players (YouTube, TikTok and others),
     * run in every frame before the page's own; NULL for none. Asked for when
     * the plugin or an option changes, and used for pages opened after that.
     * All plugins' scripts share about 900 bytes: check location.hostname, and
     * wrap it in a function. Must stay valid until asked again. */
    const char *(*embed_script)(const HeliApi *api);
    /* Called after start, when the plugin is turned on and when one of its
     * options changes: the place to keep what edit_event or edit_message need,
     * since they can't ask for options. */
    void (*options_changed)(const HeliApi *api);
    /* The text in a channel's message box changed. Not called when sending a
     * message empties it. Don't log it. */
    void (*composing)(const HeliApi *api, uint64_t channel, const char *text, size_t len);
    /* One of Discord's own sounds is about to play: "message1", "mute",
     * "user_join". Change `volume` (0 to 1, with Discord's output volume
     * already in it), or return 0 to not play it. `name` isn't NUL-terminated.
     * The same threads and limits as edit_event. */
    int (*sound)(const char *name, size_t len, float *volume);
    /* You clicked a link to a site that isn't Discord's. Return nonzero to
     * open it without the "Leaving Discord" dialog. `url` isn't
     * NUL-terminated. The same threads and limits as edit_event. */
    int (*trusts_link)(const char *url, size_t len);
    /* Discord is about to open a link in the browser. Return nonzero if you
     * opened it (api->open_url), and it won't. `url` isn't NUL-terminated. The
     * same threads as edit_event. */
    int (*opens_link)(const char *url, size_t len);
    /* Return nonzero to keep Discord from doing one of these:
     *
     *     "badge"          show on its taskbar and tray icons that there's
     *                      something unread. Asked when that changes
     *     "primary_paste"  paste what's selected with the middle mouse button,
     *                      on Linux
     *
     * The same threads and limits as edit_event. */
    int (*blocks)(const char *what);
    /* Change a command Discord sends to the gateway, in place, like
     * edit_message: {"op":3,"d":{...}}, such as your presence (op 3) or voice
     * state (op 4). Sent as it was if it's no longer valid JSON. The ones with
     * your token (IDENTIFY, RESUME) aren't shown. The same threads and limits as
     * edit_event. */
    size_t (*edit_command)(char *json, size_t len, size_t room);
} HeliPlugin;

#ifdef _WIN32
#define HELICORD_EXPORT __declspec(dllexport)
#else
#define HELICORD_EXPORT __attribute__((visibility("default")))
#endif

/* Defines a DLL plugin's entry point. Use it once:
 *
 *     HELICORD_PLUGIN { return &plugin; }
 */
#define HELICORD_PLUGIN HELICORD_EXPORT const HeliPlugin *helicord_plugin(void)

#ifdef __cplusplus
}
#endif

#endif
