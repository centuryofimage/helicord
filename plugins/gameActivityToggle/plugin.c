/*
 * GameActivityToggle: a button next to mute and deafen that turns game
 * activity sharing ("Share my activity") on and off.
 *
 * Ported from Equicord: src/plugins/gameActivityToggle
 * (https://github.com/Equicord/Equicord, commit 09159f4389993358e59238000783df574d0d1f45),
 * which comes from Vencord.
 *
 * Copyright (c) 2023 Vendicated and contributors
 * Original authors: Nuckyz, RuukuLada
 * Woycord port: the Woycord contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * Not ported yet: the right-click Spotify menu, the tooltip, the old-icon
 * option and the Equicord Toolbox location.
 */

#include "woycord.h"

/* The user panel's button row (mic, headphones, settings), found with the
 * inspector. */
#define BUTTON_ROW "#account-row > #el"
#define SETTING "status.show_current_game"

#define SIZE 32.0f

static const WoyColor icon_color = 0xb5bac1ff;
static const WoyColor icon_hover = 0xdbdee1ff;
static const WoyColor danger = 0xf23f43ff;
static const WoyColor hover_bg = 0xffffff14;

/* A game controller, 20 x 12. */
static const char *const controller[] = {
    "....############....",
    "..################..",
    ".##################.",
    ".####.#############.",
    ".####.########.####.",
    ".##.....###########.",
    ".####.##########.##.",
    ".####.#############.",
    ".##################.",
    ".######......######.",
    ".#####........#####.",
    "..###..........###..",
};
#define ICON_W 20
#define ICON_H 12

static void draw(void *user, const WoyApi *api, WoyElement *self, WoyDraw *d) {
    (void)user;
    int sharing = api->get_user_setting(SETTING);
    int hover = api->hovered(self);
    if (hover) api->rect(d, 0, 0, SIZE, SIZE, hover_bg, 8);

    WoyColor c = sharing == 0 ? danger : hover ? icon_hover : icon_color;
    float ox = (SIZE - ICON_W) / 2, oy = (SIZE - ICON_H) / 2;
    for (int y = 0; y < ICON_H; y++) {
        /* Runs of '#' become one rect each. */
        for (int x = 0; x < ICON_W;) {
            if (controller[y][x] != '#') { x++; continue; }
            int start = x;
            while (x < ICON_W && controller[y][x] == '#') x++;
            api->rect(d, ox + start, oy + y, (float)(x - start), 1, c, 0);
        }
    }
    if (sharing == 0) {
        /* A slash from top right to bottom left. */
        for (int i = 0; i < 11; i++) api->rect(d, 25 - 2 * i, 5 + 2 * i, 2, 2, danger, 0);
    }
}

static void click(void *user, const WoyApi *api, WoyElement *self) {
    (void)user;
    (void)self;
    int sharing = api->get_user_setting(SETTING);
    if (sharing < 0) {
        api->log("activity sharing setting not available yet");
        return;
    }
    if (api->set_user_setting(SETTING, !sharing) != 0) {
        api->log("could not change activity sharing");
        return;
    }
    api->log(sharing ? "activity sharing off" : "activity sharing on");
    api->redraw();
}

static int start(const WoyApi *api) {
    WoyElementDesc button = {
        .width = SIZE,
        .height = SIZE,
        .draw = draw,
        .click = click,
        .prepend = 1,
    };
    return api->add_element(BUTTON_ROW, &button) ? 0 : 1;
}

static const WoyPlugin plugin = {
    .api_version = WOYCORD_API_VERSION,
    .name = "GameActivityToggle",
    .description = "A button next to mute and deafen that toggles sharing your game activity.",
    .authors = "Nuckyz, RuukuLada (Vencord); ported to Woycord",
    .start = start,
};

WOYCORD_PLUGIN(gameActivityToggle) { return &plugin; }
