#!/bin/sh
# Print the Div tree under elements in a running dev run, with bounds. Ids and
# positions only, never text.
#     tools/live/inspect.sh member '^home' 'ch-wrap*'
# `id` is the first element with that id, `^id` its parent, `id*` the first 8
# whose id starts that way. core/ui/inspect.zig answers into the log.
cd "$(dirname "$0")/../.." || exit 1
. tools/live/lib.sh
mark_log
printf '%s\n' "$@" > "$APPDATA/helicord/inspect.txt"
sleep 2
log_since_mark | grep -a 'inspect:' | sed 's/^helicord [0-9:.]* inspect: //'
