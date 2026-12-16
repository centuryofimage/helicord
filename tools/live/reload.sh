#!/bin/sh
# Build, and swap the core in the running Discord for the new one without
# restarting it (core/reload.zig). Needs a Discord started with dev-run.sh.
# Prefer this over dev-run.sh: every restart is another gateway login.
cd "$(dirname "$0")/../.." || exit 1
zig build || exit 1
home="$APPDATA/woycord"
# Copies no Discord has loaded any more; the loaded ones can't be deleted.
rm -f "$home"/woycord-reload-*.dll 2>/dev/null
name="woycord-reload-$(date +%s).dll"
cp zig-out/bin/woycord.dll "$home/$name" || exit 1
before=$(wc -l < local/dumps/dev-run.log)
printf '%s' "$name" > "$home/reload.txt"
sleep "${1:-3}"
tail -n "+$((before + 1))" local/dumps/dev-run.log | tr -d '\r' | grep -a '^woycord\|panicked'
