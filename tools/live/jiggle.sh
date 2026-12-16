#!/bin/sh
# Make Discord repaint for live scripts: raise its window, scroll, and switch
# servers with Ctrl+1 / Ctrl+2. Headed input, so it moves the real mouse and
# keyboard. Doesn't read the window's contents.
#     tools/live/jiggle.sh [rounds]
# Stops as soon as Discord isn't the focused window, so input never lands in
# another app (it once kept going into VS Code after Discord exited).
cd "$(dirname "$0")/../.." || exit 1
. tools/live/lib.sh
rounds=${1:-6}
check() { focused || { echo "jiggle: Discord isn't focused, stopping" >&2; exit 1; }; }

agent-desktop --headed focus-window --app "$(discord_app)" >/dev/null 2>&1
i=0
while [ "$i" -lt "$rounds" ]; do
  check
  agent-desktop --headed mouse-wheel --x 1600 --y 900 --dy -3 >/dev/null 2>&1
  agent-desktop --headed mouse-wheel --x 1600 --y 900 --dy 3 >/dev/null 2>&1
  check
  agent-desktop --headed press ctrl+1 --app "$(discord_app)" >/dev/null 2>&1
  agent-desktop --headed press ctrl+2 --app "$(discord_app)" >/dev/null 2>&1
  i=$((i + 1))
done
