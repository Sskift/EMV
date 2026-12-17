"""Build and run the synthetic Core Graphics and Vision workload."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path)
args = parser.parse_args()
if args.output.exists() or args.output.is_symlink():
    parser.error("Choose a new CSV file")
here = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix="emv-video-fixture-") as work:
    binary = Path(work) / "benchmark"
    sources = [here / name for name in ("Scene.swift", "Perception.swift", "Benchmark.swift")]
    subprocess.run(["swiftc", "-O", "-parse-as-library", *sources, "-o", binary], check=True)
    subprocess.run([binary, args.output], check=True)
subprocess.run([sys.executable, "-B", here / "report.py", args.output], check=True)
