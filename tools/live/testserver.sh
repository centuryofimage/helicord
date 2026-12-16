#!/bin/sh
# Send input to Discord, but only in the test server. Every step checks that
# Discord is focused and that the open server is TEST_SERVER from .env, and
# stops otherwise, so nothing is typed or opened anywhere else.
#     testserver.sh where               log the open server and channel
#     testserver.sh go                  open the first server (Ctrl+2; Ctrl+1 is DMs) and check it
#     testserver.sh type TEXT           letters, digits, spaces and what links need, a key at a
#                                       time, as on a US keyboard
#     testserver.sh key KEY             e.g. enter
#     testserver.sh click X,Y           screen coordinates
#     testserver.sh move X,Y
#     testserver.sh wheel X,Y DY
cd "$(dirname "$0")/../.." || exit 1
known=$(sed -n 's/^TEST_SERVER=//p' .env 2>/dev/null)
die() { echo "testserver: $*" >&2; exit 1; }
focused() { agent-desktop list-windows --app Discord 2>/dev/null | grep -q '"is_focused": *true'; }
# The core remembers the last server while DMs are open, so a server's channel
# list has to be on screen too.
where() {
  tools/live/inspect.sh @where channel-list-box | awk '
    /^server [0-9]+ channel [0-9]+/ { s = $2; c = $4 }
    /^no #channel-list-box/ { s = 0 }
    END { print s + 0 == 0 ? "0 0" : s " " c }'
}
check() {
  [ -n "$known" ] || die "no TEST_SERVER in .env"
  focused || die "Discord isn't focused"
  set -- $(where)
  # Right after a reload the core hasn't seen the list yet.
  [ "$1" = 0 ] && set -- $(where)
  [ "$1" = "$known" ] || die "the test server isn't open"
}
desktop() { agent-desktop --headed "$@" >/dev/null 2>&1 || die "input failed"; }
cmd=$1; shift
case $cmd in
  where) where ;;
  go)
    focused || { desktop focus-window --app Discord; sleep 1; }
    focused || die "Discord isn't focused"
    desktop press ctrl+2 --app Discord
    sleep 2
    [ -n "$known" ] && check
    where ;;
  type)
    check
    printf '%s' "$1" | fold -w1 | while IFS= read -r c || [ -n "$c" ]; do
      focused || die "Discord isn't focused"
      # "//" because Git Bash turns a lone "/" into a Windows path.
      case $c in
        " ") c=space ;; "/") c=// ;; "?") c=shift+/ ;; ":") c="shift+;" ;;
        "&") c=shift+7 ;; "_") c=shift+- ;; "@") c=shift+2 ;; "#") c=shift+3 ;;
        "<") c="shift+," ;; ">") c=shift+. ;;
      esac
      desktop press "$c" --app Discord
    done ;;
  key) check; desktop press "$1" --app Discord ;;
  click) check; desktop mouse-click --xy "$1" ;;
  move) check; desktop mouse-move --xy "$1" ;;
  wheel) check; desktop mouse-wheel --x "${1%,*}" --y "${1#*,}" --dy "$2" ;;
  *) die "unknown command $cmd" ;;
esac
