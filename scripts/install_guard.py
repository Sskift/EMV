#!/usr/bin/env python3
"""EMV macOS install gate. Read-only unless --apply is explicitly passed.

Test the new signature against the installed designated requirement, and vice
versa. Do not reset TCC, add a trusted certificate or touch a Keychain ACL.
"""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from typing import NamedTuple

ROOT = Path(__file__).resolve().parents[1]
TARGET = Path.home() / "Applications" / "EMV.app"
BUNDLE_ID = "io.github.sskift.EMV"


class Refusal(Exception):
    pass


def command(*args):
    return subprocess.run(args, capture_output=True, text=True, timeout=25, check=False)


class Identity(NamedTuple):
    requirement: str
    team: str
    cdhash: str
    version: int


def inspect(path):
    if path.is_symlink() or not path.is_dir():
        raise Refusal("需要真实的 EMV 应用目录。")
    plist = path / "Contents" / "Info.plist"
    executable = path / "Contents" / "MacOS" / "EMV"
    if any(p.is_symlink() for p in [path / "Contents", plist, executable.parent, executable]):
        raise Refusal("不接受链接到其他位置的安装包。")
    if command("/usr/bin/codesign", "--verify", "--deep", "--strict", path).returncode:
        raise Refusal("应用签名校验失败，保留原安装。")
    info = plistlib.loads(plist.read_bytes())
    if info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleExecutable") != "EMV":
        raise Refusal("应用标识不符，保留原安装。")
    report = command("/usr/bin/codesign", "-dvvv", "-r-", path)
    fields = report.stderr + "\n" + report.stdout
    dr = re.findall(r"^(?:# )?designated => (.+)$", fields, re.M)
    team = re.findall(r"^TeamIdentifier=(.+)$", fields, re.M)
    code = re.findall(r"^CDHash=([a-f0-9]{40,64})$", fields, re.M)
    if report.returncode or len(dr) != 1 or len(team) != 1 or len(code) != 1:
        raise Refusal("无法确认签名身份。")
    return Identity(dr[0], team[0], code[0], int(info["CFBundleVersion"]))


def satisfies(app, requirement):
    return command("/usr/bin/codesign", "--verify", "--strict",
                   "-R=" + requirement, app).returncode == 0


def decide(source, target):
    new = inspect(source)
    if target.is_symlink():
        raise Refusal("目标是符号链接，停止安装。")
    if not target.exists():
        return "new"
    old = inspect(target)
    if new.cdhash == old.cdhash and new.requirement == old.requirement:
        return "unchanged"
    if (new.team == "not set" or old.team != new.team or new.requirement != old.requirement
            or not satisfies(source, old.requirement) or not satisfies(target, new.requirement)):
        raise Refusal("签名身份改变，已保护现有安装。请保留已授权版本，开发版仅在构建目录验证。")
    if new.version <= old.version:
        raise Refusal("升级需要更高的构建版本号。")
    return "upgrade"


def install(source, target, apply=False):
    decision = decide(source, target)
    if not apply or decision == "unchanged":
        return decision
    if target.parent.is_symlink():
        raise Refusal("应用父目录是符号链接。")
    if decision == "upgrade" and command("/usr/bin/pgrep", "-x", "EMV").returncode != 1:
        raise Refusal("请在 EMV 空闲并退出后更新，正在运行的应用保持不变。")
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".emv-stage-", dir=target.parent) as tmp:
        candidate = Path(tmp) / "EMV.app"
        if command("/usr/bin/ditto", source, candidate).returncode:
            raise Refusal("暂存应用失败。")
        if decide(candidate, target) != decision or inspect(source) != inspect(candidate):
            raise Refusal("安装期间文件发生变化。")
        if decision == "new":
            candidate.rename(target)
        else:
            # Keep the backup outside the temporary directory so it survives
            # unexpected failures even between the two renames.
            backup = Path(tempfile.mkdtemp(prefix=".emv-previous-",dir=target.parent)) / "previous.bundle"
            target.rename(backup)
            try:
                candidate.rename(target)
            except BaseException:
                if not target.exists():
                    backup.rename(target)
                raise
    return decision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=ROOT / "dist/Builds.noindex/EMV.app")
    parser.add_argument("--apply", action="store_true", help="仅安装首次构建或签名兼容的更新")
    args = parser.parse_args()
    try:
        decision = install(args.source.expanduser(), TARGET, args.apply)
    except (Refusal, OSError, ValueError, KeyError, subprocess.TimeoutExpired, plistlib.InvalidFileException) as exc:
        print(str(exc), file=sys.stderr)
        return 2
    print({"new": "首次安装" if args.apply else "检查通过，可首次安装",
           "unchanged": "与已安装版签名相同，无需替换",
           "upgrade": "已更新" if args.apply else "签名兼容，可更新"}[decision])
    return 0


if __name__ == "__main__":
    sys.exit(main())
