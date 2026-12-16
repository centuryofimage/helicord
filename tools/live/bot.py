"""Be a second person in the test server: post, edit, delete, type.

    python tools/live/bot.py channels
    python tools/live/bot.py send CHANNEL TEXT [REPLY_TO]   prints the message id
    python tools/live/bot.py edit CHANNEL MESSAGE TEXT
    python tools/live/bot.py delete CHANNEL MESSAGE...      two or more: one bulk deletion
    python tools/live/bot.py read CHANNEL COUNT             the last ones: id, author, flags, text
    python tools/live/bot.py typing CHANNEL                 lasts about 10 s
    python tools/live/bot.py whoami

CHANNEL is a name or an id. Uses BOT_TOKEN from .env and refuses
any channel outside TEST_SERVER (.env).
"""

import json
import sys
import urllib.error
import urllib.request

from env import env


def call(method, path, body=None):
    if body is not None:
        data = json.dumps(body).encode()
    else:
        # Without data urllib sends a POST with no Content-Length.
        data = b"" if method == "POST" else None
    request = urllib.request.Request(
        "https://discord.com/api/v10" + path,
        method=method,
        data=data,
        headers={
            "Authorization": "Bot " + env("BOT_TOKEN"),
            "Content-Type": "application/json",
            # Discord turns away urllib's own agent and asks for this form.
            "User-Agent": "DiscordBot (https://example.com, 1)",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=20) as r:
            answer = r.read()
    except urllib.error.HTTPError as e:
        sys.exit(f"{method} {e.code}: {e.read().decode(errors='replace')[:300]}")
    return json.loads(answer) if answer else None


def channels():
    return call("GET", f"/guilds/{env('TEST_SERVER')}/channels")


def channel(name):
    for c in channels():
        if name in (c["id"], c["name"]) and c["type"] == 0:
            return "/channels/" + c["id"]
    sys.exit(f"no text channel {name} in the test server")


def main(args):
    match args:
        case ["channels"]:
            for c in channels():
                print(c["id"], c["type"], c["name"])
        case ["whoami"]:
            me = call("GET", "/users/@me")
            print(me["id"], me["username"])
        case ["send", where, text, *reply_to]:
            body = {"content": text, "allowed_mentions": {"parse": []}}
            if reply_to:
                body["message_reference"] = {"message_id": reply_to[0]}
            print(call("POST", channel(where) + "/messages", body)["id"])
        case ["edit", where, message, text]:
            call("PATCH", f"{channel(where)}/messages/{message}", {"content": text})
        case ["delete", where, message]:
            call("DELETE", f"{channel(where)}/messages/{message}")
        case ["delete", where, _, _, *_]:
            call("POST", channel(where) + "/messages/bulk-delete", {"messages": args[2:]})
        case ["read", where, count]:
            for m in reversed(call("GET", channel(where) + "/messages?limit=" + count)):
                print(m["id"], m["author"]["id"], m["flags"], ascii(m["content"]))
        case ["typing", where]:
            call("POST", channel(where) + "/typing")
        case _:
            sys.exit(__doc__)


main(sys.argv[1:])
