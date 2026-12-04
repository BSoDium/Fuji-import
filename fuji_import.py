#!/usr/bin/python3
"""Copy new photos from Fujifilm SD cards into a (Nextcloud) folder, then confirm they reached the server.

Safety rules:
  * The card is only ever read. Nothing on it is written, renamed or deleted.
  * Nothing in the destination is ever overwritten.
  * A file is recorded as imported only after its copy is flushed to disk and re-read with a matching checksum.
  * "Safe to format" is announced only once the cloud provider reports every file of the card as uploaded.
"""
import fcntl, hashlib, json, os, shutil, subprocess, sys, time
from pathlib import Path

HOME_DIR = Path(os.environ.get("FUJI_IMPORT_HOME", Path.home() / "Library/Application Support/FujiImport"))
CONFIG = HOME_DIR / "config.json"
LEDGER = HOME_DIR / "imported.txt"      # name|size|mtime of every file already imported
PENDING = HOME_DIR / "pending.json"     # imported files not yet confirmed on the server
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


def notify(msg, problem=False):
    log(("PROBLEM: " if problem else "") + msg)
    if QUIET:
        return
    sound = ' sound name "Basso"' if problem else ""
    osascript("on run a", f'display notification (item 1 of a) with title "Fuji Import"{sound}', "end run", args=[msg])
    if problem:   # a notification can be missed; a problem must not be
        osascript("on run a", 'display alert "Fuji Import" message (item 1 of a) as warning', "end run",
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


def import_card(card, folder, cfg):
    exts = {e.lower() for e in cfg["extensions"]}
    seen = read_ledger(cfg)
    todo = []
    for src in sorted((card / "DCIM").rglob("*")):
        if src.is_file() and not src.name.startswith(".") and src.suffix.lower().lstrip(".") in exts:
            s = src.stat()
            key = f"{src.name}|{s.st_size}|{int(s.st_mtime)}"
            if key not in seen:
                todo.append((src, key, s.st_size))
    if not todo:
        return None, True
    need = sum(t[2] for t in todo)
    for where in (HOME_DIR, folder):
        if shutil.disk_usage(where).free < need + 2 * 10**9:
            notify(f"{card.name}: not enough free space ({need / 1e9:.1f} GB needed). Nothing was imported.",
                   problem=True)
            return [], False
    notify(f"{card.name}: importing {len(todo)} files ({need / 1e9:.1f} GB). Keep the card in.")
    placed, copied, failed, done = [], 0, [], 0
    for src, key, _ in todo:
        tmp = STAGING / src.name
        try:
            h = copy_verified(src, tmp)
            dst, new = place(tmp, src, h, folder)
            placed.append(str(dst))     # files already there also need their upload confirmed
            copied += new
            append_durably(LEDGER, key)
            done += 1
        except CardGone:
            tmp.unlink(missing_ok=True)
            left = len(todo) - done
            notify(f"{card.name} was removed during import. {done} of {len(todo)} files are safe; "
                   f"{left} were not imported. Reinsert the card to finish.", problem=True)
            return placed, False
        except OSError as e:
            failed.append(src.name)
            log(f"FAILED {src}: {e}")
            if tmp.exists():
                tmp.unlink()
    backup_state(cfg)
    msg = f"{card.name}: {copied} copied, {len(placed) - copied} already there → {folder.name}."
    if failed:
        notify(msg + f" {len(failed)} FAILED: {', '.join(failed[:5])}{'…' if len(failed) > 5 else ''}. "
               "Do not format this card. See the log.", problem=True)
    else:
        notify(msg + " Waiting for upload before it is safe to format.")
    return placed, not failed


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


def add_pending(card, paths, complete):
    batches = load_pending()
    batches.append({"card": card.name, "started": time.time(), "files": paths, "total": len(paths),
                    "complete": complete, "warned": 0})
    save_pending(batches)


def check_uploads(verbose=False):
    """Drop files the server has; announce cards whose files are all uploaded. Returns files still waiting."""
    batches = load_pending()
    if not batches:
        if verbose:
            notify("All imported photos are on the server.")
        return 0
    status = upload_status([p for b in batches for p in b["files"]])
    keep, waiting = [], 0
    for b in batches:
        errors = [p for p in b["files"] if status.get(p, "").startswith("error")]
        missing = [p for p in b["files"] if status.get(p) == "missing"]
        b["files"] = [p for p in b["files"] if status.get(p) not in ("uploaded", "local", "missing")]
        if missing:
            log(f"{b['card']}: {len(missing)} files were moved or deleted before upload could be confirmed: "
                + ", ".join(Path(p).name for p in missing[:10]))
            b["unconfirmed"] = b.get("unconfirmed", 0) + len(missing)
        if not b["files"]:
            if not b["complete"]:
                notify(f"{b['card']}: the files copied so far are on the server, but the import was incomplete. "
                       "Reinsert the card before formatting it.", problem=True)
            elif b.get("unconfirmed"):
                notify(f"{b['card']}: uploaded, except {b['unconfirmed']} files moved before upload could be "
                       "confirmed. Check them on the server before formatting the card.", problem=True)
            else:
                notify(f"{b['card']}: all {b['total']} new files are on the server. Safe to format the card.")
            continue
        waiting += len(b["files"])
        age = time.time() - b["started"]
        if errors and time.time() - b["warned"] > 3600:
            b["warned"] = time.time()
            notify(f"{b['card']}: Nextcloud reports upload errors for {len(errors)} files "
                   f"({status[errors[0]][6:]}). Don't format the card.", problem=True)
        elif age > 3600 and time.time() - b["warned"] > 6 * 3600:
            b["warned"] = time.time()
            running = subprocess.run(["pgrep", "-x", "Nextcloud"], capture_output=True).returncode == 0
            hint = "" if running else " Nextcloud is not running: open it."
            notify(f"{b['card']}: {len(b['files'])} files still not uploaded after {age / 3600:.0f} h.{hint} "
                   "Don't format the card yet.", problem=True)
        keep.append(b)
    save_pending(keep)
    if verbose and waiting:
        notify(f"{waiting} photos are still uploading. Don't format the card yet.")
    return waiting


# ---------------------------------------------------------------- main

def main():
    for d in (HOME_DIR, STAGING):
        d.mkdir(parents=True, exist_ok=True)
    lock = (HOME_DIR / "lock").open("w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return
    manual = "--manual" in sys.argv and not AUTO_MARK.exists()
    AUTO_MARK.unlink(missing_ok=True)
    for leftover in STAGING.iterdir():          # partial copies from a crash or power loss
        leftover.unlink()
    cfg = load_config()
    if "--choose-folder" in sys.argv:
        choose_folder(cfg)
        return
    if "--backup" in sys.argv:
        backup_state(cfg)
        return
    if "--check" in sys.argv:
        check_uploads(verbose=True)
        return
    if not QUIET:   # keep the Mac awake (also on battery, lid open) until this process ends
        subprocess.Popen(["caffeinate", "-ims", "-w", str(os.getpid())])
    done, imported = set(), False
    while True:     # rescan, so a second card inserted mid-import is handled too
        new = [c for c in cards() if c not in done]
        if not new:
            break
        folder = destination(cfg)
        if not folder:
            notify("Import cancelled: no destination folder. The card is untouched.", problem=True)
            return
        for card in new:
            done.add(card)
            placed, ok = import_card(card, folder, cfg)
            if placed is None:
                notify(f"{card.name}: nothing new. Everything on it was imported before.")
            elif placed:
                add_pending(card, placed, ok)
                imported = True
            if ok and cfg.get("eject_when_done"):
                subprocess.run(["diskutil", "eject", str(card)], capture_output=True)
    if manual and not done:
        check_uploads(verbose=True)
        return
    deadline = time.time() + UPLOAD_WAIT
    while check_uploads() and imported and time.time() < deadline:
        time.sleep(15)
    if imported and load_pending():
        log("Upload still in progress; the background check will report when it is done.")


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        notify(f"Import error: {e}. Don't format the card. See the log.", problem=True)
        raise
