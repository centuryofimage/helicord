/* What the window calls: install/capi.zig. Strings are UTF-8. */
#ifndef HELI_SETUP_H
#define HELI_SETUP_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    char discord[64]; /* version of the newest Phoenix, "" if there is none */
    int discord_supported;
    char installed[64]; /* "" if unknown */
    int is_installed;
    int damaged; /* installed files that are missing or changed */
    int displaced; /* Discord updated, and the new one starts without us */
    char available[64]; /* what this installer holds, "" for nothing */
    int compare; /* available against installed: -1 older, 0 same, 1 newer */
    int can_update; /* an update location is set */
} heli_state;

typedef enum { HELI_INSTALL, HELI_UNINSTALL, HELI_PURGE, HELI_CHECK, HELI_UPDATE, HELI_LAUNCH } heli_action;

/* Both return 0 on failure. `message` is what to tell the user, if anything. */
int heli_get_state(heli_state *out, char message[512]);
/* HELI_CHECK returns 2 when there is a newer version. */
int heli_run(heli_action action, char message[512]);

#ifdef __cplusplus
}
#endif

#endif
