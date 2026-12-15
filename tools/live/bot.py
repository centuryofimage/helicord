"""Be a second person in the test server: post, edit, delete, type.

    python tools/live/bot.py channels
    python tools/live/bot.py send CHANNEL TEXT [REPLY_TO]   prints the message id
    python tools/live/bot.py edit CHANNEL MESSAGE TEXT
    python tools/live/bot.py delete CHANNEL MESSAGE...      two or more: one bulk deletion
    python tools/live/bot.py typing CHANNEL                 lasts about 10 s
    python tools/live/bot.py whoami

CHANNEL is a name or an id. Uses the bot token in .env (BOT_TOKEN) and refuses
any channel outside the server in dumps/test-server.txt.
"""

import json
import pathlib
import sys
import urllib.error
import urllib.request

root = pathlib.Path(__file__).resolve().parents[2]


def token():
    for line in (root / ".env").read_text(encoding="utf-8").splitlines():
        key, _, value = line.partition("=")
        if key.strip() == "BOT_TOKEN":
            return value.strip().strip("\"'")
    sys.exit("no BOT_TOKEN in .env")


def call(method, path, body=None):
    request = urllib.request.Request(
        "https://discord.com/api/v10" + path,
        method=method,
        data=None if body is None else json.dumps(body).encode(),
        headers={
            "Authorization": "Bot " + token(),
            "Content-Type": "application/json",
            # Discord turns away urllib's own agent and asks for this form.
            "User-Agent": "DiscordBot (https://example.com, 1)",
        },
    )
    if body is None and method == "POST":
        request.data = b""
    try:
        with urllib.request.urlopen(request, timeout=20) as r:
            data = r.read()
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {e.code}: {e.read().decode(errors='replace')[:300]}")
    return json.loads(data) if data else None


def channels():
    guild = (root / "dumps/test-server.txt").read_text().strip()
    return call("GET", f"/guilds/{guild}/channels")


def channel(name):
    for c in channels():
        if name in (c["id"], c["name"]) and c["type"] == 0:
            return "/channels/" + c["id"]
    sys.exit(f"no text channel {name} in the test server")


def main(command, *args):
    if command == "channels":
        for c in channels():
            print(c["id"], c["type"], c["name"])
    elif command == "whoami":
        me = call("GET", "/users/@me")
        print(me["id"], me["username"])
    elif command == "send":
        body = {"content": args[1], "allowed_mentions": {"parse": []}}
        if len(args) > 2:
            body["message_reference"] = {"message_id": args[2]}
        print(call("POST", channel(args[0]) + "/messages", body)["id"])
    elif command == "edit":
        call("PATCH", f"{channel(args[0])}/messages/{args[1]}", {"content": args[2]})
    elif command == "delete" and len(args) == 2:
        call("DELETE", f"{channel(args[0])}/messages/{args[1]}")
    elif command == "delete":
        call("POST", channel(args[0]) + "/messages/bulk-delete", {"messages": args[1:]})
    elif command == "typing":
        call("POST", channel(args[0]) + "/typing")
    else:
        sys.exit(__doc__)


if len(sys.argv) < 2:
    sys.exit(__doc__)
main(*sys.argv[1:])
