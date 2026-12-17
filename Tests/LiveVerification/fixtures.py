"""Rebuild the published synthetic Chinese clips. No playback or model requests."""
import argparse
import csv
import hashlib
import re
import subprocess
import tempfile
from pathlib import Path

VOICES = {"Tingting": ("Tingting", 178), "Meijia": ("Meijia", 182),
          "Eddy": ("Eddy (Chinese (China mainland))", 201)}
FILTER = ("areverse,silenceremove=start_periods=1:start_threshold=-50dB:"
          "start_silence=0.04,areverse")
SOURCE = Path(__file__).resolve().parents[2] / "docs/data/desktop-06/voice.csv"


def render(directory, key, row):
    voice, rate = VOICES[row["voice"]]
    target = directory / (key + ".pcm")
    with tempfile.TemporaryDirectory() as temp:
        intermediate = Path(temp) / "clip.aiff"
        subprocess.run(["/usr/bin/say", "-v", voice, "-r", str(rate), "-o", intermediate],
                       input=row["input"].encode("utf8"), check=True, timeout=30)
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", intermediate, "-af", FILTER,
                        "-ac", "1", "-ar", "16000", "-f", "s16le", "-n", target],
                       check=True, timeout=30)
    return hashlib.sha256(target.read_bytes()).hexdigest() == row["pcm_sha256"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("new_directory", type=Path)
    args = parser.parse_args()
    items = {}
    for table in [SOURCE, Path(__file__).with_name("editor.csv"), Path(__file__).with_name("ranges.csv"),
                  SOURCE.with_name("native.csv"), SOURCE.with_name("answer-062.csv")]:
        with table.open(encoding="utf8", newline="") as source:
            for row in csv.DictReader(source):
                key = row["voice"][:2] + "-" + row["role"]
                if row["voice"] not in VOICES or not re.fullmatch("[A-Za-z]+-[A-Za-z0-9]+", key):
                    raise ValueError("Unknown fixture")
                prior = items.setdefault(key, row)
                if any(prior[field] != row[field] for field in ("input", "pcm_sha256")):
                    raise ValueError("Inconsistent input across runs")
    args.new_directory.mkdir(mode=0o700)
    different = [key for key, row in items.items() if not render(args.new_directory, key, row)]
    print(f"Matched {len(items)-len(different)}/{len(items)} synthetic PCM hashes")
    if different:
        print("Different voices or audio tools can change the bytes:", *different)
        raise SystemExit(1)


if __name__ == "__main__":
    main()
