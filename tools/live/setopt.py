"""Set plugin options in %APPDATA%\\helicord\\settings.json.

    python tools/live/setopt.py PLUGIN:KEY:JSON...
    python tools/live/setopt.py MemberCount:enabled:true MemberCount:voiceActivity:false

The core reads the file when it loads, so follow with tools/live/reload.sh.
"""

import json
import os
import sys
from pathlib import Path

if len(sys.argv) < 2 or any(arg.count(":") < 2 for arg in sys.argv[1:]):
    sys.exit(__doc__)

path = Path(os.environ["APPDATA"], "helicord", "settings.json")
settings = json.loads(path.read_text(encoding="utf-8"))
for arg in sys.argv[1:]:
    plugin, key, value = arg.split(":", 2)
    settings["plugins"].setdefault(plugin, {})[key] = json.loads(value)
# Serialized before the file is opened, so a failure can't leave it empty.
text = json.dumps(settings, indent=2)
path.write_text(text, encoding="utf-8", newline="")
