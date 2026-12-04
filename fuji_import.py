#!/usr/bin/python3
"""Copy new photos from Fujifilm SD cards into a (Nextcloud) folder, then confirm they reached the server.

Safety rules:
  * The card is only ever read. Nothing on it is written, renamed or deleted.
  * Nothing in the destination is ever overwritten.
  * A file is recorded as imported only after its copy is flushed to disk and re-read with a matching checksum.
  * "Safe to format" is announced only once the cloud provider reports every file of the card as uploaded.
"""
import fcntl, hashlib, json, os, plistlib, re, shutil, subprocess, sys, time
from contextlib import contextmanager
from pathlib import Path

HOME_DIR = Path(os.environ.get("FUJI_IMPORT_HOME", Path.home() / "Library/Application Support/FujiImport"))
CONFIG = HOME_DIR / "config.json"
LEDGER = HOME_DIR / "imported.txt"      # name|size|mtime of every file already imported
PENDING = HOME_DIR / "pending.json"     # imported files not yet confirmed on the server
CARDS = HOME_DIR / "cards.json"         # every card seen: what is on it, its state, nicknames
LOG = HOME_DIR / "import.log"
STAGING = HOME_DIR / "staging"          # partial copies never appear in the destination
AUTO_MARK = HOME_DIR / "auto-run"       # touched by the LaunchAgent, absent for a manual click
STATUS_TOOL = HOME_DIR / "upload-status"
VOLUMES = Path(os.environ.get("FUJI_IMPORT_VOLUMES", "/Volumes"))
QUIET = bool(os.environ.get("FUJI_IMPORT_QUIET"))
SF_DATALESS = 0x40000000                # cloud file whose content is not on this Mac
F_NOCACHE = getattr(fcntl, "F_NOCACHE", 48)
F_FULLFSYNC = getattr(fcntl, "F_FULLFSYNC", 51)
CHUNK = 4 << 20
TEST_DELAY = float(os.environ.get("FUJI_IMPORT_TEST_DELAY", 0))    # tests only: slow copying down
UPLOAD_WAIT = int(os.environ.get("FUJI_IMPORT_UPLOAD_WAIT", 600))   # seconds to watch uploads right after import


class CardGone(Exception):
    pass


# ---------------------------------------------------------------- messages

def log(msg):
    line = time.strftime("%F %T ") + msg
    print(line, flush=True)
    with LOG.open("a") as f:
        f.write(line + "\n")


def osascript(*lines, args=(), wait=True):
    cmd = ["osascript"] + [a for l in lines for a in ("-e", l)] + list(args)
    return (subprocess.run if wait else subprocess.Popen)(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def notify(msg, problem=False, alert=False):
    log(("PROBLEM: " if problem else "") + msg)
    if QUIET:
        return
    sound = ' sound name "Basso"' if problem else ' sound name "Glass"' if alert else ""
    osascript("on run a", f'display notification (item 1 of a) with title "Fuji Import"{sound}', "end run", args=[msg])
    if problem or alert:   # a notification can be missed; problems and "safe to format" must not be
        kind = "warning" if problem else "informational"
        osascript("on run a", f'display alert "Fuji Import" message (item 1 of a) as {kind}', "end run",
                  args=[msg], wait=False)


# ---------------------------------------------------------------- files

def fsync_file(path):
    fd = os.open(path, os.O_RDONLY)
    try:
        try:
            fcntl.fcntl(fd, F_FULLFSYNC)      # macOS: plain fsync does not flush the drive's cache
        except OSError:
            os.fsync(fd)
    finally:
        os.close(fd)


def append_durably(path, line):
    with path.open("a") as f:
        f.write(line + "\n")
        f.flush()
        try:
            fcntl.fcntl(f.fileno(), F_FULLFSYNC)
        except OSError:
            os.fsync(f.fileno())


def write_atomically(path, text):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    fsync_file(tmp)
    os.replace(tmp, path)


def digest(path, nocache=True):
    h = hashlib.sha256()
    with path.open("rb") as f:
        if nocache:
            try:
                fcntl.fcntl(f.fileno(), F_NOCACHE, 1)   # read from the card itself, not the RAM cache
            except OSError:
                pass
        for chunk in iter(lambda: f.read(CHUNK), b""):
            h.update(chunk)
    return h.hexdigest()


def copy_verified(src, tmp):
    """Copy src to tmp, flush it, and check that card and copy read back identically. Returns sha256."""
    h = hashlib.sha256()
    try:
        with src.open("rb") as fi, tmp.open("wb") as fo:
            fcntl.fcntl(fi.fileno(), F_NOCACHE, 1)
            for chunk in iter(lambda: fi.read(CHUNK), b""):
                h.update(chunk)
                fo.write(chunk)
                time.sleep(TEST_DELAY)
        shutil.copystat(src, tmp)
        first = h.hexdigest()
        second = digest(src)                    # second, independent read of the card
    except OSError as e:
        if not src.parent.exists():
            raise CardGone() from e
        raise
    fsync_file(tmp)
    if not (first == second == digest(tmp)):
        raise OSError("checksum mismatch between card reads or copy (card may be failing)")
    return first


def is_dataless(path):
    return bool(getattr(path.stat(), "st_flags", 0) & SF_DATALESS)


def same_file(src, src_hash, dst):
    s, d = src.stat(), dst.stat()
    if s.st_size != d.st_size:
        return False
    if is_dataless(dst):        # already uploaded and evicted: don't download it just to compare
        return abs(s.st_mtime - d.st_mtime) < 3
    return src_hash == digest(dst, nocache=False)


def place(tmp, src, src_hash, folder):
    """Move the verified copy into folder without overwriting anything. Returns (final path, whether a new file was written)."""
    stamp = time.strftime("%Y%m%d-%H%M%S", time.localtime(src.stat().st_mtime))
    n = 1
    while True:
        extra = "" if n == 1 else f"_{stamp}" if n == 2 else f"_{stamp}-{n}"
        dst = folder / f"{src.stem}{extra}{src.suffix}"
        if dst.exists():
            if same_file(src, src_hash, dst):
                tmp.unlink()
                return dst, False
            n += 1
            continue
        try:
            os.link(tmp, dst)                   # atomic and fails if dst appeared meanwhile
            tmp.unlink()
        except FileExistsError:
            continue
        except OSError:                         # hard links unsupported (e.g. across volumes)
            if dst.exists():
                continue
            shutil.copy2(tmp, dst)
            tmp.unlink()
        fsync_file(dst)
        if digest(dst, nocache=False) != src_hash:
            raise OSError(f"copy in destination does not match: {dst}")
        return dst, True


# ---------------------------------------------------------------- config & state

def load_config():
    return json.loads(CONFIG.read_text())


def save_config(cfg):
    write_atomically(CONFIG, json.dumps(cfg, indent=2, ensure_ascii=False) + "\n")
    backup_state(cfg)


def cloud_root(path):
    parts = Path(path).parts
    if "CloudStorage" in parts:
        return Path(*parts[:parts.index("CloudStorage") + 2])
    return None


def backup_dir(cfg):
    d = cfg.get("backup_dir")
    return Path(d).expanduser() if d else None


def read_ledger(cfg):
    seen = set(LEDGER.read_text().splitlines()) if LEDGER.exists() else set()
    b = backup_dir(cfg)
    if b and (b / "imported.txt").exists():
        try:
            seen |= set((b / "imported.txt").read_text().splitlines())
        except OSError:
            pass
    seen.discard("")
    return seen


def backup_state(cfg):
    """Keep config and history next to the photos, so a new Mac can pick up where this one stopped."""
    b = backup_dir(cfg)
    if not b:
        return
    try:
        b.mkdir(parents=True, exist_ok=True)
        portable = dict(cfg)
        root = cloud_root(cfg["destination"])
        if root:
            portable["destination_relative"] = str(Path(cfg["destination"]).relative_to(root))
        write_atomically(b / "config.json", json.dumps(portable, indent=2, ensure_ascii=False) + "\n")
        write_atomically(b / "imported.txt", "\n".join(sorted(read_ledger(cfg))) + "\n")
        names = read_cards()[1]
        if names:
            write_atomically(b / "names.json", json.dumps(names, indent=1, ensure_ascii=False) + "\n")
    except OSError as e:
        log(f"Could not back up state to {b}: {e}")


def choose_folder(cfg, why="Where should camera photos go?"):
    r = subprocess.run(["osascript", "-e", "on run a", "-e", "POSIX path of (choose folder with prompt (item 1 of a))",
                        "-e", "end run", why], capture_output=True, text=True)
    if r.returncode:
        return None
    path = Path(r.stdout.strip().rstrip("/"))
    cfg.update(destination=str(path), destination_inode=path.stat().st_ino)
    save_config(cfg)
    log(f"Destination set to {path}")
    return path


def destination(cfg):
    """Configured folder; if renamed or moved within the cloud drive, find it again by inode; else ask."""
    path, inode = Path(cfg["destination"]).expanduser(), cfg.get("destination_inode")
    if path.is_dir():
        if inode != path.stat().st_ino:
            cfg["destination_inode"] = path.stat().st_ino
            save_config(cfg)
        return path
    root = cloud_root(path)
    if root and not root.is_dir():
        notify(f"The cloud drive {root.name} is not available. Is Nextcloud running? Nothing was imported; "
               "the card is untouched.", problem=True)
        return None
    if inode and root:
        for base, dirs, _ in os.walk(root):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            if len(Path(base).relative_to(root).parts) >= 4:
                dirs[:] = []
            for d in dirs:
                found = Path(base) / d
                if found.stat().st_ino == inode:
                    cfg["destination"] = str(found)
                    save_config(cfg)
                    log(f"Destination moved, now {found}")
                    return found
    return choose_folder(cfg, f"The photo folder \"{path.name}\" was not found. Where should camera photos go?")


# ---------------------------------------------------------------- cards
#
# The camera's format menu only says "Slot 1" / "Slot 2", and every card from the same camera has the same
# volume name. So a card is described by what can be checked on the camera itself: its capacity, its frame
# numbers as shown in playback (100-0699 → 101-1120) and the time of its last shot.
# A card's "safe to format" state is derived from the files actually on it, so new photos make it unsafe again.

def cards():
    for vol in sorted(VOLUMES.iterdir()):
        dcim = vol / "DCIM"
        try:
            if vol.is_symlink() or not dcim.is_dir():
                continue
            subdirs = [d for d in dcim.iterdir() if d.is_dir()]
            # Fujifilm folders are named 100_FUJI etc.; also accept renamed folders that contain RAF files.
            if any(d.name.upper().endswith("FUJI") for d in subdirs) or \
               any(f.suffix.upper() == ".RAF" for d in subdirs for f in d.iterdir()):
                yield vol
        except OSError as e:
            log(f"Cannot read {vol}: {e}")


def card_files(card, cfg):
    exts = {e.lower() for e in cfg["extensions"]}
    for src in sorted((card / "DCIM").rglob("*")):
        if src.is_file() and not src.name.startswith(".") and src.suffix.lower().lstrip(".") in exts:
            s = src.stat()
            yield src, f"{src.name}|{s.st_size}|{int(s.st_mtime)}", s


def frame(src):
    """Frame number as the camera shows it in playback: folder 101_FUJI + DSCF1120.RAF -> 101-1120."""
    folder, number = re.match(r"\d{3}", src.parent.name), re.search(r"\d{4}$", src.stem)
    if folder and number:
        return f"{folder.group()}-{number.group()}"
    return src.stem


def _serial_text(v):
    if isinstance(v, bytes):
        return v.hex() if any(v) else None
    if isinstance(v, int):
        return f"{v:x}" if v else None
    return v.strip() if isinstance(v, str) and v.strip() else None


def _has_bsd(node, disk):
    if node.get("BSD Name") == disk:
        return True
    return any(_has_bsd(c, disk) for c in node.get("IORegistryEntryChildren", []) if isinstance(c, dict))


def hardware_serial(disk):
    """Serial number of the card itself (from its CID register; survives formatting), or None.

    Apple's IOStorageFamily puts it under "Card Characteristics" > "Serial Number" for SD media; built-in readers
    usually report it, USB readers usually don't. Only a serial attached to this exact disk is trusted, so a
    reader's own serial can never be mistaken for a card's.
    """
    try:
        r = subprocess.run(["ioreg", "-a", "-l", "-r", "-k", "Card Characteristics"], capture_output=True,
                           timeout=30)
        nodes = plistlib.loads(r.stdout) if r.stdout.strip() else []
    except Exception:
        nodes = []
    for node in nodes if isinstance(nodes, list) else [nodes]:
        chars = node.get("Card Characteristics") or {}
        serial = _serial_text(chars.get("Serial Number"))
        if serial and _has_bsd(node, disk):
            return f"{chars.get('Product Name', 'SD')}-{serial}".replace(" ", "")
    try:   # fallback: some readers report it through system_profiler instead
        data = json.loads(subprocess.run(["system_profiler", "-json", "SPCardReaderDataType"],
                                         capture_output=True, text=True, timeout=30).stdout)
    except Exception:
        return None
    found = []

    def walk(o):
        if isinstance(o, dict):
            if o.get("bsd_name") == disk:
                found.extend(v for k, v in o.items() if "serial" in k.lower() and _serial_text(v))
            for v in o.values():
                walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)
    walk(data)
    return _serial_text(found[0]) if found else None


def card_info(card, cfg):
    """Identity and a camera-checkable description of the card. Reads only file metadata."""
    try:
        info = plistlib.loads(subprocess.run(["diskutil", "info", "-plist", str(card)], capture_output=True).stdout)
    except Exception:
        info = {}
    total = shutil.disk_usage(card).total
    files = list(card_files(card, cfg))
    frames = sorted({(src.parent.name, src.stem): src for src, _, _ in files}.items())
    disk = info.get("ParentWholeDisk")
    hw = hardware_serial(disk) if disk else None
    # Identity: the card's own serial when the reader reports it. Fujifilm cameras format cards without a volume
    # serial (VolumeUUID is all zeros), so that is only used if it is real; otherwise the first file on the card,
    # which stays the same until the card is formatted.
    vol = info.get("VolumeUUID") or ""
    if hw:
        cid = f"hw:{hw}"
    elif vol and vol.strip("0-"):
        cid = vol
    else:
        cid = f"{card.name}|{total}|{files[0][1] if files else 'empty'}"
    return {
        "id": cid,
        "hw": hw,                                       # does not change when formatted; used for nicknames
        "volume": card.name, "capacity": total, "photos": len(frames),
        "first": frame(frames[0][1]) if frames else None, "last": frame(frames[-1][1]) if frames else None,
        "last_shot": max((s.st_mtime for _, _, s in files), default=None),
        "keys": [k for _, k, _ in files],
    }


@contextmanager
def card_db():
    """cards.json, locked for read-modify-write (the status window may write a nickname meanwhile)."""
    with (HOME_DIR / "cards.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        data = json.loads(CARDS.read_text()) if CARDS.exists() else {}
        data.setdefault("cards", {})
        data.setdefault("names", {})
        yield data
        write_atomically(CARDS, json.dumps(data, indent=1, ensure_ascii=False) + "\n")


def read_cards():
    data = json.loads(CARDS.read_text()) if CARDS.exists() else {}
    return data.get("cards", {}), data.get("names", {})


def nickname(rec, names):
    return (names.get(f"hw:{rec['hw']}") if rec.get("hw") else None) or names.get(f"id:{rec['id']}")


def restore_names(cfg):
    """On a new Mac, bring back card nicknames from the cloud backup."""
    b = backup_dir(cfg)
    try:
        saved = json.loads((b / "names.json").read_text()) if b and (b / "names.json").exists() else {}
    except (OSError, ValueError):
        return
    with card_db() as data:
        for cid in [c for c in data["cards"] if not c.strip("0-")]:
            del data["cards"][cid]          # blank Fujifilm volume ID used by an earlier version; rebuilt on scan
        for rec in data["cards"].values():
            rec.pop("importing", None)      # left over from a crash; we hold the import lock
        if saved and not data["names"]:
            data["names"].update(saved)


def gb(n):
    return f"{n / 1e9:.0f} GB" if n >= 10e9 else f"{n / 1e9:.1f} GB"


def when(t):
    return time.strftime("%-d %b %H:%M", time.localtime(t)) if t else "?"


def label(rec, names):
    nick = nickname(rec, names)
    return f'Card "{nick}" ({gb(rec["capacity"])})' if nick else f'The {gb(rec["capacity"])} card'


def contents(rec):
    if not rec["photos"]:
        return "no photos"
    span = rec["first"] if rec["first"] == rec["last"] else f"{rec['first']} → {rec['last']}"
    return f"{rec['photos']} photos, frames {span}, last shot {when(rec['last_shot'])}"


def check_hint(rec):
    return (f"Before formatting, open playback for that slot: the last frame must be {rec['last']} "
            f"(shot {when(rec['last_shot'])}).") if rec["photos"] else ""


def card_state(rec, ledger, uploading, problems):
    """importing | incomplete | uploading | check | safe, and how many files are concerned."""
    keys = rec["keys"]
    if rec.get("importing"):
        return "importing", len(keys)
    for state, test in (("incomplete", lambda k: k not in ledger), ("uploading", lambda k: k in uploading),
                        ("check", lambda k: k in problems)):
        n = sum(1 for k in keys if test(k))
        if n:
            return state, n
    return "safe", 0


def refresh_cards(cfg, announce=True):
    """Recompute every card's state; announce cards that just became safe to format or need checking."""
    ledger, batches = read_ledger(cfg), load_pending()
    uploading = {b["keys"][p] for b in batches for p in b["files"] if p in b.get("keys", {})}
    with card_db() as data:
        names = data["names"]
        for cid in [c for c, r in data["cards"].items()
                    if time.time() - r.get("seen", 0) > 180 * 86400 and r.get("state") == "safe"]:
            del data["cards"][cid]          # formatted long ago; keep the file small
        for rec in data["cards"].values():
            state, n = card_state(rec, ledger, uploading, set(rec.get("unconfirmed", [])))
            prev = rec.get("state")
            rec["state"], rec["count"] = state, n
            if not announce or state == prev:
                continue
            if state == "safe" and prev in ("uploading", "check", "incomplete"):
                notify(f"{label(rec, names)} is safe to format: everything on it is on the server ({contents(rec)}). "
                       + check_hint(rec), alert=True)
            elif state == "check":
                notify(f"{label(rec, names)}: {n} files were moved before their upload could be confirmed. "
                       "Check them on the server before formatting this card.", problem=True)
    return data


# ---------------------------------------------------------------- import

def import_card(card, rec, names, folder, cfg):
    seen = read_ledger(cfg)
    todo = [(src, key, s.st_size) for src, key, s in card_files(card, cfg) if key not in seen]
    name = label(rec, names)
    if not todo:
        return None, True
    need = sum(t[2] for t in todo)
    for where in (HOME_DIR, folder):
        if shutil.disk_usage(where).free < need + 2 * 10**9:
            notify(f"{name}: not enough free space ({need / 1e9:.1f} GB needed). Nothing was imported. "
                   "Don't format this card.", problem=True)
            return [], False
    notify(f"{name}: importing {len(todo)} files ({need / 1e9:.1f} GB). Keep the card in.")
    placed, keys, copied, failed, done = [], {}, 0, [], 0
    for src, key, _ in todo:
        tmp = STAGING / src.name
        try:
            h = copy_verified(src, tmp)
            dst, new = place(tmp, src, h, folder)
            placed.append(str(dst))     # files already there also need their upload confirmed
            keys[str(dst)] = key
            copied += new
            append_durably(LEDGER, key)
            done += 1
        except CardGone:
            tmp.unlink(missing_ok=True)
            left = len(todo) - done
            notify(f"{name} was removed during import. {done} of {len(todo)} files are safe; "
                   f"{left} were not imported. Reinsert the card to finish. Don't format it.", problem=True)
            return (placed, keys), False
        except OSError as e:
            failed.append(src.name)
            log(f"FAILED {src}: {e}")
            if tmp.exists():
                tmp.unlink()
    backup_state(cfg)
    msg = f"{name}: {copied} copied, {len(placed) - copied} already there → {folder.name}."
    if failed:
        notify(msg + f" {len(failed)} FAILED: {', '.join(failed[:5])}{'…' if len(failed) > 5 else ''}. "
               "Do not format this card. See the log.", problem=True)
    else:
        notify(msg + " Not safe to format yet: waiting for the upload.")
    return (placed, keys), not failed


# ---------------------------------------------------------------- upload confirmation

def upload_status(paths):
    """Map path -> uploaded | uploading | waiting | missing | local | error:<msg>."""
    if not paths:
        return {}
    if not STATUS_TOOL.exists():
        return {p: "unknown" for p in paths}
    r = subprocess.run([str(STATUS_TOOL)], input="\n".join(paths) + "\n", capture_output=True, text=True)
    out = {}
    for line in r.stdout.splitlines():
        status, _, path = line.partition("\t")
        out[path] = status
    return out


def load_pending():
    return json.loads(PENDING.read_text()) if PENDING.exists() else []


def save_pending(batches):
    write_atomically(PENDING, json.dumps(batches, indent=1, ensure_ascii=False) + "\n")


def add_pending(rec, placed, keys):
    batches = load_pending()
    batches.append({"card": rec["id"], "started": time.time(), "files": placed, "keys": keys,
                    "total": len(placed), "warned": 0})
    save_pending(batches)


def check_uploads(cfg):
    """Drop files the server has, warn about upload problems, then update card states. Returns files waiting."""
    batches = load_pending()
    status = upload_status([p for b in batches for p in b["files"]])
    keep, waiting, moved = [], 0, {}
    cards_, names = read_cards()
    for b in batches:
        rec = cards_.get(b["card"])
        name = label(rec, names) if rec else b["card"]
        errors = [p for p in b["files"] if status.get(p, "").startswith("error")]
        missing = [p for p in b["files"] if status.get(p) == "missing"]
        b["files"] = [p for p in b["files"] if status.get(p) not in ("uploaded", "local", "missing")]
        if missing:
            log(f"{name}: {len(missing)} files were moved or deleted before upload could be confirmed: "
                + ", ".join(Path(p).name for p in missing[:10]))
            moved.setdefault(b["card"], []).extend(b.get("keys", {}).get(p) for p in missing)
        if not b["files"]:
            continue
        waiting += len(b["files"])
        age = time.time() - b["started"]
        if errors and time.time() - b["warned"] > 3600:
            b["warned"] = time.time()
            notify(f"{name}: Nextcloud reports upload errors for {len(errors)} files "
                   f"({status[errors[0]][6:]}). Don't format this card.", problem=True)
        elif age > 3600 and time.time() - b["warned"] > 6 * 3600:
            b["warned"] = time.time()
            running = subprocess.run(["pgrep", "-x", "Nextcloud"], capture_output=True).returncode == 0
            hint = "" if running else " Nextcloud is not running: open it."
            notify(f"{name}: {len(b['files'])} files still not uploaded after {age / 3600:.0f} h.{hint} "
                   "Don't format this card yet.", problem=True)
        keep.append(b)
    if moved:
        with card_db() as data:
            for cid, keys in moved.items():
                if cid in data["cards"]:
                    rec = data["cards"][cid]
                    rec["unconfirmed"] = sorted(set(rec.get("unconfirmed", [])) | {k for k in keys if k})
    save_pending(keep)
    refresh_cards(cfg)
    return waiting


# ---------------------------------------------------------------- status window

STATE_TEXT = {
    "importing": "IMPORTING. Keep it in. Don't format.",
    "incomplete": "NOT FULLY IMPORTED ({n} files). Reinsert it. Don't format.",
    "uploading": "UPLOADING ({n} files left). Don't format yet.",
    "check": "CHECK {n} files on the server before formatting.",
    "safe": "SAFE TO FORMAT",
}


def status_text(present):
    cards_, names = read_cards()
    recent = sorted(cards_.values(), key=lambda r: (r["id"] not in present, -r.get("seen", 0)))
    recent = [r for r in recent if r["id"] in present or time.time() - r.get("seen", 0) < 30 * 86400][:6]
    if not recent:
        return "No camera card seen yet. Insert one to import it."
    blocks = []
    for r in recent:
        where = "INSERTED NOW" if r["id"] in present else f"Not inserted (last seen {when(r.get('seen'))})"
        state = STATE_TEXT.get(r.get("state"), "?").format(n=r.get("count", 0))
        block = f"{label(r, names)}: {state}\n{where}\n{contents(r)}"
        if r.get("state") == "safe" and r["photos"]:
            block += f"\n→ In playback, the slot's last frame must be {r['last']}."
        blocks.append(block)
    return "\n\n".join(blocks) + "\n\nFormat a card only if its last frame matches."


def ask(script, *args):
    lines = ["on run a", "tell me to activate"] + script.split("\n") + ["end run"]
    r = subprocess.run(["osascript"] + [x for l in lines for x in ("-e", l)] + list(args),
                       capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def status_window(cfg):
    while True:
        present = set()
        for card in cards():
            try:
                present.add(card_info(card, cfg)["id"])
            except OSError:
                pass
        choice = ask('display dialog (item 1 of a) with title "Fuji Import" buttons {"Name a card…", "Refresh", '
                     '"Done"} default button "Done"', status_text(present))
        if not choice or "Done" in choice:
            return
        if "Name" in choice:
            name_card(present)


def name_card(present):
    cards_, names = read_cards()
    recs = sorted(cards_.values(), key=lambda r: (r["id"] not in present, -r.get("seen", 0)))[:6]
    if not recs:
        return
    options = [f"{label(r, names)}: {contents(r)}" for r in recs]
    picked = ask('set r to choose from list (rest of a) with title "Fuji Import" with prompt (item 1 of a)\n'
                 'if r is false then return ""\nreturn item 1 of r',
                 "Which card? Name it like the sticker on it.", *options)
    if not picked:
        return
    rec = recs[options.index(picked)]
    old = nickname(rec, names) or ""
    new = ask('text returned of (display dialog (item 1 of a) default answer (item 2 of a) with title "Fuji Import")',
              "Name for this card (for example the letter on its sticker). Stored on this Mac only; "
              "nothing is written to the card.", old)
    if new is None:
        return
    with card_db() as data:
        key = f"hw:{rec['hw']}" if rec.get("hw") else f"id:{rec['id']}"
        if new.strip():
            data["names"][key] = new.strip()
        else:
            data["names"].pop(key, None)
    log(f"Card {rec['id']} named {new.strip()!r}")
    backup_state(load_config())


# ---------------------------------------------------------------- main

def show_status_later():
    subprocess.Popen(["/usr/bin/python3", __file__, "--status"], stdin=subprocess.DEVNULL,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def main():
    for d in (HOME_DIR, STAGING):
        d.mkdir(parents=True, exist_ok=True)
    cfg = load_config()
    if "--status" in sys.argv:          # read-only window; runs alongside an import
        status_window(cfg)
        return
    lock = (HOME_DIR / "lock").open("w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        if "--manual" in sys.argv:
            show_status_later()
        return
    manual = "--manual" in sys.argv and not AUTO_MARK.exists()
    AUTO_MARK.unlink(missing_ok=True)
    for leftover in STAGING.iterdir():          # partial copies from a crash or power loss
        leftover.unlink()
    if "--choose-folder" in sys.argv:
        choose_folder(cfg)
        return
    if "--backup" in sys.argv:
        backup_state(cfg)
        return
    if "--check" in sys.argv:
        check_uploads(cfg)
        return
    if not QUIET:   # keep the Mac awake (also on battery, lid open) until this process ends
        subprocess.Popen(["caffeinate", "-ims", "-w", str(os.getpid())])
    restore_names(cfg)
    done, imported = set(), False
    while True:     # rescan, so a second card inserted mid-import is handled too
        new = [c for c in cards() if c not in done]
        if not new:
            break
        seen = {}
        for card in new:            # record what is on each card first, so its state is right even if we stop
            info = card_info(card, cfg)
            with card_db() as data:
                rec = data["cards"].setdefault(info["id"], {})
                seen[card] = time.time() - rec.get("seen", 0) > 400     # inserted now, not the 5-minute recheck
                rec.update(info, seen=time.time())
                if seen[card] or manual:
                    log(f"{label(rec, data['names'])} inserted ({card.name}, id {info['id']}, serial {info['hw']}): "
                        + contents(rec))
        refresh_cards(cfg, announce=False)
        folder = destination(cfg)
        if not folder:
            notify("Import cancelled: no destination folder. The card is untouched. Don't format it.", problem=True)
            return
        for card in new:
            done.add(card)
            info = card_info(card, cfg)
            with card_db() as data:
                rec = data["cards"][info["id"]] = {**data["cards"].get(info["id"], {}), **info, "importing": True}
                names = data["names"]
            try:
                result, ok = import_card(card, rec, names, folder, cfg)
            finally:
                with card_db() as data:
                    data["cards"][info["id"]].pop("importing", None)
            if result and result[0]:
                add_pending(rec, *result)
                imported = True
            data = refresh_cards(cfg, announce=False)
            rec = data["cards"][info["id"]]
            if result is None and (seen[card] or manual):
                state = STATE_TEXT[rec["state"]].format(n=rec["count"])
                hint = " " + check_hint(rec) if rec["state"] == "safe" else ""
                notify(f"{label(rec, names)}: nothing new. {state}.{hint}".replace("..", "."))
            if ok and cfg.get("eject_when_done"):
                subprocess.run(["diskutil", "eject", str(card)], capture_output=True)
    waiting = check_uploads(cfg)
    if manual:
        show_status_later()
    deadline = time.time() + UPLOAD_WAIT
    while waiting and imported and time.time() < deadline:
        time.sleep(15)
        waiting = check_uploads(cfg)
    if imported and waiting:
        log("Upload still in progress; the background check will report when it is done.")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        notify(f"Import error: {e}. Don't format the card. See the log.", problem=True)
        raise
