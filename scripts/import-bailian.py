"""Read only the named CC Switch entry. Pass the key over a pipe to EMV's Keychain writer."""
import json
import pathlib
import sqlite3
import subprocess
import sys
from urllib.parse import urlparse

from install_guard import TARGET, Refusal, inspect


# Updating preferences from a temporary ad-hoc build can point the installed
# app at credentials it cannot read. Use the actual installed owner by default.
app = pathlib.Path(sys.argv[1]).expanduser() if len(sys.argv) == 2 else TARGET
if len(sys.argv) > 2:
    sys.exit("Usage: python3 scripts/import-bailian.py [installed/EMV.app]")
try:
    owner = inspect(app)
    if TARGET.exists() and (not app.samefile(TARGET) or owner != inspect(TARGET)):
        sys.exit("Use the installed EMV.app. No credential was read or written.")
except (Refusal, OSError, ValueError) as exc:
    sys.exit(str(exc))
binary = app / "Contents/MacOS/EMV"

db = pathlib.Path.home() / ".cc-switch/cc-switch.db"
con = sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
rows = con.execute(
    "select settings_config from providers where app_type=? and lower(name)=?",
    ("claude", "bailian"),
).fetchall()
con.close()
if len(rows) != 1:
    sys.exit("Expected exactly one Claude provider named bailian.")
env = json.loads(rows[0][0])["env"]
url = urlparse(env["ANTHROPIC_BASE_URL"])
if not (url.scheme == "https" and url.hostname and url.hostname.endswith(".maas.aliyuncs.com")
        and url.path.rstrip("/") == "/apps/anthropic" and not url.query and not url.username):
    sys.exit("Not a supported Bailian workspace.")
cfg = {"base":f"https://{url.hostname}/compatible-mode/v1", "key":env["ANTHROPIC_AUTH_TOKEN"],
       "model":"deepseek-v4.1-flash-1214"}
if inspect(app) != owner:
    sys.exit("EMV changed during import. No credential was written.")
subprocess.run([binary, "--configure-planner"], input=json.dumps(cfg).encode(),check=True)
