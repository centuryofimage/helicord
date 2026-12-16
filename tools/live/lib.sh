# Shared by the shell scripts here; source it from the repo root.
log=local/dumps/dev-run.log

# mark_log, do something, then log_since_mark prints what Discord logged meanwhile.
mark_log() { mark=$(wc -l < "$log"); }
log_since_mark() { tail -n "+$((mark + 1))" "$log" | tr -d '\r'; }

# What agent-desktop calls Discord: the client has another name once Helicord is installed.
discord_app() { tasklist //FI "IMAGENAME eq Discord.original.exe" //NH 2>/dev/null | grep -q original && echo Discord.original || echo Discord; }
focused() { agent-desktop list-windows --app "$(discord_app)" 2>/dev/null | grep -q '"is_focused": *true'; }
