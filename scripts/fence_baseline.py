"""Rebuild the historical version of the acoustic guard without launching EMV."""

import hashlib
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REVISION = "f5dc64fff3265605a2b0bf13a8f856c8295101fe"
FILES = {
    "CorrectionFence.swift": "03348d6c2b451e863b3f9b4f2d794bd670720e7f347f0196de89ad10d8abec04",
    "VoiceTail.swift": "4fe7f4ad72211d05f270124c576046977d05aa4b528d3ad18859eadd880653ad",
    "Route.swift": "e57a1ca80818a1ce96a0ba7bf5a809d16e91f20a7f3d60bdcab2774ba0e9a7fa",
}


def baseline_sources():
    archived = ROOT / "baseline" / REVISION
    for name, expected in FILES.items():
        raw = (
            (archived / name).read_bytes()
            if archived.is_dir()
            else subprocess.check_output(
                ["git", "show", f"{REVISION}:Sources/VoiceCore/{name}"], cwd=ROOT
            )
        )
        if hashlib.sha256(raw).hexdigest() != expected:
            raise ValueError(f"unexpected baseline {name}")
        yield name, raw


def build(folder, programs):
    obj = folder / "VoiceCore.o"
    sources = []
    for name, content in baseline_sources():
        path = folder / name
        if name == "Route.swift":
            # Only the clock (CorrectionFence.permits) and error type
            # (clip validation) are shared with the desktop command router.
            # Extract these exact declarations from the checked source so
            # this target contains no planner, scene handling or networking.
            content = (
                content[: content.index(b"public enum Shortcut:")]
                + content[content.index(b"public struct Latency {") :]
            )
        path.write_bytes(content)
        sources.append(path)
    subprocess.run(
        [
            "swiftc",
            "-O",
            "-whole-module-optimization",
            "-parse-as-library",
            "-emit-module",
            "-emit-module-path",
            folder / "VoiceCore.swiftmodule",
            "-module-name",
            "VoiceCore",
            "-emit-object",
            *sources,
            "-o",
            obj,
        ],
        check=True,
        cwd=folder,
    )
    for tool in programs:
        library = [] if tool == "verify-continuation" else ["-parse-as-library"]
        subprocess.run(
            [
                "swiftc",
                "-O",
                *library,
                "-I",
                folder,
                obj,
                ROOT / "scripts" / (tool + ".swift"),
                "-o",
                folder / tool,
            ],
            check=True,
            cwd=folder,
        )
