# Shared by the shell scripts here; source it from the repo root.
log=local/dumps/dev-run.log

# mark_log, do something, then log_since_mark prints what Discord logged meanwhile.
mark_log() { mark=$(wc -l < "$log"); }
log_since_mark() { tail -n "+$((mark + 1))" "$log" | tr -d '\r'; }

focused() { agent-desktop list-windows --app Discord 2>/dev/null | grep -q '"is_focused": *true'; }
