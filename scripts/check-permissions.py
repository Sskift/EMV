"""Static regression check only. No permission request or Keychain query."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[1] / "Sources"
files = {p.name: p.read_text() for p in root.rglob("*.swift")}
allcode = "\n".join(files.values())
for forbidden in ("AXIsProcessTrustedWithOptions", "kAXTrustedCheckOptionPrompt",
                  "CGRequestListenEventAccess", "CGRequestScreenCaptureAccess", "tccutil"):
    assert forbidden not in allcode, forbidden
assert allcode.count("AVCaptureDevice.requestAccess(") == 1
ui = files["Views.swift"]
explicit = ui[ui.index("private func microphoneButton()"):ui.index("private func status(")]
assert "AVCaptureDevice.requestAccess(for: .audio)" in explicit
assert "guard !microphonePending" in explicit
assert "microphonePending = true" in explicit
assert "openPrivacy" not in explicit[explicit.index("AVCaptureDevice.requestAccess("):]
assert "guard micGranted else" in files["Controller.swift"]
audio = files["Audio.swift"]
assert "private lazy var engine" in audio
assert audio.index("== .authorized") < audio.index("engine.inputNode")
assert re.search(r"if CGPreflightListenEventAccess\(\).*?events.insert\(\.keyDown\)",
                 files["Shortcuts.swift"], re.S)
vault = files["Settings.swift"]
assert "SecKeychainSetUserInteractionAllowed(false)" in vault
assert "interactionNotAllowed = true" in vault
assert "SecKeychainSetUserInteractionAllowed(true)" not in allcode
assert "kSecUseAuthenticationContext" in vault
importer = (root.parent / "scripts/import-bailian.py").read_text()
build = (root.parent / "scripts/build.sh").read_text()
assert "else TARGET" in importer and "dist/" not in importer
assert importer.index("inspect(app)") < importer.index("sqlite3.connect")
assert "dist/Builds.noindex" in build and "Applications/" not in build
print("PASS source audit · only the microphone button requests consent")
