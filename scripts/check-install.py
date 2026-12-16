"""Use disposable signatures and a disposable destination. Never launch EMV."""
from pathlib import Path
import plistlib
import subprocess
import tempfile
from install_guard import BUNDLE_ID, Refusal, inspect, install, satisfies


def create(folder, version):
    app = folder / "EMV.app"
    executable = app / "Contents/MacOS/EMV"
    executable.parent.mkdir(parents=True)
    info = dict(CFBundleIdentifier=BUNDLE_ID, CFBundleExecutable="EMV",
                CFBundleVersion=str(version), CFBundlePackageType="APPL")
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["/usr/bin/clang", "-x", "c", "-", "-o", executable], check=True,
                   input=b"int main(void){return 0;}")
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", app], check=True,
                   capture_output=True)
    return app


def rejected(candidate, path):
    original = inspect(path)
    try:
        install(candidate, path, True)
    except Refusal:
        assert inspect(path) == original
    else:
        raise AssertionError("unsafe update permitted")


with tempfile.TemporaryDirectory(prefix="emv-signature-check-") as tmp:
    root = Path(tmp)
    first = create(root / "A", 1)
    second = create(root / "B", 2)
    target = root / "Applications/EMV.app"
    assert install(first, target) == "new" and not target.exists()
    assert install(first, target, True) == "new"
    stamp = target.stat().st_ino
    assert satisfies(first, inspect(target).requirement)
    assert not satisfies(second, inspect(target).requirement)
    assert install(first, target, True) == "unchanged"
    assert target.stat().st_ino == stamp
    rejected(second, target)
    alias = root / "alias.app"
    alias.symlink_to(first)
    rejected(alias, target)
    with (second / "Contents/Info.plist").open("ab") as f:
        f.write(b" ")
    rejected(second, target)
    assert target.stat().st_ino == stamp
print("PASS install guard · staging, no-op, changed requirement, symlink, tamper")
