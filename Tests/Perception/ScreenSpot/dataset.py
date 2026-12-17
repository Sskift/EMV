"""Pinned ScreenSpot-v2 desktop files. Nothing is sent to a model or a desktop."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

REV = "5efbb1f1b5463a575f2eb7bc30fe29e49c15f93c"
ROOT = "https://huggingface.co/datasets/OS-Copilot/ScreenSpot-v2/resolve/" + REV
ZIP = ROOT + "/screenspotv2_image.zip"
FILES = (
    ("desktop.json", ROOT + "/screenspot_desktop_v2.json", 0, 76936,
     "96f494e0b28eead9187c67794b02bde63350b9cb753acc5fc0384fa77c7182a4"),
    ("tail.dat", ZIP, 1330487945, 524288,
     "2aa37929595a13caff057441307acd0dd0cd1cdce8850469f1ed5df637296a0f"),
    ("pc-image-range.dat", ZIP, 313055743, 148463476, "4bf52404ea35d6f1669fae81096c44adb6dc0d5fabbc0b1745518d203a576d2f"),
)


def require(condition, where):
    if not condition:
        raise ValueError(f"Unexpected ScreenSpot data at {where}")


def checksum(path):
    h = hashlib.sha256()
    with path.open("rb") as fd:
        for part in iter(lambda: fd.read(1048576), b""):
            h.update(part)
    return h.hexdigest()


def original(path):
    require(checksum(path) == FILES[0][4], "annotations")
    rows = json.loads(path.read_bytes())
    require(len(rows) == 334, "desktop row count")
    return rows


def prepare(root, download):
    if download:
        root.mkdir(mode=0o700, exist_ok=False)
    for name, url, start, length, digest in FILES:
        p = root / name
        if download:
            args = ["curl", "-q", "-fsSL", "--retry", "2", "--max-time", "600",
                    "--proto", "=https", "--max-filesize", str(length)]
            if start:
                args += ["--range", f"{start}-{start + length - 1}"]
            with p.open("xb") as output:
                subprocess.run([*args, url], stdout=output, check=True)
        require(not p.is_symlink() and p.stat().st_size == length and checksum(p) == digest, name)
    rows = original(root / FILES[0][0])
    # Validate CRCs through ZipFile, never extract paths supplied by the archive.
    names = sorted({r["img_filename"] for r in rows})
    require(len(names) == 231, "unique desktop filenames")
    image_hashes = set()
    images = root / "images"
    images.mkdir(mode=0o700)
    with tempfile.TemporaryFile(dir=root) as fd:
        for name, _, offset, _, _ in FILES[1:]:
            fd.seek(offset)
            with (root / name).open("rb") as part:
                for block in iter(lambda: part.read(1048576), b""):
                    fd.write(block)
        fd.seek(0)
        with zipfile.ZipFile(fd) as archive:
            for index, name in enumerate(names):
                require(re.fullmatch(r"pc_[a-zA-Z0-9_-]+\.png", name), index)
                entry = archive.getinfo("screenspotv2_image/" + name)
                require(entry.file_size <= 10_000_000, index)
                data = archive.read(entry)
                require(data.startswith(b"\x89PNG\r\n\x1a\n"), index)
                image_hashes.add(hashlib.sha256(data).digest())
                with (images / f"{index}.png").open("xb") as w:
                    w.write(data)
    # The predictor receives only instructions and image IDs. Never pass
    # answer boxes, platform labels, target categories or the original names.
    with (images / "queries.json").open("x") as w:
        json.dump([{"image": names.index(r["img_filename"]), "text": r["instruction"]}
                   for r in rows], w, ensure_ascii=False)
    require(len(image_hashes) == 230, "unique PNG data")
    print("Prepared", len(rows), "queries,", len(names), "PNG files,", len(image_hashes), "distinct hashes")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--download", action="store_true", help="fetch the pinned desktop subset")
    args = parser.parse_args()
    prepare(args.directory, args.download)
