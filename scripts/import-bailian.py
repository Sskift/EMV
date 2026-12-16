"""Read only the named CC Switch entry. Pass the key over a pipe to EMV's Keychain writer."""
import json
import pathlib
import sqlite3
import subprocess
import sys
from urllib.parse import urlparse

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
binary = pathlib.Path(sys.argv[1] if len(sys.argv)>1 else "dist/EMV.app") / "Contents/MacOS/EMV"
subprocess.run([binary, "--configure-planner"], input=json.dumps(cfg).encode(),check=True)
