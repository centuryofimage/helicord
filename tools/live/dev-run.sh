#!/bin/sh
# Build, install and start Discord with the core in dev mode, logging to
# local/dumps/dev-run.log. Quits the Phoenix client first, so ask before running it
# if someone might be in a call.
cd "$(dirname "$0")/../.." || exit 1
mkdir -p local/dumps
zig build || exit 1
pwsh -NoProfile -Command 'Get-Process Discord, Discord.original -ErrorAction Ignore | Where-Object Path -like "*\Discord\phoenix-*" | Stop-Process -Force' </dev/null
sleep 3
# A named home, so it leaves the Start menu alone.
HELICORD_HOME="$APPDATA\\helicord" zig-out/bin/helicord-install.exe install >/dev/null || exit 1
HELICORD_DEV=1 exec "$APPDATA/helicord/helicord-launcher.exe" > local/dumps/dev-run.log 2>&1
