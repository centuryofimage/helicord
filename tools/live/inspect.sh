#!/bin/sh
# Log the Div tree under the first element with each id, with bounds, from a
# dev run (core/ui/inspect.zig). Ids and positions only, never text.
#     tools/live/inspect.sh member sidebar-channel
cd "$(dirname "$0")/../.." || exit 1
before=$(wc -l < local/dumps/dev-run.log)
printf '%s\n' "$@" > "$APPDATA/woycord/inspect.txt"
sleep 2
tail -n "+$((before + 1))" local/dumps/dev-run.log | grep -a 'inspect:' | sed 's/^woycord [0-9:.]* inspect: //'
