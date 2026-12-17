"""Build and run a paced Vision workload on synthetic images, with no capture."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path)
parser.add_argument("--probe", action="store_true", help="Run the focused preview comparison")
parser.add_argument("--context", action="store_true", help="Check all transitions against full OCR")
args = parser.parse_args()
if args.output.exists() or args.output.is_symlink():
    parser.error("Choose a new CSV file")
here = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix="emv-stream-") as work:
    binary = Path(work) / "paced"
    sources = [here.parent / "Scene.swift", here.parent / "Perception.swift",
               here / "Worker.swift", here / ("Context.swift" if args.context else "Stream.swift")]
    if args.probe:
        sources.append(here / "Probe.swift")
    flags = ["-D", "CONTROL_PROBE"] if args.probe else []
    subprocess.run(["swiftc", *flags, "-O", "-parse-as-library", *sources, "-o", binary], check=True)
    subprocess.run([binary, args.output], check=True)
subprocess.run([sys.executable, "-B", here / "review.py", args.output,
                *(["--context"] if args.context else []), *(["--probe"] if args.probe else [])], check=True)
