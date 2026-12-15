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
 * Threads: start() runs while Discord is starting. Element callbacks run on
 * Discord's UI thread. Don't keep a WoyDraw past the draw callback.
 */
#ifndef WOYCORD_H
#define WOYCORD_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define WOYCORD_API_VERSION 1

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
} WoyThemeColor;

typedef struct WoyElementDesc {
    /* Size in logical pixels. */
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
} WoyElementDesc;

struct WoyApi {
    uint32_t version; /* WOYCORD_API_VERSION the core was built with */
    uint32_t size;    /* sizeof(WoyApi) on the core's side */

    /* A line in woycord.log, prefixed with the plugin's name. */
    void (*log)(const char *message);

    /* Add an element to a place in Discord's UI. `where` is a slot name:
     *
     *     "user_area"        the row with mute, deafen and settings
     *     "settings_footer"  under the version lines in settings
     *
     * Slots are mapped per Discord build, so prefer them. `where` can also be
     * a raw watcher selector for trying things out: a chain of `#id` and child
     * indices joined by '>', such as "#account-row > #el", as the inspector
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
     * set: 0 on success, -1 otherwise. Call it from a click callback. */
    int (*get_user_setting)(const char *name);
    int (*set_user_setting)(const char *name, int value);

    /* Redraw the window. Call it from a click callback when what your
     * elements show has changed. */
    void (*redraw)(void);

    /* A color of Discord's current theme. */
    WoyColor (*theme_color)(WoyThemeColor which);

    /* An SVG document (NUL-terminated text) in one color, scaled to fit the
     * box and centered in it. Only its shape counts, not its own colors, as
     * with Discord's icons: draw it twice for two colors. Rendered by
     * Discord's resvg and cached after the first draw. */
    void (*svg)(WoyDraw *d, float x, float y, float w, float h, const char *svg, WoyColor color);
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
    /* 0 on success. */
    int (*start)(const WoyApi *api);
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
