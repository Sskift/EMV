"""Compile the sealed 0.5.0 core for local comparisons. No live service or EMV."""

import hashlib
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REVISION = "9ea086eecbd9d30cae5a71b65992538643e6c232"
FILES = {
    "Anticipation.swift": "0aebeefd883fbb025fe9e9bfdbbe4124d6fb64beb2f166ce28f78d1a346424bf",
    "Branches.swift": "6f53e856efd9bd13c8be2db604ec82bca219898b5d4cc59b933217dbacc387a0",
    "CorrectionFence.swift": "9bd048b0283bae81414a346ba610ebaba5df0d2393b2fabb02d2eba17726fc1e",
    "DispatchHistory.swift": "4157b10a2e292f0533472fa97b2e75f7a65dad6894601757f614bc87cdf8358b",
    "NavigationPair.swift": "269ad121aa0bc77da0dd258527e073ac98b704e0878e7d5605ee598d22407bd2",
    "Network.swift": "2970d5f9fff475442129f85a15df96d62c68e4635226a2862671173f580d8b22",
    "Overlap.swift": "f5b6fbe6a144bd839528c5c4b7145a64c02832b6f13bd7e35d518f19059851ce",
    "Protocol.swift": "dcf4435ae1941e022a88caec33382fbf437b29e06fdd64019212f6bf49c17520",
    "Route.swift": "e57a1ca80818a1ce96a0ba7bf5a809d16e91f20a7f3d60bdcab2774ba0e9a7fa",
    "ScreenText.swift": "14b770fcc035bbfdc629a5090c3362c607befed4244c3c8c623c7140a4c831c3",
    "TargetCheck.swift": "cd50e8d2800732d0bb0abe0713493ae06f607e2028489113eba74461b3bd004e",
    "ViewIntent.swift": "758598d3b115819d1c35d71d3c538c6ae6d2bde61c221bc843bd0eef861abe7d",
    "VoiceTail.swift": "e4bbeb3a1343445cbea70c361d1e611f16a47e8193e1b4891417efb4cd171fb5",
}


def sources():
    folder = ROOT / "baseline" / REVISION
    for name, expected in FILES.items():
        current = (ROOT / "Sources/VoiceCore" / name).read_bytes()
        if hashlib.sha256(current).hexdigest() == expected:
            yield name, current, False
            continue
        data = (
            (folder / name).read_bytes()
            if folder.is_dir()
            else subprocess.check_output(
                ["git", "show", f"{REVISION}:Sources/VoiceCore/{name}"], cwd=ROOT
            )
        )
        if hashlib.sha256(data).hexdigest() != expected:
            raise RuntimeError("changed historical source " + name)
        yield name, data, True


def build(folder):
    files = []
    for name, contents, _ in sources():
        path = folder / name
        path.write_bytes(contents)
        files.append(path)
    obj = folder / "VoiceCore.o"
    # Only the offline tools below link against this module. There is no
    # desktop entry point, model activation, microphone or keychain access.
    subprocess.run(
        [
            "swiftc",
            "-whole-module-optimization",
            "-parse-as-library",
            "-emit-module",
            "-emit-module-path",
            folder / "VoiceCore.swiftmodule",
            "-module-name",
            "VoiceCore",
            "-emit-object",
            *files,
            "-o",
            obj,
        ],
        check=True,
        cwd=folder,
    )
    for tool in ("view-bench", "trace-trigger"):
        subprocess.run(
            [
                "swiftc",
                "-parse-as-library",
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
