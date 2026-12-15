# /// script
# dependencies = ["websockets"]
# ///
"""What the test server's other members see: the events the bot gets there.

    uv run tools/live/bot-watch.py [SECONDS]

Prints the time, the event, the channel and the user, and for messages their
flags. Only the server in dumps/test-server.txt.
"""

import asyncio
import json
import pathlib
import sys
import time

import websockets

root = pathlib.Path(__file__).resolve().parents[2]
guild = (root / "dumps/test-server.txt").read_text().strip()
lines = (root / ".env").read_text(encoding="utf-8").splitlines()
token = next(l.split("=", 1)[1].strip().strip("\"'") for l in lines if l.startswith("BOT_TOKEN="))
# GUILD_MESSAGES and GUILD_MESSAGE_TYPING; neither needs approval.
intents = 1 << 9 | 1 << 11


async def beat(ws, every, state):
    while True:
        await asyncio.sleep(every)
        await ws.send(json.dumps({"op": 1, "d": state["seq"]}))


async def main(seconds):
    state = {"seq": None}
    async with websockets.connect("wss://gateway.discord.gg/?v=10&encoding=json", max_size=None) as ws:
        hello = json.loads(await ws.recv())
        beating = asyncio.create_task(beat(ws, hello["d"]["heartbeat_interval"] / 1000, state))
        properties = {"os": "windows", "browser": "test", "device": "test"}
        await ws.send(json.dumps({"op": 2, "d": {"token": token, "intents": intents, "properties": properties}}))
        async for raw in ws:
            m = json.loads(raw)
            state["seq"] = m["s"] or state["seq"]
            if m["op"] == 9:
                sys.exit("the gateway refused the session")
            d = m["d"]
            if m["t"] == "READY":
                print("ready", flush=True)
            if m["op"] != 0 or not isinstance(d, dict) or d.get("guild_id") != guild:
                continue
            user = d.get("user_id") or d.get("author", {}).get("id")
            flags = f" flags {d['flags']}" if "flags" in d else ""
            print(time.strftime("%H:%M:%S"), m["t"], d.get("channel_id"), "user", user, flags, flush=True)
        beating.cancel()


try:
    asyncio.run(asyncio.wait_for(main(0), float(sys.argv[1]) if len(sys.argv) > 1 else 60))
except TimeoutError:
    pass
