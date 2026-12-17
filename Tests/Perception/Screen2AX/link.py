"""Suggest coordinates for otherwise anonymous controls on static public windows only.

Associate nearby words with a control, preserving its own coordinates. No task,
test box, document value, pixel click, model, network or live desktop is used.
"""
import argparse
import json
import os
from pathlib import Path
import unicodedata

TOGGLES = {"AXRadioButton", "AXCheckBox", "AXSwitch", "AXDisclosureTriangle"}
FIELDS = {"AXComboBox", "AXPopUpButton", "AXTextField", "AXSlider", "AXSearchField",
          "AXColorWell", "AXIncrementor"}
CONTAINERS = {"AXCell", "AXRow", "AXStaticText", "AXTextArea"}
TOOLBAR = {"AXButton", "AXMenuButton", "AXImage", "AXTab"}


def normalize(text):
    return " ".join(unicodedata.normalize("NFKC", text).casefold().split())


def relation(control, word):
    """Each kind of association has a bounded search radius in control heights."""
    h, w = control["h"], control["w"]
    dx = word["x"] - control["x"]
    dy = word["y"] - control["y"]
    role = control["role"]
    if abs(dx) <= w / 2 and abs(dy) <= h / 2:
        return "inside", abs(dy / h) + abs(dx / w)
    if abs(dy) <= min(h * .45, 24):
        if role in TOGGLES and 0 <= dx - w / 2 <= min(10 * h, 340):
            return "right", dx + 3 * abs(dy)
        if role in FIELDS and 0 <= -dx - w / 2 <= min(9 * h, 310):
            return "left", -dx + 3 * abs(dy)
    if (role in TOOLBAR and abs(dx) <= min(w * .6, 70)
            and 0 <= dy - h / 2 <= min(h * .85, 45)):
        return "below", dy + 3 * abs(dx)
    return None


def linked(page, nodes, layer):
    # Ties at different positions do not provide a unique label. Keep the
    # unresolved control as an option instead of arbitrarily binding a word.
    words = page[layer] if layer else []
    controls, consumed, seen = [], set(), set()
    for n in nodes:
        role = n["role"]
        label = n["text"].strip()
        if role in CONTAINERS and not label:
            continue
        if n["w"] * n["h"] > .25 * page["width"] * page["height"]:
            continue
        groups = {}
        for i, word in enumerate(words):
            near = relation(n, word)
            if near:
                side, distance = near
                groups.setdefault(side, []).append((distance, i))
        additions = []
        for side in ("inside", "left", "right", "below"):
            options = sorted(groups.get(side, ()))
            if not options or (len(options) > 1 and options[0][0] == options[1][0]):
                continue
            if side != "inside" and label and role not in FIELDS:
                continue
            _, i = options[0]
            word = words[i]["text"].strip()
            if side == "inside" and len(options) == 1 and role not in CONTAINERS:
                # Only remove a visually coincident alternative. A missing or
                # incorrect association can still hurt, and is scored normally.
                if (abs(n["x"] - words[i]["x"]) <= 6 and abs(n["y"] - words[i]["y"]) <= 6
                        and (not label or normalize(label) == normalize(word))):
                    consumed.add(i)
            if normalize(word) != normalize(label):
                additions.append(f"{side}: {word}")
        key = (role, round(n["x"]), round(n["y"]), normalize(label))
        if key in seen:
            continue
        seen.add(key)
        caption = " | ".join(s for s in [label, *additions] if s)
        controls.append(dict(n, text=caption or "(unlabeled)"))
    return controls + [dict(row, role="OCR") for i, row in enumerate(words) if i not in consumed]


def expand(page, tree):
    if page["image"] != tree["image"]:
        raise ValueError("Mismatched screens")
    nodes = tree["nodes"]
    for n in nodes:
        if not (0 <= n["x"] <= page["width"] and 0 <= n["y"] <= page["height"]
                and 0 < n["w"] and 0 < n["h"]):
            raise ValueError("Invalid node")
    return dict(page, shape=linked(page, nodes, None),
                linked_mac=linked(page, nodes, "mac"),
                linked_fast=linked(page, nodes, "englishFast"))


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("labels", "geometry", "output"):
        parser.add_argument(name, type=Path)
    args = parser.parse_args()
    with args.labels.open() as view, args.geometry.open() as axes, args.output.open("x") as out:
        for i, (a, b) in enumerate(zip(view, axes, strict=True)):
            result = expand(json.loads(a), json.loads(b))
            if result["image"] != i:
                raise ValueError("Non-contiguous screens")
            print(json.dumps(result, ensure_ascii=False, separators=(",", ":")), file=out)
