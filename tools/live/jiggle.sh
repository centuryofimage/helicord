#!/bin/sh
# Make Discord repaint for live scripts: raise its window, scroll, and switch
# servers with Ctrl+1 / Ctrl+2. Headed input, so it moves the real mouse and
# keyboard. Doesn't read the window's contents.
#     tools/live/jiggle.sh [rounds]
# Stops as soon as Discord isn't the focused window, so input never lands in
# another app (it once kept going into VS Code after Discord exited).
rounds=${1:-6}

focused() {
  agent-desktop list-windows --app Discord 2>/dev/null | grep -q '"is_focused":true'
}

agent-desktop --headed focus-window --app Discord >/dev/null 2>&1
i=0
while [ "$i" -lt "$rounds" ]; do
  focused || { echo "jiggle: Discord isn't focused, stopping" >&2; exit 1; }
  agent-desktop --headed mouse-wheel --x 1600 --y 900 --dy -3 >/dev/null 2>&1
  agent-desktop --headed mouse-wheel --x 1600 --y 900 --dy 3 >/dev/null 2>&1
  focused || { echo "jiggle: Discord isn't focused, stopping" >&2; exit 1; }
  agent-desktop --headed press ctrl+1 --app Discord >/dev/null 2>&1
  agent-desktop --headed press ctrl+2 --app Discord >/dev/null 2>&1
  i=$((i + 1))
done
