"""The bot token and the test server's id, from .env (see .env.example)."""

import sys
from pathlib import Path


def env(name: str) -> str:
    file = Path(__file__).resolve().parents[2] / ".env"
    for line in file.read_text(encoding="utf-8").splitlines() if file.is_file() else []:
        key, _, value = line.partition("=")
        if key.strip() == name and value.strip():
            return value.strip().strip("\"'")
    sys.exit(f"no {name} in .env; see .env.example")
