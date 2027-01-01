#!/usr/bin/env python3
"""Drives "Playfin Test" from the inside (see macos/Playfin/App/RemoteControl.swift). Nothing else on the Mac is seen or touched.

ui.py tree                              what is on screen, one element per line: role "label" = value @x,y
ui.py picture NAME                      picture of the window in front (not the video itself)
ui.py video NAME                        picture of the video, with its subtitles
ui.py click "Label" | X Y               --right, --count 2, --index 1 (the second one with this label)
ui.py hover "Label" | X Y
ui.py drag X Y TO_X TO_Y
ui.py scroll X Y [POINTS]               --sideways
ui.py type TEXT                         --replace; in the active field
ui.py key return|escape|space|left|f…   --with cmd,shift
ui.py choose "Item" ["Sub item" …]      in the menu that the last click opened; --bar: in the menu bar
ui.py menus                             the menu bar
ui.py state                             position, pause, tracks and delays, as mpv gives them
--window ID: another window than the one in front (every answer lists them).
"""
import argparse
import json
import pathlib
import sys
import time

FOLDER = pathlib.Path.home() / "Library/Application Support/com.playfin.app.e2e/remote"


def ask(request, limit=15):
    number = time.time_ns()
    partial, file = FOLDER / f"{number}.part", FOLDER / f"{number}.json"
    partial.write_text(json.dumps(request))
    partial.rename(file)
    answer = FOLDER / f"{number}.answer.json"
    end = time.time() + limit
    while time.time() < end:
        if answer.exists():
            result = json.loads(answer.read_text())
            answer.unlink()
            return result
        time.sleep(0.02)
    return {"error": "no answer: is Playfin Test open?"}


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("do")
    parser.add_argument("words", nargs="*")
    parser.add_argument("--window", type=int)
    parser.add_argument("--index", type=int)
    parser.add_argument("--count", type=int)
    parser.add_argument("--with", dest="with_", default="")
    for flag in ("right", "replace", "sideways", "bar"):
        parser.add_argument(f"--{flag}", action="store_true")
    a = parser.parse_args()
    request = {"do": a.do} | {k: v for k, v in {"window": a.window, "index": a.index, "count": a.count}.items() if v is not None}
    words = a.words
    if a.do in ("click", "hover"):
        request |= {"x": float(words[0]), "y": float(words[1])} if len(words) == 2 else {"label": words[0]}
        if a.right: request["button"] = "right"
    elif a.do == "drag":
        request |= dict(zip(("x", "y", "toX", "toY"), map(float, words)))
    elif a.do == "scroll":
        request |= {"x": float(words[0]), "y": float(words[1]), "by": float(words[2]) if len(words) > 2 else 400, "sideways": a.sideways}
    elif a.do in ("picture", "video"):
        request["file"] = words[0] if words else a.do
    elif a.do == "type":
        request |= {"text": words[0], "replace": a.replace}
    elif a.do == "key":
        request |= {"key": words[0], "with": [w for w in a.with_.split(",") if w]}
    elif a.do == "choose":
        request |= {"path": words, "bar": a.bar}
    answer = ask(request)
    windows = answer.pop("windows", [])
    for line in answer.pop("elements", []) + [f"menu: {m}" for m in answer.pop("menu", [])]:
        print(line)
    if answer:
        print(json.dumps(answer, ensure_ascii=False))
    print("windows:", ", ".join(f"{w['id']} \"{w['title']}\" {w['size'][0]:.0f}x{w['size'][1]:.0f}" + f" {w['look'].removeprefix('NSAppearanceName')}" + (" *" if w["key"] else "") for w in windows), file=sys.stderr)
    sys.exit(1 if "error" in answer else 0)


main()
