#!/bin/sh
# Build, install and start Discord with the core in dev mode, logging to
# local/dumps/dev-run.log. Quits the Phoenix client first, so ask before running it
# if someone might be in a call.
cd "$(dirname "$0")/../.." || exit 1
mkdir -p local/dumps
zig build || exit 1
pwsh -NoProfile -Command 'Get-Process Discord -ErrorAction Ignore | Where-Object Path -like "*\Discord\phoenix-*" | Stop-Process -Force' </dev/null
sleep 3
# A named home, so it leaves the Start menu alone.
WOYCORD_HOME="$APPDATA\\woycord" zig-out/bin/woycord-install.exe install >/dev/null || exit 1
WOYCORD_DEV=1 exec "$APPDATA/woycord/woycord-launcher.exe" > local/dumps/dev-run.log 2>&1
