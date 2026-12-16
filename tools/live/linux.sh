#!/bin/sh
# dev-run.sh and reload.sh for Discord on another machine that runs Linux, over ssh
# (LINUX_HOST in .env). It needs Discord in ~/discord/<version>, and keeps ours in ~/helicord.
#     tools/live/linux.sh start              build, copy and (re)start Discord: a gateway login
#     tools/live/linux.sh reload [seconds]   swap the core in the running one, and print its log
#     tools/live/linux.sh log [lines]        the end of Discord's output and ours
#     tools/live/linux.sh release            make the Linux release of HEAD there, into local/dist
#     tools/live/linux.sh inspect ID...      like inspect.sh; also @x,y: what's at that point of the window
#     tools/live/linux.sh input ARGS...      xdotool, while Discord is in front
#     tools/live/linux.sh shot OUT.png       Discord's window without the server list; test account only
cd "$(dirname "$0")/../.." || exit 1
host=$(sed -n 's/^LINUX_HOST=//p' .env | tr -d '\r')
[ -n "$host" ] || { echo "LINUX_HOST isn't set in .env" >&2; exit 1; }
out=local/dumps/linux-out

build() {
    zig build core launcher -Dtarget=x86_64-linux-musl --prefix "$out" || exit 1
}

case "$1" in
start)
    build
    ssh "$host" 'pkill -x discord-phoenix; while pgrep -x discord-phoenix >/dev/null; do sleep 0.2; done
        mkdir -p ~/helicord/builds; rm -f ~/helicord/helicord-reload-*.so ~/helicord/reload.txt' || exit 1
    scp -q "$out/lib/libhelicord.so" "$out/bin/helicord-launcher" "$host:helicord/" || exit 1
    scp -q builds/linux-x64/*.toml "$host:helicord/builds/" || exit 1
    # The desktop's own session, which ssh isn't part of.
    ssh "$host" 'cd ~/helicord; chmod +x helicord-launcher
        export DISPLAY=:0 XDG_RUNTIME_DIR=/run/user/$(id -u)
        export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
        export HELICORD_DEV=1 HELICORD_DISCORD=$(ls -d ~/discord/*/ | sort -V | tail -1)
        setsid ./helicord-launcher >discord.log 2>&1 </dev/null &
        sleep 8; grep -a "^helicord\|panic\|^launcher" discord.log'
    ;;
reload)
    build
    name="helicord-reload-$(date +%s).so"
    scp -q "$out/lib/libhelicord.so" "$host:helicord/$name" || exit 1
    ssh "$host" "cd ~/helicord; n=\$(wc -l <discord.log); printf %s $name >reload.txt
        sleep ${2:-3}; tail -n +\$((n + 1)) discord.log | grep -a '^helicord\|panic\|^launcher'"
    ;;
log)
    ssh "$host" "cd ~/helicord; grep -a '^helicord\|panic\|^launcher' discord.log | tail -${2:-20}"
    ;;
release)
    # Built there: the installer window needs GTK's headers (docs/release.md, "On Linux").
    git bundle create -q - HEAD | ssh "$host" 'cat >/tmp/helicord.bundle; mkdir -p ~/helicord-src; cd ~/helicord-src || exit 1
        [ -d .git ] || git init -q; git fetch -q /tmp/helicord.bundle HEAD; rm /tmp/helicord.bundle
        git checkout -qf --detach FETCH_HEAD && git clean -fdq
        PATH=~/.local/bin:$PATH python3 tools/release/release.py' || exit 1
    mkdir -p local/dist
    ssh "$host" 'cd ~/helicord-src/local/dist && tar cf - helicord-*linux-x64*' | tar xf - -C local/dist
    ;;
shot)
    # Cut while capturing: the server list (72 wide) must not end up in a file.
    ssh "$host" 'export DISPLAY=:0; eval "$(xdotool getactivewindow getwindowgeometry --shell)"
        [ "$(xdotool getactivewindow getwindowpid)" = "$(pgrep -x discord-phoenix | head -1)" ] || { echo "Discord is not in front" >&2; exit 1; }
        scrot -o -a $((X + 76)),$Y,$((WIDTH - 76)),$HEIGHT /tmp/helicord-shot.png && cat /tmp/helicord-shot.png; rm -f /tmp/helicord-shot.png' >"$2"
    ;;
inspect)
    shift
    printf '%s\n' "$@" | ssh "$host" 'cd ~/helicord; n=$(wc -l <discord.log); cat >inspect.new && mv inspect.new inspect.txt
        sleep 1.5; tail -n +$((n + 1)) discord.log | grep -a "inspect:" | sed "s/^helicord [0-9:.]* inspect: //"'
    ;;
input)
    shift
    ssh "$host" "export DISPLAY=:0
        [ \"\$(xdotool getactivewindow getwindowpid)\" = \"\$(pgrep -x discord-phoenix | head -1)\" ] || { echo 'Discord is not in front' >&2; exit 1; }
        xdotool $*"
    ;;
*)
    sed -n '2,11s/^# \{0,1\}//p' "$0"
    exit 1
    ;;
esac
