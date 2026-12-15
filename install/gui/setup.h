/* What the window calls: install/capi.zig. Strings are UTF-8. */
#ifndef WOY_SETUP_H
#define WOY_SETUP_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char discord[64]; /* version of the newest Phoenix, "" if there is none */
    int discord_supported;
    char installed[64]; /* "" if unknown */
    int is_installed;
    int damaged; /* installed files that are missing or changed */
    char available[64]; /* what this installer holds, "" for nothing */
    int compare; /* available against installed: -1 older, 0 same, 1 newer */
    int can_update; /* an update location is set */
} woy_state;

typedef enum { WOY_INSTALL, WOY_UNINSTALL, WOY_PURGE, WOY_CHECK, WOY_UPDATE, WOY_LAUNCH } woy_action;

/* Both return 0 on failure. `message` is what to tell the user, if anything. */
int woy_get_state(woy_state *out, char message[512]);
/* WOY_CHECK returns 2 when there is a newer version. */
int woy_run(woy_action action, char message[512]);

#ifdef __cplusplus
}
#endif

#endif
