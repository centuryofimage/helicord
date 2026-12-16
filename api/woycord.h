/*
 * Woycord plugin API.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Woycord's own plugins are Zig (plugins/<id>/plugin.zig, through the binding
 * in api/woycord.zig) and are built into the core. A plugin can also be a DLL
 * in any language in Woycord's plugins folder that exports
 *
 *     const WoyPlugin *woycord_plugin(void);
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
 * nothing and log that, except log, now_ms and theme_color.
 * Don't keep a WoyDraw or a WoyEvent past the callback that got it.
 */
#ifndef WOYCORD_H
#define WOYCORD_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define WOYCORD_API_VERSION 2

typedef struct WoyApi WoyApi;
/* Drawing in progress; only valid inside a draw callback. */
typedef struct WoyDraw WoyDraw;
/* One element a plugin added. */
typedef struct WoyElement WoyElement;

/* Colors are 0xRRGGBBAA. */
typedef uint32_t WoyColor;

/* Colors from Discord's theme, by role, for api->theme_color. */
typedef enum WoyThemeColor {
    WOY_COLOR_ICON,       /* an icon button at rest */
    WOY_COLOR_ICON_HOVER, /* ... under the cursor */
    WOY_COLOR_DANGER,     /* red: off, muted, destructive */
    WOY_COLOR_HOVER_BG,   /* the background of a hovered button */
    WOY_COLOR_TEXT,       /* names, headings */
    WOY_COLOR_TEXT_MUTED, /* secondary text */
    WOY_COLOR_ONLINE,     /* status colors */
    WOY_COLOR_IDLE,
    WOY_COLOR_DND,
    WOY_COLOR_OFFLINE,
} WoyThemeColor;

/* A tooltip, filled in by an element's `tooltip` callback. */
typedef struct WoyTooltip {
    /* In: where the cursor is, from the element's top left. */
    float x, y;
    /* In: the whole element. Change them to point at a part of it. */
    float about_x, about_y, about_w, about_h;
    /* Out: NUL-terminated UTF-8; \n starts a new line. */
    char text[512];
} WoyTooltip;

typedef struct WoyElementDesc {
    /* Size in logical pixels, unless `measure` is set. A negative width is as
     * wide as the place allows; element_size tells draw what that came to. */
    float width, height;
    /* Handed back to the callbacks. */
    void *user;
    /* Draw at (0, 0) to (width, height). */
    void (*draw)(void *user, const WoyApi *api, WoyElement *self, WoyDraw *d);
    /* A left click on the element (button pressed and released on it). */
    void (*click)(void *user, const WoyApi *api, WoyElement *self);
    /* For a raw selector: nonzero puts it first among the Div's children
     * instead of last. A slot decides this itself. */
    int prepend;
    /* Optional. Called before layout for each place the slot matches. `key` says
     * which one: the user, channel or guild id Discord gave the row (0 if it
     * has none). Set the size and return nonzero, or return 0 to add nothing
     * there. Slots whose place repeats, such as "member_name", need this. */
    int (*measure)(void *user, const WoyApi *api, uint64_t key, float *width, float *height);
    /* Nonzero: covers the Div it's added to and takes no space, so the size is
     * ignored. element_size gives the real one. Doesn't block clicks. */
    int overlay;
    /* Optional. What to show over the element while the cursor is on it.
     * Return 0 for nothing. Called often: on mouse moves and while drawing. */
    int (*tooltip)(void *user, const WoyApi *api, WoyElement *self, WoyTooltip *tip);
} WoyElementDesc;

/* A gateway event: https://docs.discord.com/developers/events/gateway-events,
 * plus the ones only Discord's own clients get. */
typedef struct WoyEvent {
    const char *name; /* "MESSAGE_CREATE" */
    const char *json; /* the payload (`d`), NUL-terminated */
    size_t json_len;
    uint64_t sequence;
} WoyEvent;

typedef enum WoyOptionKind {
    WOY_OPTION_BOOL,
    WOY_OPTION_INT,    /* between min and max */
    WOY_OPTION_SELECT, /* an index into `choices` */
    WOY_OPTION_STRING,
} WoyOptionKind;

/* A setting of the plugin, shown on its page and saved by the core. */
typedef struct WoyOption {
    const char *key; /* in settings.json and for option_*; NULL ends the list */
    const char *description;
    WoyOptionKind kind;
    int default_value; /* BOOL, INT, SELECT */
    const char *default_string;
    int min, max;
    const char *const *choices; /* SELECT; ends with NULL */
} WoyOption;

struct WoyApi {
    uint32_t version; /* WOYCORD_API_VERSION the core was built with */
    uint32_t size;    /* sizeof(WoyApi) on the core's side */

    /* A line in woycord.log, prefixed with the plugin's name. */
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
    WoyElement *(*add_element)(const char *where, const WoyElementDesc *desc);

    /* Whether the cursor is over the element, by GPUI's own hit test. */
    int (*hovered)(WoyElement *e);

    /* Drawing, in the element's coordinates. */
    void (*rect)(WoyDraw *d, float x, float y, float w, float h, WoyColor color, float radius);
    /* One line in Discord's font (gg sans, 14 px, an 18 px line), top left
     * at (x, y). */
    void (*text)(WoyDraw *d, float x, float y, const char *text, WoyColor color);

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
    WoyColor (*theme_color)(WoyThemeColor which);

    /* An SVG document (NUL-terminated text) in one color, as wide as the box
     * and centered in it. Only its shape counts, not its own colors, as
     * with Discord's icons: draw it twice for two colors. Rendered by
     * Discord's resvg and cached after the first draw. The height
     * isn't fitted: a tall, narrow viewBox comes out taller than `h`. */
    void (*svg)(WoyDraw *d, float x, float y, float w, float h, const char *svg, WoyColor color);

    /* --- since version 2 --- */

    /* The key `measure` got for this element. */
    uint64_t (*element_key)(WoyElement *e);

    /* Text at another size (12 to 20) and weight (400 to 700); text() is 14 and 400.
     * The line is 1.3 times the size high. */
    void (*text_styled)(WoyDraw *d, float x, float y, const char *text, WoyColor color, float size, float weight);
    /* Its width in logical pixels. From measure or draw. */
    float (*text_width)(const char *text, float size, float weight);

    /* The plugin's own options by key. A wrong key gives 0 or "". The string
     * is valid until the option changes. */
    int (*option_int)(const char *key);
    const char *(*option_string)(const char *key);

    /* Call `f` once, `ms` from now. Skipped if the plugin is off by then.
     * 0 on success. Not from start(). */
    int (*set_timer)(uint32_t ms, void (*f)(void *user, const WoyApi *api), void *user);

    /* The server and channel last shown; 0 if none yet. */
    uint64_t (*current_guild)(void);
    uint64_t (*current_channel)(void);

    /* An element's size as laid out. From draw. */
    void (*element_size)(WoyElement *e, float *width, float *height);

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
};

/* An author, as Equicord lists them (Devs in src/utils/constants.ts). */
typedef struct WoyAuthor {
    const char *name;
    uint64_t discord_id; /* 0 if unknown */
} WoyAuthor;

typedef struct WoyPlugin {
    uint32_t api_version; /* WOYCORD_API_VERSION */
    const char *name;
    const char *description;
    /* Ends with an entry whose name is NULL. */
    const WoyAuthor *authors;
    /* Ends with NULL; may itself be NULL. Short words for search, such as
     * "Activity", like Equicord's tags. */
    const char *const *tags;
    /* Add elements here. Runs whether or not the plugin is on; what it adds
     * only shows while it is. 0 on success. */
    int (*start)(const WoyApi *api);

    /* --- since version 2; all optional --- */

    /* Ends with an entry whose key is NULL. */
    const WoyOption *options;
    /* Gateway events to get, by name; ends with NULL. */
    const char *const *events;
    void (*event)(const WoyApi *api, const WoyEvent *e);
    /* Nonzero: get events while the plugin is off too, so that it has what
     * it needs when it's turned on. For plugins that keep a small cache. */
    int events_when_off;
    /* The plugin was turned on (1) or off (0) on the Woycord page. */
    void (*toggled)(const WoyApi *api, int on);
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
    int (*typing)(const WoyApi *api, uint64_t channel);
    /* Change a message you're sending, in place, before it's shown or sent.
     * Return its length after that, at most `len`; keep it valid UTF-8. Not
     * called for edits. The same threads and limits as edit_event. */
    size_t (*edit_message)(char *text, size_t len);
} WoyPlugin;

#ifdef _WIN32
#define WOYCORD_EXPORT __declspec(dllexport)
#else
#define WOYCORD_EXPORT __attribute__((visibility("default")))
#endif

/* Defines a DLL plugin's entry point. Use it once:
 *
 *     WOYCORD_PLUGIN { return &plugin; }
 */
#define WOYCORD_PLUGIN WOYCORD_EXPORT const WoyPlugin *woycord_plugin(void)

#ifdef __cplusplus
}
#endif

#endif
