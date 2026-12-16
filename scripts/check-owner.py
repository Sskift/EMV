"""Read-only check of installed app identity and duplicate launch targets.

Never launch EMV or request system permissions. This cannot tell whether the
microphone, Accessibility or credential access is currently granted.
"""

import json
import subprocess
from pathlib import Path

from install_guard import BUNDLE_ID, TARGET, inspect

swift = """
import AppKit
let id = CommandLine.arguments.last!
let workspace = NSWorkspace.shared
let options = workspace.urlsForApplications(withBundleIdentifier:id)
  .filter {FileManager.default.fileExists(atPath:$0.path)}
  .map {$0.standardizedFileURL.path}
let current = workspace.urlForApplication(withBundleIdentifier:id)?.standardizedFileURL.path ?? ""
let encoded = try JSONSerialization.data(withJSONObject:["default":current,"matches":options])
print(String(decoding:encoded,as:UTF8.self))
"""
identity = inspect(TARGET)
lookup = json.loads(subprocess.check_output(["/usr/bin/swift", "-e", swift, BUNDLE_ID], text=True))
app = TARGET.resolve()
choices = {Path(x).resolve() for x in lookup["matches"]}
indexed = (
    subprocess.check_output(["/usr/bin/mdfind", "-0", f'kMDItemCFBundleIdentifier == "{BUNDLE_ID}"'])
    .decode()
    .split("\x00")
)
matches = {Path(x).resolve() for x in indexed if x and Path(x).exists()}
print(
    "Installed build",
    identity.version,
    "CDHash",
    identity.cdhash[:12],
    "Launch Services",
    len(choices),
    "Spotlight",
    len(matches),
)
if (
    not lookup["default"]
    or Path(lookup["default"]).resolve() != app
    or choices != {app}
    or matches - {app}
):
    raise SystemExit("Conflicting launch targets. Check the installed app first. No changes made.")
print("PASS sole launch target is the installed copy")
