/*
 * Woycord plugin API.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * A plugin is a DLL in Woycord's plugins folder that exports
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

typedef struct WoyElementDesc {
    /* Size in logical pixels. */
    float width, height;
    /* Handed back to the callbacks. */
    void *user;
    /* Draw at (0, 0) to (width, height). */
    void (*draw)(void *user, const WoyApi *api, WoyElement *self, WoyDraw *d);
    /* A left click on the element (button pressed and released on it). */
    void (*click)(void *user, const WoyApi *api, WoyElement *self);
    /* Nonzero: put it first among the Div's children instead of last. */
    int prepend;
} WoyElementDesc;

struct WoyApi {
    uint32_t version; /* WOYCORD_API_VERSION the core was built with */
    uint32_t size;    /* sizeof(WoyApi) on the core's side */

    /* A line in woycord.log, prefixed with the plugin's name. */
    void (*log)(const char *message);

    /* Add an element to every Div matching `selector`, as its last child
     * (or first, with desc->prepend): a chain of `#id` and child indices joined by '>', such as
     * "#account-row > #el". The inspector (Ctrl+Shift+click in dev runs)
     * prints them. NULL if the selector doesn't parse or there's no room. */
    WoyElement *(*add_element)(const char *selector, const WoyElementDesc *desc);

    /* Whether the cursor is over the element, by GPUI's own hit test. */
    int (*hovered)(WoyElement *e);

    /* Drawing, in the element's coordinates. */
    void (*rect)(WoyDraw *d, float x, float y, float w, float h, WoyColor color, float radius);
    /* One line of Woycord's bitmap font (ProFont 12), top left at (x, y). */
    void (*text)(WoyDraw *d, float x, float y, const char *text, WoyColor color);

    /* Discord's bool user settings by name, e.g. "status.show_current_game".
     * get: 1 or 0, or -1 if unknown or not available yet.
     * set: 0 on success, -1 otherwise. Call it from a click callback. */
    int (*get_user_setting)(const char *name);
    int (*set_user_setting)(const char *name, int value);

    /* Redraw the window. Call it from a click callback when what your
     * elements show has changed. */
    void (*redraw)(void);
};

typedef struct WoyPlugin {
    uint32_t api_version; /* WOYCORD_API_VERSION */
    const char *name;
    const char *description;
    const char *authors;
    /* 0 on success. */
    int (*start)(const WoyApi *api);
} WoyPlugin;

#ifdef _WIN32
#define WOYCORD_EXPORT __declspec(dllexport)
#else
#define WOYCORD_EXPORT __attribute__((visibility("default")))
#endif

/* Defines the plugin's entry point: `woycord_plugin` in a plugin DLL, or
 * `woycord_plugin_<id>` when the plugin is built into the core (the core's
 * build defines WOYCORD_BUNDLED). Use it once:
 *
 *     WOYCORD_PLUGIN(gameActivityToggle) { return &plugin; }
 */
#ifdef WOYCORD_BUNDLED
#define WOYCORD_PLUGIN(id) const WoyPlugin *woycord_plugin_##id(void)
#else
#define WOYCORD_PLUGIN(id) WOYCORD_EXPORT const WoyPlugin *woycord_plugin(void)
#endif

#ifdef __cplusplus
}
#endif

#endif
