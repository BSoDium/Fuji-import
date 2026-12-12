#!/usr/bin/env python3
"""Prototype only: count sorted / left-to-sort photos and leave the numbers where the sandboxed widget can read them.
Reads Fuji Cull's sorted.json and marks.json and lists file names in the photo folder; changes none of them."""
import json, os, time

home = os.path.expanduser("~")
cull = os.path.join(home, "Library/Application Support/FujiCull")
out = os.path.join(home, "Library/Application Support/FujiWidgetPrototype")
# As FileKinds in cull/Core.swift.
PHOTO = set("jpg jpeg hif heif heic raf dng cr2 cr3 crw nef nrw arw srf sr2 orf ori rw2 pef srw x3f 3fr fff iiq "
            "rwl erf mrw kdc dcr gpr".split())

def load(name):
    try:
        with open(os.path.join(cull, name)) as f:
            return json.load(f)
    except FileNotFoundError:
        return {}

states, marks = load("sorted.json"), load("marks.json")
done = left = 0
for folder in sorted(set(states) | set(marks)):
    if not os.path.isdir(folder):
        continue
    present = {os.path.splitext(n)[0].lower() for n in os.listdir(folder)
               if not n.startswith(".") and os.path.splitext(n)[1][1:].lower() in PHOTO}
    s = states.get(folder, {})
    seen = set(s.get("sorted", [])) | set(s.get("seen", [])) | set(marks.get(folder, {}))
    done += len(present & seen)
    left += len(present - seen)

os.makedirs(out, exist_ok=True)
with open(os.path.join(out, "counts.json"), "w") as f:
    json.dump({"sorted": done, "left": left, "at": time.time()}, f)
print(f"sorted {done}, left to sort {left}")
