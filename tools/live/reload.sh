#!/bin/sh
# Build, and swap the core in the running Discord for the new one without
# restarting it (core/reload.zig). Needs a Discord started with dev-run.sh.
# Prefer this over dev-run.sh: every restart is another gateway login.
#     tools/live/reload.sh [seconds to wait for log lines, default 3]
cd "$(dirname "$0")/../.." || exit 1
. tools/live/lib.sh
zig build || exit 1
home="$APPDATA/helicord"
# Copies no Discord has loaded any more; the loaded ones can't be deleted.
rm -f "$home"/helicord-reload-*.dll 2>/dev/null
name="helicord-reload-$(date +%s).dll"
cp zig-out/bin/helicord.dll "$home/$name" || exit 1
mark_log
printf '%s' "$name" > "$home/reload.txt"
sleep "${1:-3}"
log_since_mark | grep -a '^helicord\|panic'
