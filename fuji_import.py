#!/usr/bin/python3
"""Copy new photos from camera SD cards (Fujifilm first) into a (Nextcloud) folder, then confirm they reached the server.

Safety rules:
  * The card is only ever read. Nothing on it is written, renamed or deleted.
  * Nothing in the destination is ever overwritten.
  * A file is recorded as imported only after its copy is flushed to disk and re-read with a matching checksum.
  * "Safe to format" is announced only once every file of the card is on the confirmed list: seen uploaded by the
    cloud provider, with the content that was copied. Anything else (waiting, lost track of, unknown) is not safe.
"""
import fcntl, hashlib, json, os, plistlib, re, shutil, subprocess, sys, time
from contextlib import contextmanager
from pathlib import Path

HOME_DIR = Path(os.environ.get("FUJI_IMPORT_HOME", Path.home() / "Library/Application Support/FujiImport"))
CONFIG = HOME_DIR / "config.json"
LEDGER = HOME_DIR / "imported.txt"      # name|size|mtime of every file already imported, plus its checksum
PENDING = HOME_DIR / "pending.json"     # imported files not yet confirmed on the server
CONFIRMED = HOME_DIR / "confirmed.txt"  # name|size|mtime of every file seen uploaded: the only proof of "safe"
CHECKS = HOME_DIR / "check.json"        # files moved, deleted or changed before their upload was confirmed
CARDS = HOME_DIR / "cards.json"         # every card seen: what is on it and whether it is safe to format
LOG = HOME_DIR / "import.log"
STAGING = HOME_DIR / "staging"          # partial copies never appear in the destination
AUTO_MARK = HOME_DIR / "auto-run"       # touched by the LaunchAgent, absent for a manual click
STATUS_TOOL = HOME_DIR / "upload-status"
STATUS = HOME_DIR / "status.json"       # what Fuji Import's window and live activity show, one entry per card (status_set)
BACKUP_PENDING = HOME_DIR / "backup-pending.json"   # newest settings backup not yet seen on the server
CONFIRMED_BACKUP = HOME_DIR / "confirmed-backed-up"  # touched when confirmations were last backed up
NOTIFIER = Path.home() / "Applications/Fuji Import.app/Contents/MacOS/Fuji Import"
VOLUMES = Path(os.environ.get("FUJI_IMPORT_VOLUMES", "/Volumes"))
QUIET = bool(os.environ.get("FUJI_IMPORT_QUIET"))
SF_DATALESS = 0x40000000                # cloud file whose content is not on this Mac
F_NOCACHE = getattr(fcntl, "F_NOCACHE", 48)
F_FULLFSYNC = getattr(fcntl, "F_FULLFSYNC", 51)
CHUNK = 4 << 20
TEST_DELAY = float(os.environ.get("FUJI_IMPORT_TEST_DELAY", 0))    # tests only: slow copying down
UPLOAD_WAIT = int(os.environ.get("FUJI_IMPORT_UPLOAD_WAIT", 600))   # seconds to watch uploads right after import
ERROR_GRACE = int(os.environ.get("FUJI_IMPORT_ERROR_GRACE", 600))  # upload errors shorter than this are not alerted
# A file gone or not the copied photo for less than this is looked at again before "please check": Nextcloud can
# swap a file for its own identical copy just after uploading it. It keeps waiting meanwhile, so never "safe".
CHECK_GRACE = int(os.environ.get("FUJI_IMPORT_CHECK_GRACE", 600))
RECHECK_EVERY = int(os.environ.get("FUJI_IMPORT_RECHECK", 900))    # how often files to check are looked for again
CHECKS_LOOKED = HOME_DIR / "checks-looked-at"   # touched when files to check were last looked for
# A new install's file types: Fujifilm's, then the common RAW, photo and video formats of other makes.
# Keep in step with install.sh, which adds any missing ones to an existing config.
DEFAULT_EXTENSIONS = ["jpg", "jpeg", "raf", "hif", "heif", "heic", "mov", "mp4", "wav",
                      "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "arq", "srf", "sr2", "orf", "ori", "rw2", "pef",
                      "srw", "x3f", "3fr", "fff", "iiq", "rwl", "erf", "mrw", "kdc", "dcr", "gpr",
                      "tif", "tiff", "insp", "insv", "mts", "m2ts", "avi", "mxf", "crm", "lrv"]
# Folders whose files of those types are imported: DCIM (photos, and video for most makes), and the clip folders of
# cameras that keep video outside it: Sony's XAVC (M4ROOT: CLIP holds the clips, SUB their proxies when the camera
# records them), older Sony MP4 (MP_ROOT/100ANV01/MAH00001.MP4, with .THM thumbnails) and AVCHD (Sony, Panasonic
# and others: STREAM holds the .MTS clips; the rest of the AVCHD tree is indexes and playlists, which only play back
# on the camera and are housekeeping below). Sony's per-clip metadata (CLIP/C0001M01.XML) stays on the card as
# housekeeping: the clip plays and edits without it.
MEDIA_DIRS = [("DCIM",), ("PRIVATE", "M4ROOT", "CLIP"), ("PRIVATE", "M4ROOT", "SUB"),
              ("PRIVATE", "AVCHD", "BDMV", "STREAM"), ("AVCHD", "BDMV", "STREAM"), ("MP_ROOT",)]
# Sony's clip thumbnails (C0001T01.JPG), made by the camera from the clip: left out without a word, like other
# housekeeping, but only there and only as JPEG.
THUMBNAIL_DIRS = {("PRIVATE", "M4ROOT", "THMBNL"): {"jpg", "jpeg"}}
# Any other file on the card that isn't imported (a type left out of the settings, an unknown format, a file in a
# folder Fuji Import doesn't know) means the card is not safe to format. Only these camera housekeeping files
# (thumbnails, catalogues, print orders, clip indexes and metadata) are left out without a word.
HOUSEKEEPING = {"thm", "ctg", "bin", "dat", "xml", "mrk", "ind", "inf", "lst", "bdm", "mpl", "cpi", "bim", "smi",
                "bnp", "inp", "int", "dsc", "txt", "log", "ini", "db"}
CARD_FILESYSTEMS = {"msdos", "exfat"}   # what cameras format cards with (FAT32 for SDHC, exFAT for SDXC)
DCF_FOLDER = re.compile(r"[1-9]\d\d[0-9A-Za-z_]{5}$")   # camera folder, as the DCF standard names it: 100CANON
BACKUP_GRACE = int(os.environ.get("FUJI_IMPORT_BACKUP_GRACE", 86400))  # warn if a backup takes longer to upload
NO_PHOTOS_SEEN = HOME_DIR / "no-photos-seen"    # "disk4 0x10005485b" per card inserted that was found to hold no
                                                # photos (or isn't a card): told once, then agent.sh leaves it alone
# What a card reader calls itself (diskutil's MediaName): a USB stick formatted FAT is not told it has no photos.
CARD_HINT = re.compile(r"\b(sd|sdhc|sdxc|microsd|cf|cfexpress|card|reader|camera)\b", re.I)
CARD_BUSES = {"Secure Digital"} | set(filter(None, os.environ.get("FUJI_IMPORT_CARD_BUSES", "").split(",")))  # + tests
# Settings the person changes in Fuji Import's window (fuji_import.py --set). A run that saves the config for another
# reason (the folder moved) keeps whatever the file has for them, so a change made meanwhile is never undone.
SETTINGS = ("eject_when_done", "eject_when_copied", "after_import", "status_window")
EJECT_CHOICES = {"copied": (True, True), "safe": (True, False), "never": (False, True)}
STATUS_WINDOW = ("show", "hide")   # the progress window (and with it the live activity) while importing; shown by default
AFTER_IMPORT = ("button", "open", "none")   # Review Photos button (default), open Fuji Keep at once, or nothing
CULL_APP = "Fuji Keep"
CULL_BUNDLE_ID = "local.fuji-cull"   # unchanged by the rename, and what finds the app whatever its file is called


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


@contextmanager
def status_db():
    """status.json, locked for read-modify-write. Entries older than two days are dropped."""
    with (HOME_DIR / "status.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            data = json.loads(STATUS.read_text())
        except (OSError, ValueError):
            data = {}
        data.setdefault("cards", {})
        data["cards"] = {k: v for k, v in data["cards"].items() if time.time() - v.get("updated", 0) < 2 * 86400}
        yield data
        tmp = STATUS.with_name(STATUS.name + ".tmp")     # no fsync: a picture of now, rewritten constantly
        tmp.write_text(json.dumps(data, ensure_ascii=False) + "\n")
        os.replace(tmp, STATUS)


def status_set(rec, phase, title="", detail="", note=None, drive=None, unless=()):
    """The window's and live activity's picture of a card: the same words as its notification. Never raises (a
    window must not stop an import). phase: inserted | copying | uploading | safe | uploaded | problem. "safe" comes
    only from notify() with kind \"safe\" (unless the call says otherwise) or an explicit phase=\"safe\", i.e. from the
    code that sends the safe notification (announce_safe, retry_eject), never from a count. "uploaded" is the
    verdict for a card that is out of the reader: fully uploaded, but not called safe to format.
    note: the part of detail the window shows under the headline, when the rest of detail only repeats what its copy
    and upload rows already show (counts); "" for nothing. drive: the cloud drive's name, for the upload row. Neither
    changes what the card's state says.
    unless: phases that this write gives way to, decided under the lock (another run may have just written one);
    returns False then, and True otherwise."""
    try:
        with status_db() as data:
            old = data["cards"].get(rec["id"], {})
            if old.get("phase") in unless:
                return False
            began = phase == "copying" and old.get("phase") not in ("inserted", "waiting", "copying")
            e = {} if began else dict(old)      # a new import starts its numbers from zero
            e.update(name=card_name(rec), phase=phase, title=title, detail=detail, updated=time.time())
            if began or phase == "inserted" or "session" not in e:      # a card put in, or an import: a new activity
                e["session"] = f"{rec['id']}@{time.time_ns()}"
            e.pop("note", None)
            if note is not None:
                e["note"] = note
            if drive:
                e["drive"] = drive
            if phase == "inserted":
                e.update(title="", detail="")
            if phase == "copying":      # numbers of an earlier import must not flash before this one's first
                for k in ("copied", "copy_total", "uploaded", "upload_total"):
                    e.pop(k, None)
            data["cards"][rec["id"]] = e
    except Exception as ex:     # OSError, a damaged file, a card record without a size
        log(f"status not written: {ex}")
    return True


def status_count(rec, drive=None, only_phase=None, **counts):
    """Progress numbers for the window's rows and the ring (copied, copy_total, uploaded, upload_total), and the cloud
    drive's name for the upload row. Only numbers: this never changes what a card's state says, so a full bar is never
    taken for \"safe\"."""
    try:
        with status_db() as data:
            e = data["cards"].get(rec["id"])
            if e is not None and only_phase in (None, e.get("phase")):
                e.update({k: int(v) for k, v in counts.items() if k in ("copied", "copy_total", "uploaded", "upload_total")})
                if drive:
                    e["drive"] = str(drive)
                e["updated"] = time.time()
            for w in data["cards"].values():    # a card in line is still in line while this one is copied
                if w.get("phase") == "waiting":
                    w["updated"] = time.time()
    except Exception as ex:
        log(f"status not written: {ex}")


def status_left(rec, left):
    """Files of a card still waiting for their upload, for the ring. Only while the card is shown as uploading."""
    try:
        with status_db() as data:
            e = data["cards"].get(rec["id"])
            if e is not None and e.get("phase") == "uploading":
                total = max(e.get("upload_total", 0), left)
                e.update(upload_total=total, uploaded=total - left)
                e["updated"] = time.time()
    except Exception as ex:
        log(f"status not written: {ex}")


def notify(headline, detail="", kind="start", card=None, actions=(), phase=None, note=None, drive=None,
           status_unless=()):
    """Show where things stand. Each card has one notification that is updated in place (grouped per card).
    kind: start (banner), progress (silent update), safe (banner + sound), problem (an alert that stays until it is
    closed, because a missed problem must not lead to a formatted card; the card's notification is only updated
    quietly, so the problem is not shown twice).
    actions: buttons, as "review=<folder>" (Review Photos, opens Fuji Keep there) or "eject=<card id>" (Eject Card).
    An older Fuji Import.app ignores them; the plain fallback has none.
    note, drive: for the progress window only (see status_set); the notification always gets the whole detail.
    status_unless: phases that make this give way altogether (see status_set); no notification then either."""
    problem = kind == "problem"
    if card:
        phase = phase or ("problem" if problem else "safe" if kind == "safe" else "copying" if headline.startswith("📥")
                          else "uploading" if headline.startswith("☁️") else None)
        if phase and status_set(card, phase, headline.lstrip("📥☁️✅⚠️⏳ "), detail, note, drive, status_unless) is False:
            return      # another run has written a later word for this card: neither a picture nor a banner
    log(("PROBLEM: " if problem else "") + headline + (f". {detail}" if detail else "")
        + (f" [{', '.join(a.split('=')[0] for a in actions)}]" if actions else ""))
    if QUIET:
        return
    key = f"card-{card['id']}" if card else "general"
    # In the app's notification the words carry the state; the plain fallback keeps the headline's emoji.
    title = headline.lstrip("📥☁️✅⚠️⏳ ")
    sent = False
    if NOTIFIER.exists():
        try:
            sent = subprocess.run([str(NOTIFIER), "notify", key, key, "progress" if problem else kind, title, detail,
                                   *actions],
                                  capture_output=True, timeout=90).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            pass
    if not sent and not problem:    # notifications not allowed for the app, or app missing: a plain notification
        sound = ' sound name "Glass"' if kind == "safe" else ""
        osascript("on run a", 'display notification (item 2 of a) with title "Fuji Import" subtitle (item 1 of a)'
                  + sound, "end run", args=[headline, detail])
    if problem:
        alert(headline.lstrip("⚠️ "), detail)


# Set for the app's alert and choose-folder commands. An older Fuji Import.app (this script updated, the app not, e.g.
# an install.sh that stopped at the app's build) doesn't know them and runs this script instead: main() then exits 70
# at once, so the AppleScript fallback shows the alert or the chooser, rather than a second run that could lose the
# alert or tell "Everything is uploaded" after a problem.
HELPER_ENV = dict(os.environ, FUJI_IMPORT_HELPER="1")


def alert(title, detail):
    """A warning alert that stays until it is closed: in Fuji Import's own name and icon when the app is there, else
    (or if the app fails) from AppleScript, as before. Doesn't wait for it to be closed."""
    fallback = ('osascript -e "on run a" -e "display alert (item 1 of a) message (item 2 of a) as warning" '
                '-e "end run" "$1" "$2"')
    subprocess.Popen(["/bin/sh", "-c", f'"$0" alert "$1" "$2" || {fallback}', str(NOTIFIER), title, detail],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=HELPER_ENV)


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
    try:
        os.replace(tmp, path)
    except OSError:     # e.g. the target is locked in Nextcloud: leave no stray .tmp next to it
        tmp.unlink(missing_ok=True)
        raise


def write_new(path, text):
    """Create a file inside the Nextcloud folder, never replacing one. A file that already exists there can be locked
    on the server (e.g. after being opened in the web editor), which leaves changes to it stuck for good."""
    with path.open("x") as f:
        f.write(text)
    fsync_file(path)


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
            try:
                fcntl.fcntl(fi.fileno(), F_NOCACHE, 1)  # read from the card itself, not the RAM cache
            except OSError:                             # (macOS only; tests also run elsewhere)
                pass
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
    return src_hash == digest(dst, nocache=False)     # an evicted file is downloaded to be sure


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
            try:
                with tmp.open("rb") as fi, dst.open("xb") as fo:    # "x": fails if dst appeared meanwhile
                    shutil.copyfileobj(fi, fo, CHUNK)
            except FileExistsError:
                continue
            shutil.copystat(tmp, dst)
            tmp.unlink()
        fsync_file(dst)
        if digest(dst, nocache=False) != src_hash:
            dst.unlink()                        # written just now by us, and wrong: never leave it as the photo
            raise OSError(f"copy in destination does not match: {dst}")
        return dst, True


# ---------------------------------------------------------------- config & state

def load_config():
    return json.loads(CONFIG.read_text())


@contextmanager
def config_lock():
    with (HOME_DIR / "config.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def save_config(cfg):
    with config_lock():
        try:
            current = load_config()
        except (OSError, ValueError):
            current = {}
        for k in SETTINGS:      # changed in the window since this run read the config: the file's value stays
            if k in current:
                cfg[k] = current[k]
        write_atomically(CONFIG, json.dumps(cfg, indent=2, ensure_ascii=False) + "\n")
    backup_state(cfg)


def eject_choice(cfg):
    """copied: eject once every file is copied here and checked; safe: only once it is safe to format; never."""
    if not cfg.get("eject_when_done"):
        return "never"
    return "copied" if cfg.get("eject_when_copied", True) else "safe"


def after_import(cfg):
    v = cfg.get("after_import")
    return v if v in AFTER_IMPORT else "button"


def status_window(cfg):
    v = cfg.get("status_window")
    return v if v in STATUS_WINDOW else "show"


def change_setting(name, value):
    """fuji_import.py --set eject=copied|safe|never or after_import=button|open|none (Fuji Import's window)."""
    if not (name == "eject" and value in EJECT_CHOICES or name == "after_import" and value in AFTER_IMPORT
            or name == "status_window" and value in STATUS_WINDOW):
        raise ValueError(f"unknown setting {name}={value}")
    with config_lock():
        cfg = load_config()
        if name == "eject":
            cfg["eject_when_done"], cfg["eject_when_copied"] = EJECT_CHOICES[value]
        else:
            cfg[name] = value
        write_atomically(CONFIG, json.dumps(cfg, indent=2, ensure_ascii=False) + "\n")
    log(f"Setting changed: {name} = {value}")
    backup_state(cfg)


def cloud_root(path):
    """The top folder of the cloud drive holding path: ~/Library/CloudStorage/<provider> (Nextcloud, Dropbox, Google
    Drive, OneDrive…) or iCloud Drive (~/Library/Mobile Documents/com~apple~CloudDocs). None outside a cloud drive."""
    parts = Path(path).parts
    for top in ("CloudStorage", "Mobile Documents"):
        if top in parts:
            return Path(*parts[:parts.index(top) + 2])
    return None


def drive_name(root):
    """What the user calls the cloud drive at root: "Nextcloud" for CloudStorage/Nextcloud-host, "iCloud Drive"…"""
    if root.parent.name == "Mobile Documents":
        return "iCloud Drive"
    name = root.name.split("-")[0]
    return {"GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox"}.get(name, name or "Your cloud drive")


def drive_label(path):
    """The cloud drive holding path by name ("Nextcloud", "iCloud Drive"…), for a message; "your cloud drive" if
    path is in none (a backup folder set by hand)."""
    root = cloud_root(path)
    return drive_name(root) if root else "your cloud drive"


def drive_of(cfg):
    """The cloud drive the photos go to, by name, for a message."""
    return drive_label(cfg["destination"]) if cfg and cfg.get("destination") else "your cloud drive"


def backup_dir(cfg):
    d = cfg.get("backup_dir")
    return Path(d).expanduser() if d else None


def latest_backup(folder):
    """Newest readable backup in folder, as (path, data). Unreadable or half-written ones are skipped."""
    for path in sorted(folder.glob("backup-*.json"), reverse=True):
        try:
            data = json.loads(path.read_text())
            if isinstance(data["config"], dict) and isinstance(data["imported"], list):
                return path, data
        except (OSError, ValueError, KeyError, TypeError):
            continue
    return None, None


def read_ledger(cfg):
    seen = set(LEDGER.read_text().splitlines()) if LEDGER.exists() else set()
    b = backup_dir(cfg)
    if b:
        data = latest_backup(b)[1]
        if data:
            seen |= set(data["imported"])
        try:
            seen |= set((b / "imported.txt").read_text().splitlines())     # backups made by earlier versions
        except OSError:
            pass
    seen.discard("")
    return seen


def read_confirmed(cfg):
    """Keys seen uploaded, by this Mac or (through the backup) another. Imported is not enough: a history restored
    from the backup, or a crash between copy and record, says nothing about the server."""
    keys = set(CONFIRMED.read_text().splitlines()) if CONFIRMED.exists() else set()
    b = backup_dir(cfg)
    if b:
        data = latest_backup(b)[1]
        if data:
            keys |= set(data.get("confirmed", []))
    keys.discard("")
    return keys


def stamp_age(path):
    """Time of the last change to path, or 0 if it doesn't exist."""
    try:
        return path.stat().st_mtime
    except OSError:
        return 0


def confirm(keys):
    for k in keys:
        append_durably(CONFIRMED, k)


def load_checks():
    try:
        return json.loads(CHECKS.read_text())
    except (OSError, ValueError):
        return {}


def save_checks(checks):
    write_atomically(CHECKS, json.dumps(checks, indent=1, ensure_ascii=False, sort_keys=True) + "\n")


def migrate_state():
    """Versions before the confirmed list took "imported here and no longer waiting" as uploaded. Carry that over
    once, from this Mac's own history only, and move the per-card "please check" lists to the per-file one."""
    if CONFIRMED.exists():
        return
    waiting = waiting_keys()
    checks = load_checks()
    if CARDS.exists():
        with card_db() as data:
            for rec in data["cards"].values():
                for k in rec.pop("unconfirmed", []):
                    checks[k] = "moved, deleted or changed before the upload was confirmed"
    own = set(LEDGER.read_text().splitlines()) if LEDGER.exists() else set()
    seed = sorted(k for k in own if k and not k.startswith("sha|") and k not in waiting and k not in checks)
    if checks:
        save_checks(checks)
    write_atomically(CONFIRMED, "".join(k + "\n" for k in seed))
    if seed:
        log(f"{len(seed)} earlier imports recorded as uploaded")


README = """# Fuji Import

This folder holds the **settings and import history** of the Fuji Import app. **It does not contain your photos.**

Your photos are saved in the folder you chose for them. When this file was created, that was **{photos}**.

The `backup-….json` files are used to continue where you left off on a new Mac.
Please do not edit, rename or delete them.
"""


def backup_state(cfg):
    """Keep config and history next to the photos, so a new Mac can pick up where this one stopped.
    Each change is saved as a new dated file; earlier ones are never rewritten."""
    b = backup_dir(cfg)
    if not b:
        return
    try:
        b.mkdir(parents=True, exist_ok=True)
        portable = dict(cfg)
        root = cloud_root(cfg["destination"])
        if root:
            portable["destination_relative"] = str(Path(cfg["destination"]).relative_to(root))
        if not (b / "README.md").exists():
            write_new(b / "README.md", README.format(photos=portable.get("destination_relative", cfg["destination"])))
        data = {"config": portable, "imported": sorted(read_ledger(cfg)), "confirmed": sorted(read_confirmed(cfg))}
        if latest_backup(b)[1] != data:
            now = time.time()
            path = b / f"backup-{time.strftime('%Y%m%d-%H%M%S', time.localtime(now))}-{int(now * 1000) % 1000:03d}.json"
            write_new(path, json.dumps(data, indent=1, ensure_ascii=False) + "\n")
            waiting = load_backup_pending() or {"since": now, "warned": 0}   # a newer backup doesn't reset the clock
            write_atomically(BACKUP_PENDING, json.dumps({**waiting, "path": str(path)}) + "\n")
    except OSError as e:
        log(f"Could not back up state to {b}: {e}")
        flag = HOME_DIR / "backup-failed"
        if not flag.exists():   # warn once, not on every run, until a backup works again
            flag.touch()
            notify("⚠️ Settings not backed up", "Your photos aren't affected. Check that the "
                   f"{b.name} folder is available in {drive_label(b)}.")
    else:
        (HOME_DIR / "backup-failed").unlink(missing_ok=True)


def load_backup_pending():
    try:
        return json.loads(BACKUP_PENDING.read_text())
    except (OSError, ValueError):
        return None


def check_backup():
    """Writing a backup on this Mac is not enough: follow it until the server has it, and say so if it doesn't."""
    waiting = load_backup_pending()
    if not waiting:
        return
    status = upload_status([waiting["path"]]).get(waiting["path"], "unknown")
    if status in ("uploaded", "local", "missing"):
        BACKUP_PENDING.unlink(missing_ok=True)
        return
    age = time.time() - waiting["since"]
    if age >= BACKUP_GRACE and time.time() - waiting["warned"] >= 86400:
        waiting["warned"] = time.time()
        write_atomically(BACKUP_PENDING, json.dumps(waiting) + "\n")
        drive = drive_label(waiting["path"])
        notify(f"⚠️ Settings backup hasn't reached {drive}", f"Waiting for {hours(age)}. Your photos aren't affected. "
               f"Check that {drive} is running and shows no errors.", "problem")


def choose_folder(cfg, why="Choose a folder for your photos."):
    # The Open panel in Fuji Import's own name when the app is there (exit 1: cancelled); AppleScript's otherwise.
    r = None
    if NOTIFIER.exists():
        try:
            r = subprocess.run([str(NOTIFIER), "choose-folder", why], capture_output=True, text=True, env=HELPER_ENV)
        except OSError:
            r = None
        if r and r.returncode not in (0, 1):
            r = None
    if r is None:
        r = subprocess.run(["osascript", "-e", "on run a", "-e", "POSIX path of (choose folder with prompt (item 1 of a))",
                            "-e", "end run", why], capture_output=True, text=True)
    if r.returncode or not r.stdout.strip():
        return None
    path = Path(r.stdout.strip().rstrip("/"))
    cfg.update(destination=str(path), destination_inode=path.stat().st_ino)
    save_config(cfg)
    log(f"Destination set to {path}")
    return path


def find_moved(cfg):
    """The destination folder, renamed or moved within the cloud drive: found again by inode, without asking."""
    path, inode = Path(cfg["destination"]).expanduser(), cfg.get("destination_inode")
    root = cloud_root(path)
    if not (inode and root and root.is_dir()):
        return None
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
    return None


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
        drive = drive_name(root)
        notify(f"⚠️ {drive} is unavailable", f"Can't find the {root.name} folder. Make sure {drive} is running and "
               "signed in. Nothing was imported, and your card wasn't changed.", "problem")
        return None
    return find_moved(cfg) or choose_folder(cfg, f"Can't find the folder “{path.name}”. Choose a folder for your photos.")


# ---------------------------------------------------------------- cards
#
# The camera's format menu only says "Slot 1" / "Slot 2", and every card from the same camera has the same
# volume name. So a card is described by what can be checked on the camera itself: its capacity, its frame
# numbers as shown in playback (100-0699 → 101-1120) and the time of its last shot.
# A card's "safe to format" state is derived from the files actually on it, so new photos make it unsafe again.

def parse_mounts(text):
    """mount's output on macOS -> {mount point: file system}."""
    found = (re.match(r"\S+ on (.+) \(([^,)]+)", line) for line in text.splitlines())
    return {m.group(1): m.group(2) for m in found if m}


def filesystem(vol):
    try:
        out = subprocess.run(["/sbin/mount"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    return parse_mounts(out).get(os.path.realpath(vol))     # mount lists real paths (/private/var/…)


def removable(vol):
    """A card, in a built-in or USB reader, or a camera connected by USB; not an external SSD or hard disk, which
    can also be exFAT. diskutil reports RemovableMedia for card media."""
    info = volume_info(vol)
    return bool(info.get("RemovableMedia") or info.get("Removable"))


def video_only_layout(vol):
    """Camera video folders (Sony XAVC or MP4, AVCHD), as a camera used only for video can leave a card."""
    return any(find_dir(vol, d[:2]) for d in MEDIA_DIRS[1:])


def dcim_like(name):
    return "DCIM" in name.upper().replace(" ", "")


def media_roots(card):
    """Where a card keeps its media: DCIM, and any other top-level folder named like it (a Kodak Charmera also has
    SPIDCIM, or SPI DCIM on other firmware; found by name, case and spaces aside), then the video folders of cameras
    that keep clips outside DCIM (Sony XAVC and MP4, AVCHD)."""
    card = Path(card)
    try:
        roots = sorted(d for d in card.iterdir() if d.is_dir() and not d.name.startswith(".") and dcim_like(d.name))
    except OSError:
        return []
    for d in MEDIA_DIRS[1:]:
        found = find_dir(card, d)                   # one unreadable video folder must not hide the photos
        if found:
            roots.append(found)
    return roots


def find_dir(base, parts):
    """base/parts, each folder matched by name without regard to case (a card read on a case-sensitive disk)."""
    try:
        for part in parts:
            base = next((c for c in Path(base).iterdir() if c.is_dir() and c.name.upper() == part), None)
            if base is None:
                return None
        return base
    except OSError:
        return None


def flat_media(dcim):
    """Pictures lying straight in DCIM, with no camera folder: toy and keychain cameras (Kodak Charmera, many
    action cams) write PICT0001.jpg and MOVI0002.avi there."""
    return any(f.is_file() and not f.name.startswith(".") and f.suffix.lower().lstrip(".") in DEFAULT_EXTENSIONS
               for f in dcim.iterdir())


def cards():
    for vol in sorted(VOLUMES.iterdir()):
        dcim = vol / "DCIM"
        try:
            if vol.is_symlink():
                continue
            if not dcim.is_dir():
                # Video only (Sony XAVC or AVCHD folders, no DCIM): the same checks as other makes' cards.
                if video_only_layout(vol) and filesystem(vol) in CARD_FILESYSTEMS and removable(vol):
                    yield vol
                continue
            subdirs = [d for d in dcim.iterdir() if d.is_dir()]
            # Fujifilm folders are named 100_FUJI etc.; also accept renamed folders that contain RAF files.
            if any(d.name.upper().endswith("FUJI") for d in subdirs) or \
               any(f.suffix.upper() == ".RAF" for d in subdirs for f in d.iterdir()):
                yield vol
            # Other makes: a camera folder (100CANON, 100MSDCF…) on a card formatted by a camera. A Mac disk holding
            # a copy of an old card (APFS, HFS+) is not a card.
            # A DCIM that is empty or has no camera folder (a camera used only for video) counts when video folders
            # are there.
            elif (any(DCF_FOLDER.match(d.name) for d in subdirs) or video_only_layout(vol)) \
                    and filesystem(vol) in CARD_FILESYSTEMS and removable(vol):
                yield vol
            # Cameras that write straight into DCIM: same safeguards, and a media file must be there.
            elif flat_media(dcim) and filesystem(vol) in CARD_FILESYSTEMS and removable(vol):
                yield vol
        except OSError as e:
            log(f"Cannot read {vol}: {e}")


def in_media_dir(rel_parts):
    """Whether a file (its path on the card, as parts) is in a folder whose media is imported."""
    return bool(rel_parts) and (dcim_like(rel_parts[0]) and len(rel_parts) > 1
                                or any(tuple(p.upper() for p in rel_parts[:len(d)]) == d for d in MEDIA_DIRS[1:]))


def card_files(card, cfg):
    exts = {e.lower() for e in cfg["extensions"]}
    for root in media_roots(card):
        for src in sorted(root.rglob("*")):
            if src.is_file() and not src.name.startswith(".") and src.suffix.lower().lstrip(".") in exts:
                s = src.stat()
                yield src, f"{src.name}|{s.st_size}|{int(s.st_mtime)}", s


def skipped_files(card, cfg):
    """Files on the card that are not imported: outside DCIM and the camera video folders, or of a type not in the
    settings or unknown.
    Fails closed: only hidden files and known camera housekeeping files are left out."""
    exts = {e.lower() for e in cfg["extensions"]}
    found = []
    for base, dirs, names in os.walk(card):
        dirs[:] = sorted(d for d in dirs if not d.startswith(".") and d != "System Volume Information")
        parts = Path(base).relative_to(card).parts
        thumbs = THUMBNAIL_DIRS.get(tuple(p.upper() for p in parts), set())
        for n in sorted(names):
            ext = Path(n).suffix.lower().lstrip(".")
            if not n.startswith(".") and ext not in HOUSEKEEPING and ext not in thumbs \
                    and not (in_media_dir(parts + (n,)) and ext in exts):
                found.append(str(Path(base, n).relative_to(card)))
    return found


def recognise(card, cfg):
    """A file's time on the card is not fixed: FAT stores local time, so a clock change can shift it. Each imported
    file therefore also has a "sha|name|size|mtime|checksum" line in the history. A file with a known name and size
    but another time is read and compared: same content means already imported, so a photo you deleted since does not
    come back. Files imported before checksums were recorded get theirs here, once."""
    seen = read_ledger(cfg)
    hashed, known = set(), {}
    for line in seen:
        if line.startswith("sha|"):
            _, name, size, mtime, h = line.split("|")
            key = f"{name}|{size}|{mtime}"
            hashed.add(key)
            known.setdefault((name, size), {})[h] = key
    added, renamed = False, {}
    for src, key, s in card_files(card, cfg):
        same = known.get((src.name, str(s.st_size)))
        if key in hashed or (key not in seen and not same):
            continue
        try:
            h = digest(src)
        except OSError as e:
            log(f"Cannot read {src}: {e}")      # stays unrecognised: the import will try it and report
            continue
        if key not in seen:
            if h not in same:
                continue                        # same name and size, different photo: import it
            renamed[same[h]] = key
            append_durably(LEDGER, key)
            log(f"{src.name}: already imported, only its time differs")
        append_durably(LEDGER, f"sha|{key}|{h}")
        added = True
    if renamed:     # a waiting upload, a confirmation or a "please check" follows the file to its new key
        batches = load_pending()
        for b in batches:
            b["keys"] = {p: renamed.get(k, k) for p, k in b.get("keys", {}).items()}
        save_pending(batches)
        confirmed = read_confirmed(cfg)
        confirm(renamed[k] for k in renamed if k in confirmed)
        checks = load_checks()
        if any(k in checks for k in renamed):
            checks.update({renamed[k]: checks[k] for k in renamed if k in checks})
            save_checks(checks)
    if added:
        backup_state(cfg)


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


def insertion_id(disk):
    """IORegistry entry ID of the card's disk: new each time a card is inserted, so a re-insertion is always seen."""
    try:
        nodes = plistlib.loads(subprocess.run(["ioreg", "-a", "-r", "-c", "IOMedia", "-k", "BSD Name"],
                                              capture_output=True, timeout=30).stdout)
    except Exception:
        return None
    for n in nodes if isinstance(nodes, list) else [nodes]:
        if n.get("BSD Name") == disk:
            return n.get("IORegistryEntryID")
    return None


def volume_info(card):
    try:
        return plistlib.loads(subprocess.run(["diskutil", "info", "-plist", str(card)], capture_output=True).stdout)
    except Exception:
        return {}


def first_file_id(entry):
    """name|size|h<checksum of its first MiB>. Not its time, which shifts with the clock (see recognise); the start
    of the file (its EXIF: date, shutter count) tells apart two cards whose first photos share a name and size."""
    src, key, _ = entry
    h = hashlib.sha256()
    try:
        with src.open("rb") as f:
            h.update(f.read(1 << 20))
    except OSError:
        pass
    return "|".join(key.split("|")[:2]) + "|h" + h.hexdigest()[:16]


def card_info(card, cfg):
    """Identity and a camera-checkable description of the card. Reads only file metadata."""
    info = volume_info(card)
    total = shutil.disk_usage(card).total
    files = list(card_files(card, cfg))
    skipped = skipped_files(card, cfg)
    # What to check in the camera's playback: the last photo in DCIM, or for a card with only video, the last clip.
    def top(f, n=1):
        return tuple(p.upper() for p in f[0].relative_to(card).parts[:n])
    def in_dcim(f):
        return dcim_like(top(f)[0])
    shown = [f for f in files if in_dcim(f)] or \
        [f for f in files if top(f, 3) != ("PRIVATE", "M4ROOT", "SUB")]       # proxies are not in playback
    clips = bool(shown) and not in_dcim(shown[0])
    frames = sorted({(src.parent.name, src.stem): src for src, _, _ in shown}.items())
    # Photos and clips on one card: the last clip too, since a clip taken later doesn't change the last photo (and
    # many cameras play back stills and video apart).
    video = [] if clips else [f for f in files if not in_dcim(f) and top(f, 3) != ("PRIVATE", "M4ROOT", "SUB")]
    last_clip = max(video, key=lambda f: (f[2].st_mtime, f[0].name), default=None)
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
        cid = f"{card.name}|{total}|{first_file_id(files[0]) if files else 'empty|' + (skipped[0] if skipped else '')}"
    return {
        "id": cid,
        "hw": hw,                                       # does not change when formatted
        "insertion": insertion_id(disk) if disk else None,
        "volume": card.name, "capacity": total, "photos": len(frames),
        "first": frame(frames[0][1]) if frames else None, "last": frame(frames[-1][1]) if frames else None,
        "last_shot": max((s.st_mtime for _, _, s in shown), default=None),
        "clips": clips,                                 # only video on it: first/last are clip names
        "last_clip": frame(last_clip[0]) if last_clip else None,     # photos and video: the newest clip
        "last_clip_shot": last_clip[2].st_mtime if last_clip else None,
        "keys": [k for _, k, _ in files],
        "skipped": skipped,
    }


@contextmanager
def card_db():
    """cards.json, locked for read-modify-write."""
    with (HOME_DIR / "cards.lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        data = json.loads(CARDS.read_text()) if CARDS.exists() else {}
        data.setdefault("cards", {})
        yield data
        write_atomically(CARDS, json.dumps(data, indent=1, ensure_ascii=False) + "\n")


def adopt_old_id(data, cid):
    """Before, a card with no serial was known by its first file's name, size and time, so a clock change made it a
    new card. Carry such records, and the waiting uploads that point to them, over to the id without the time."""
    base = cid.rsplit("|h", 1)[0]
    if base == cid:                     # a serial or volume ID: never had a time in it
        return
    old = [c for c in data["cards"] if c.startswith(base + "|") and c[len(base) + 1:].isdigit()]
    if not old or cid in data["cards"]:
        return
    recs = sorted((data["cards"].pop(c) for c in old), key=lambda r: r.get("seen", 0))
    data["cards"][cid] = {**recs[-1], "id": cid}
    batches = load_pending()
    if any(b["card"] in old for b in batches):
        for b in batches:
            b["card"] = cid if b["card"] in old else b["card"]
        save_pending(batches)


def read_cards():
    return json.loads(CARDS.read_text()).get("cards", {}) if CARDS.exists() else {}


def tidy_cards():
    with card_db() as data:
        for cid in [c for c in data["cards"] if not c.strip("0-")]:
            del data["cards"][cid]          # blank Fujifilm volume ID used by an earlier version; rebuilt on scan
        for rec in data["cards"].values():
            rec.pop("importing", None)      # left over from a crash; we hold the import lock


def files(n):
    return "1 file" if n == 1 else f"{n} files"


def hours(seconds):
    n = round(seconds / 3600)
    return "1 hour" if n == 1 else f"{n} hours"


def card_name(rec):
    n = rec["capacity"]
    return f"{n / 1e9:.0f} GB card" if n >= 10e9 else f"{n / 1e9:.1f} GB card"


def last_photo(rec):
    """What to compare with the camera's playback before formatting (several cards can have the same size)."""
    if not rec["photos"]:
        return "No photos on the card."
    shot = time.strftime("%-d %b %H:%M", time.localtime(rec["last_shot"]))
    out = f"Last {'clip' if rec.get('clips') else 'photo'}: {rec['last']}, {shot}."
    if rec.get("last_clip"):
        out += f" Last clip: {rec['last_clip']}, {time.strftime('%-d %b %H:%M', time.localtime(rec['last_clip_shot']))}."
    return out


EJECT_TRIES = 4                                                     # Spotlight or a viewer often lets go in seconds
EJECT_WAIT = float(os.environ.get("FUJI_IMPORT_EJECT_WAIT", 5))     # seconds between tries
LOCKED = "locked"       # eject(): not tried, the screen is locked

# Who usually holds a card, in words; anything else is named by its process name.
HOLDERS = {"mds": "Spotlight", "mds_stores": "Spotlight", "mdworker": "Spotlight", "mdworker_shared": "Spotlight",
           "Photos": "Photos", "photolibraryd": "Photos", "Image Capture": "Image Capture",
           "ptpcamerad": "Image Capture", "Finder": "the Finder", "QuickLookUIService": "Quick Look"}


def screen_locked():
    """Whether the Mac's screen is locked. macOS refuses to unmount a card while it is (loginwindow dissents), so
    ejecting waits for the unlock instead of failing at night."""
    if os.environ.get("FUJI_IMPORT_LOCKED") is not None:      # tests
        return os.environ["FUJI_IMPORT_LOCKED"] == "1"
    try:
        out = subprocess.run(["ioreg", "-n", "Root", "-d1", "-a"], capture_output=True, timeout=10).stdout
        users = plistlib.loads(out).get("IOConsoleUsers", [])
    except (OSError, ValueError, subprocess.TimeoutExpired, plistlib.InvalidFileException):
        return False
    return any(u.get("CGSSessionScreenIsLocked") for u in users if u.get("kCGSSessionOnConsoleKey"))


def eject_holder(message):
    """Why diskutil couldn't eject, in words, from its "dissented by PID 123 (path)"; None if it doesn't say."""
    m = re.search(r"dissented by PID (\d+)(?: \(([^)]*)\))?", message or "")
    if not m:
        return None
    name = Path(m.group(2)).name if m.group(2) else ""
    if not name:
        try:
            name = subprocess.run(["ps", "-p", m.group(1), "-o", "comm="], capture_output=True,
                                  text=True).stdout.strip().rsplit("/", 1)[-1]
        except OSError:
            name = ""
    if name in ("loginwindow", "kernel", ""):
        return "macOS refused to release it"
    return f"{HOLDERS.get(name, name)} is using it"


CHANGED = "changed"     # mounted(), eject(): the card is in, but not as it was scanned (photos taken since)


def mounted(rec, cfg):
    """None if the card is not mounted (its mount point may hold another card with the same volume name, so the id
    is checked). CHANGED if it is, but what is on it differs from the scan its state was worked out from: taken
    out, photos taken, and put back while this run waited on uploads. It must then be imported again, and nothing
    may be said about it from the old scan. True if it is in, as scanned."""
    mount = Path(rec.get("mount", ""))
    try:
        if not rec.get("mount") or not media_roots(mount):
            return None
        info = card_info(mount, cfg)
    except OSError:
        return None
    if info["id"] != rec["id"]:
        return None
    if info["keys"] != rec.get("keys") or info["skipped"] != rec.get("skipped"):
        return CHANGED
    return True


def inserted(rec, cfg):
    return mounted(rec, cfg) is True


def rescan_needed(card, cfg):
    """A mounted card unknown to the records, or whose contents differ from its last scan."""
    try:
        info = card_info(card, cfg)
    except OSError:
        return False
    rec = read_cards().get(info["id"])
    return rec is None or rec.get("keys") != info["keys"] or rec.get("skipped") != info["skipped"]


def eject(rec, cfg, tries=EJECT_TRIES, still=None):
    """Eject a card that is copied or safe to format, if it is still inserted, trying again for a while if something
    holds it. Returns None when the card is no longer there, True when it was ejected, LOCKED when the screen is
    locked (it is ejected on a later run, after the unlock), or why it couldn't be ("" when diskutil didn't say).
    still: whether the card is still the one meant (default: mounted(), by what is on it)."""
    mount = Path(rec.get("mount", ""))

    def inserted_():
        return still() if still else mounted(rec, cfg)

    there = inserted_()
    if there is not True:
        return there
    if screen_locked():
        log(f"Not ejecting {mount} yet: the screen is locked")
        return LOCKED
    message = ""
    for attempt in range(tries):
        if attempt:
            time.sleep(EJECT_WAIT)
            there = inserted_()
            if there is not True:       # ejected by hand meanwhile, or swapped for a changed card
                log(f"{mount} was ejected meanwhile" if there is None else f"{mount} changed meanwhile")
                return there
        r = subprocess.run(["diskutil", "eject", str(mount)], capture_output=True, text=True)
        if not r.returncode:
            log(f"Ejected {mount}")
            return True
        message = (r.stderr or r.stdout).strip()
        log(f"Could not eject {mount} (try {attempt + 1} of {tries}): {message}")
    return eject_holder(message) or ""


KEPT_IN = "kept in"      # eject(): not tried, ejecting is turned off, and the card is still in


def when(t):
    return time.strftime("%-d %b at %H:%M", time.localtime(t))


def card_actions(rec, cfg, result=None):
    """Buttons on a card's notification. Review Photos once photos from it were copied (opens Fuji Keep on the
    folder; "after_import": "open" opens it at once instead, "none" offers nothing). Eject Card while the card is
    still in because ejecting is left to the person: the button ejects it, and never makes it safe to format."""
    acts = []
    if cfg and rec.get("review") and after_import(cfg) == "button":
        acts.append("review=" + rec["review"])
    if result == KEPT_IN:
        acts.append("eject=" + rec["id"])
    return acts


def announce_safe(rec, result, earlier=False, cfg=None, clicked=False):
    """The "safe to format" notification. A card that is still mounted says "not ejected" in the headline: "safe"
    must never be read as "pull it out now" while it is still in. Headlines are kept short (a banner shows its title
    on one line) and give the verdict first.

    result None: the card is not inserted. What is on it now can't be checked (photos may have been taken since it
    was imported), so the card is not called safe to format outright: the message says which photos are uploaded,
    what to check in the camera, and that inserting the card lets Fuji Import check.

    clicked: result is the Eject Card button's. Ejected, the notification is then updated quietly to a short "ejected",
    without a second banner: the card leaving is the answer to the click. A failure is still shown in full."""
    name = card_name(rec)
    if result == CHANGED:
        rec["eject_pending"] = False
        log(f"{name}: put back with other contents than when it was scanned; not saying it is safe, it will be "
            "imported again")
        return
    if result is None:
        rec["eject_pending"] = False
        n = len(rec.get("keys", []))
        def at(t):
            return time.strftime('%-d %b %H:%M', time.localtime(t))
        last = (f"its last {'clip' if rec.get('clips') else 'photo'} in the camera should still be {rec['last']}, "
                f"{at(rec['last_shot'])}" if rec.get("photos")
                else "it should still be empty in the camera")
        if rec.get("photos") and rec.get("last_clip"):
            last += f" and its last clip {rec['last_clip']}, {at(rec['last_clip_shot'])}"
        notify(f"✅ Your {name} is fully uploaded",
               f"All {files(n)} imported on {when(rec.get('seen', time.time()))} are on {drive_of(cfg)}. Format it "
               f"only if you haven't shot on it since: {last}. Not sure? Insert the card to check.",
               "safe", rec, card_actions(rec, cfg, result), phase="uploaded")     # not "safe": nobody can see the card
        return
    # earlier: nothing new on the card. Say what is known: it was uploaded, not that it is all still there.
    backed_up = (f"Every file was already on {drive_of(cfg)}. " if earlier
                 else f"Every file is on {drive_of(cfg)}. ")
    rec["eject_pending"] = result == LOCKED or isinstance(result, str) and result != KEPT_IN
    if result is True and clicked:
        notify(f"✅ {name} ejected, safe to format", "", "progress", rec, card_actions(rec, cfg, result), phase="safe")
    elif result is True:
        notify(f"✅ Your {name} is safe to format", "Ejected, you can take it out. " + backed_up
               + last_photo(rec), "safe", rec, card_actions(rec, cfg, result))
    elif result == LOCKED:
        notify(f"✅ {name} safe to format, not ejected", "Your Mac is locked. The card ejects within 5 minutes "
               "after you unlock it. " + backed_up + last_photo(rec), "safe", rec,
               card_actions(rec, cfg, result))
    elif isinstance(result, str) and result != KEPT_IN:
        why = f"Not ejected: {result}. " if result else "Not ejected: macOS refused. "
        notify(f"✅ {name} safe to format, not ejected", why + "Eject it in the Finder before you take "
               "it out. " + backed_up + last_photo(rec), "safe", rec, card_actions(rec, cfg, result))
    else:
        notify(f"✅ Your {name} is safe to format", backed_up + last_photo(rec), "safe", rec,
               card_actions(rec, cfg, result))


def can_come_out(rec, cfg):
    """Every file Fuji Import takes from the card is copied to this Mac and checked against the card (waiting for
    its upload here) or already confirmed on Nextcloud, and nothing on it needs the card again (a file Fuji Import
    doesn't import, a "please check"). Only then is the card ejected before its upload is done."""
    waiting, confirmed, checks = waiting_keys(), read_confirmed(cfg), load_checks()
    return (not rec.get("skipped") and not any(k in checks for k in rec["keys"])
            and all(k in waiting or k in confirmed for k in rec["keys"]))


def eject_when_copied(cfg):
    """Eject a card once it is copied (default), or only once it is safe to format ("eject_when_copied": false)."""
    return bool(cfg and cfg.get("eject_when_done") and cfg.get("eject_when_copied", True))


def announce_copied(rec, result, cfg=None, clicked=False):
    """Copied to this Mac, not yet uploaded: the card can be taken out, but must not be formatted. The headline
    starts with "Don't format", the part a banner can't cut off; whether it is ejected comes first in the body.
    The card is never called safe to format here.
    clicked: as in announce_safe, an eject from the Eject Card button updates the notification quietly to a short
    "ejected", which still says not to format it."""
    name, n, drive = card_name(rec), rec["count"], drive_of(cfg)
    left = f"{files(n)} still uploading to {drive}."
    if result == CHANGED:
        rec["eject_pending"] = False
        log(f"{name}: put back with other contents than when it was scanned; it will be imported again")
        return
    rec["eject_pending"] = result == LOCKED or isinstance(result, str) and result != KEPT_IN
    if result is True and clicked:
        notify(f"☁️ Don't format your {name} yet", "Ejected. " + left, "progress", rec,
               card_actions(rec, cfg, result), note="Ejected.", drive=drive)
    elif result is True:
        notify(f"☁️ Don't format your {name} yet", "Ejected, you can take it out. Every file is copied to this "
               "Mac and checked. " + left, "start", rec, card_actions(rec, cfg, result),
               note="Ejected, you can take it out.", drive=drive)
    elif result is None:
        notify(f"☁️ Don't format your {name} yet", "Every file is copied to this Mac and "
               "checked. " + left, "start", rec, card_actions(rec, cfg, result), note="", drive=drive)
    elif result == KEPT_IN:
        notify(f"☁️ Don't format your {name} yet", "Every file is copied to this Mac and "
               "checked, so you can eject the card and take it out. " + left, "start", rec,
               card_actions(rec, cfg, result), note="You can eject the card and take it out.", drive=drive)
    elif result == LOCKED:
        notify(f"☁️ Don't format your {name} yet", "Not ejected: your Mac is locked. The card ejects within "
               "5 minutes after you unlock it. " + left, "start", rec, card_actions(rec, cfg, result),
               note="Not ejected: your Mac is locked. The card ejects within 5 minutes after you unlock it.",
               drive=drive)
    else:
        why = f"Not ejected: {result}. " if result else "Not ejected: macOS refused. "
        notify(f"☁️ Don't format your {name} yet", why + "Eject it in the Finder before "
               "you take it out. " + left, "start", rec, card_actions(rec, cfg, result),
               note=why + "Eject it in the Finder before you take it out.", drive=drive)


def keep_eject_pending(rec):
    """Saves whether the card still waits to be ejected, for a notice given outside refresh_cards."""
    with card_db() as data:
        if rec["id"] in data["cards"]:
            data["cards"][rec["id"]]["eject_pending"] = bool(rec.get("eject_pending"))
            data["cards"][rec["id"]]["eject_asked"] = bool(rec.get("eject_pending") and rec.get("eject_asked"))


def retry_eject(rec, cfg):
    """A copied or safe card that couldn't be ejected earlier (locked screen, an app holding it): try once more,
    quietly, and update its notification when it goes. A card still uploading is told as copied, never as safe."""
    if rec["state"] != "safe" and not can_come_out(rec, cfg):
        rec["eject_pending"] = False    # something needs the card again (a "please check"): it stays in
        return
    result = eject(rec, cfg, tries=1)
    if result is None or result == CHANGED:     # taken out or ejected by hand; or changed: imported again
        rec["eject_pending"] = False
    elif result is True and rec["state"] == "safe":
        rec["eject_pending"] = False
        notify(f"✅ Your {card_name(rec)} is safe to format", "Ejected, you can take it out. "
               f"Every file is on {drive_of(cfg)}. " + last_photo(rec), "safe", rec, card_actions(rec, cfg, True))
    elif result is True:
        announce_copied(rec, True, cfg)


def kept_in(rec, cfg):
    """eject()'s answer when ejecting is turned off."""
    there = mounted(rec, cfg)
    return KEPT_IN if there is True else there


def announce(rec, cfg=None, earlier=False):
    """Tell the user where a card stands; eject it once it is safe to format, if enabled."""
    state, n, name, drive = rec["state"], rec["count"], card_name(rec), drive_of(cfg)
    if state == "safe":
        announce_safe(rec, eject(rec, cfg) if cfg and cfg.get("eject_when_done") else kept_in(rec, cfg), earlier, cfg)
    elif state == "uploading" and cfg and can_come_out(rec, cfg):
        announce_copied(rec, eject(rec, cfg) if eject_when_copied(cfg) else kept_in(rec, cfg), cfg)
    elif state == "uploading":
        notify(f"☁️ Don't format your {name} yet", f"Uploading to {drive}: {files(n)} left.",
               "start", rec, card_actions(rec, cfg), note="", drive=drive)
    elif state == "check":
        notify(f"⚠️ Check before formatting your {name}", f"{files(n)} {'was' if n == 1 else 'were'} moved, deleted "
               f"or changed before the upload was confirmed. Make sure your photos are on {drive}.", "problem", rec)
    elif state == "unconfirmed":
        notify(f"⚠️ Check before formatting your {name}", f"Couldn't confirm the upload of {files(n)}. They were "
               "imported on another Mac, or the import stopped, and they aren't in your folder. Make sure your "
               f"photos are on {drive}.", "problem", rec)
    elif state == "unimported":
        skipped = rec["skipped"]
        notify(f"⚠️ Check before formatting your {name}", f"Fuji Import doesn't copy {files(n)} on it "
               f"({', '.join(skipped[:2])}{'…' if n > 2 else ''}). Copy {'it' if n == 1 else 'them'} yourself "
               "first.", "problem", rec)
    elif state == "incomplete":
        notify(f"⚠️ Don't format your {name}", f"{files(n)} not imported yet. Insert the card again.",
               "problem", rec)


def card_state(rec, ledger, uploading, problems, confirmed):
    """importing | incomplete | uploading | check | unconfirmed | unimported | safe, and how many files are
    concerned. Safe only when every file is on the confirmed list: never because nothing says otherwise."""
    keys = rec["keys"]
    if rec.get("importing"):
        return "importing", len(keys)
    for state, test in (("incomplete", lambda k: k not in ledger), ("uploading", lambda k: k in uploading),
                        ("check", lambda k: k in problems), ("unconfirmed", lambda k: k not in confirmed)):
        n = sum(1 for k in keys if test(k))
        if n:
            return state, n
    if rec.get("skipped"):
        return "unimported", len(rec["skipped"])
    return "safe", 0


def refresh_cards(cfg, quiet=False):
    """Recompute every card's state; announce cards that just became safe to format or need checking."""
    ledger, batches, confirmed, problems = read_ledger(cfg), load_pending(), read_confirmed(cfg), set(load_checks())
    uploading = {b["keys"][p] for b in batches for p in b["files"] if p in b.get("keys", {})}
    with card_db() as data:
        for cid in [c for c, r in data["cards"].items()
                    if time.time() - r.get("seen", 0) > 180 * 86400 and r.get("state") == "safe"]:
            del data["cards"][cid]          # formatted long ago; keep the file small
        for rec in data["cards"].values():
            state, n = card_state(rec, ledger, uploading, problems, confirmed)
            prev = rec.get("state")
            rec["state"], rec["count"] = state, n
            if not quiet and state != prev and (state in ("check", "unconfirmed", "unimported") or
                                                 state == "safe" and prev in ("uploading", "check", "incomplete",
                                                                               "unconfirmed")):
                announce(rec, cfg)
            elif not quiet and rec.get("eject_pending") and (
                    rec.get("eject_asked") and state in ("safe", "uploading")     # Eject Card was clicked
                    or state == "safe" and cfg and cfg.get("eject_when_done")
                    or state == "uploading" and eject_when_copied(cfg)):
                retry_eject(rec, cfg)
            elif state not in ("safe", "uploading"):
                rec.pop("eject_pending", None)
                rec.pop("eject_asked", None)
    return data


# ---------------------------------------------------------------- cards with no photos, Eject Card, Fuji Keep

def card_like(vol, info):
    """A card in a reader (or a camera), as opposed to a USB stick that happens to be FAT: it has a DCIM folder, or
    the reader says what it is (the built-in one is "Secure Digital"; USB ones usually name SD or a card reader)."""
    if media_roots(vol) or info.get("BusProtocol") in CARD_BUSES:
        return True
    return bool(CARD_HINT.search(f"{info.get('MediaName', '')} {info.get('IORegistryEntryName', '')}"))


def tell_no_photos(vol, cfg, rec=None, result=KEPT_IN):
    """A card with nothing to import: say so once, rather than nothing at all. The card is left in, with an Eject
    Card button, and not called safe to format: that is only said of photos seen uploaded. result: what the button
    did (eject()'s answer), to update the notification."""
    rec = rec or {"id": f"no-photos-{vol.name}", "capacity": shutil.disk_usage(vol).total}
    headline, button = f"No photos on your {card_name(rec)}", ["eject=" + rec["id"]]
    if result is True:      # asked for with Eject Card: updated quietly to a short "ejected", no second banner
        notify(f"Your {card_name(rec)} is ejected", "", "progress", rec)
        return
    if result is None:
        log(f"{vol}: taken out before it could be ejected")
        return
    if result == CHANGED:   # photos on it now (a card that keeps its ID): it is imported, nothing to say here
        log(f"{vol}: has photos now; not ejected, it will be imported")
        return
    if result == LOCKED:
        notify(headline, "Your Mac is locked. Unlock it, then click Eject Card again.", "start", rec, button)
        return
    if result != KEPT_IN:
        why = f"Couldn't eject: {result}. " if result else "macOS couldn't eject it. "
        notify(headline, why + "Eject it in the Finder, or click Eject Card again.", "start", rec, button)
        return
    others = skipped_files(vol, cfg)
    detail = f"Nothing to import from {vol.name}. If you took photos, check which card the camera saved them to."
    if others:     # not "no photos": there are files, of a kind it doesn't know. Never call that card empty.
        headline = f"Fuji Import can't copy anything from your {card_name(rec)}"
        detail = (f"{vol.name} has {files(len(others))} it doesn't copy ({', '.join(others[:2])}"
                  f"{'…' if len(others) > 2 else ''}). Don't format it before you've looked.")
    notify(headline, detail, "start", rec, button)


def volume_token(vol):
    """"disk4 0x10005485b": the card's whole disk and its registry ID, new on each insertion. None if unknown."""
    info = volume_info(vol)
    disk = info.get("ParentWholeDisk")
    ins = insertion_id(disk) if disk else None
    return (f"{disk} {ins:#x}" if ins else None), info


def eject_photo_less(cid, cfg):
    """Eject Card on a "No photos" notification: only the very card it was about (same insertion, or same name if
    the disk couldn't be told), and only while it still has nothing to import."""
    def find():
        camera = set(cards())
        for vol in sorted(VOLUMES.iterdir()):
            try:
                if vol not in camera and not vol.is_symlink() and vol.is_dir() \
                        and f"no-photos-{volume_token(vol)[0] or vol.name}" == cid:
                    return vol
            except OSError:
                continue
        return None
    vol = find()
    if vol is None:
        log(f"Eject Card: {cid} is no longer in, or has photos now; not ejected")
        return
    rec = {"id": cid, "mount": str(vol), "capacity": shutil.disk_usage(vol).total}
    tell_no_photos(vol, cfg, rec, eject(rec, cfg, still=lambda: True if find() == vol else None))


def photo_less_cards(cfg, manual=False):
    """Cards that cards() leaves out: no DCIM folder, or none with a camera folder in it. Each is told about once
    per insertion (by the disk's registry ID, new on each insertion); a click on Fuji Import tells again. The IDs
    of every FAT or exFAT volume looked at, cards or not, go to no-photos-seen, so agent.sh starts Fuji Import for
    a volume only once. Returns how many cards were told about."""
    try:
        seen = set(NO_PHOTOS_SEEN.read_text().splitlines())
    except OSError:
        seen = set()
    camera, current, told = set(cards()), set(), 0
    for vol in sorted(VOLUMES.iterdir()):
        try:
            if vol in camera or vol.is_symlink() or not vol.is_dir() or filesystem(vol) not in CARD_FILESYSTEMS:
                continue
            token, info = volume_token(vol)
            if token:
                current.add(token)
            if not manual and (token is None or token in seen):
                continue
            if removable(vol) and card_like(vol, info):
                tell_no_photos(vol, cfg, {"id": f"no-photos-{token or vol.name}",
                                          "capacity": shutil.disk_usage(vol).total})
                told += 1
        except OSError as e:
            log(f"Cannot read {vol}: {e}")
    if current != seen:
        write_atomically(NO_PHOTOS_SEEN, "".join(t + "\n" for t in sorted(current)))
    return told


def eject_asked(cid, cfg):
    """The Eject Card button (fuji_import.py --eject CARD_ID): eject a card that is copied or safe to format, and
    update its notification as an automatic eject would. A card in any other state stays in. Ejecting never makes
    a card safe to format: the notification still says whether it is."""
    if cid.startswith("no-photos-"):
        eject_photo_less(cid, cfg)
        return
    rec = read_cards().get(cid)
    if not rec or rec.get("importing"):
        log(f"Eject Card: {cid} is unknown or being imported; not ejected")
        return
    if rec.get("state") == "safe" and not rec.get("keys") and not rec.get("skipped"):  # an empty camera folder
        tell_no_photos(Path(rec["mount"]), cfg, rec, eject(rec, cfg))
        return
    if rec.get("state") == "uploading" and can_come_out(rec, cfg):
        rec["eject_asked"] = True
        announce_copied(rec, eject(rec, cfg), cfg, clicked=True)
    elif rec.get("state") == "safe":
        rec["eject_asked"] = True
        announce_safe(rec, eject(rec, cfg), cfg=cfg, clicked=True)
    else:
        log(f"Eject Card: {card_name(rec)} is {rec.get('state')}; not ejected")
        return
    keep_eject_pending(rec)


def open_cull(folder):
    """after_import "open": Fuji Keep comes up on the folder the photos were just copied to."""
    log(f"Opening {CULL_APP} on {folder}")
    if QUIET:
        return
    r = subprocess.run(["open", "-b", CULL_BUNDLE_ID, str(folder)], capture_output=True, text=True)
    if r.returncode:
        log(f"Could not open {CULL_APP}: {(r.stderr or r.stdout).strip()}")


# ---------------------------------------------------------------- import

def to_copy(card, cfg):
    """How many files on the card are not imported yet."""
    seen = read_ledger(cfg)
    return sum(1 for _, key, _ in card_files(card, cfg) if key not in seen)


WAITING_NOTE = "Keep it in. It starts when the card before it is copied."


def say_waiting(rec, n, drive, mount=None):
    """The words and the numbers of a card in line. Gives way to a card that another run has just started copying."""
    notify(f"⏳ Your {card_name(rec)} is next", f"{files(n)} to copy. " + WAITING_NOTE, "start", rec,
                  phase="waiting", note=WAITING_NOTE, drive=drive, status_unless=("waiting", "copying"))
    status_count(rec, drive, only_phase="waiting", copied=0, copy_total=n, uploaded=0, upload_total=n)
    if mount:
        try:
            with status_db() as data:
                if data["cards"].get(rec["id"], {}).get("phase") == "waiting":
                    data["cards"][rec["id"]]["mount"] = str(mount)    # to tell when it was taken out while waiting
        except Exception as ex:
            log(f"status not written: {ex}")


def queue_card(card, rec, cfg, n=None):
    """A card in line behind one that is being copied: say so, with its own row and one notification, so it is known
    to be taken into account. Returns whether it was told (nothing to copy: nothing to wait for)."""
    n = to_copy(card, cfg) if n is None else n
    if not n:
        return False
    say_waiting(rec, n, drive_of(cfg), card)
    return True


def clear_waiting():
    """A card that was taken out while it waited for its turn is no longer waiting."""
    try:
        with status_db() as data:
            for e in data["cards"].values():
                if e.get("phase") == "waiting" and not media_roots(e.get("mount", "")):
                    e["phase"], e["title"], e["detail"] = "inserted", "", ""
    except Exception as ex:
        log(f"status not written: {ex}")


def tell_waiting(cfg):
    """Run by a start that finds another run busy (a card put in while one is copying or uploading): the busy run
    copies it in its turn, and this says so, once, for a card put in just now. Writes only the progress picture."""
    try:
        phases = {k: v.get("phase") for k, v in json.loads(STATUS.read_text()).get("cards", {}).items()}
    except (OSError, ValueError):
        phases = {}
    try:
        known = read_cards()
        for card in cards():
            info = card_info(card, cfg)
            old = known.get(info["id"], {})
            fresh = (old.get("insertion") != info["insertion"] if info["insertion"]
                     else time.time() - old.get("seen", 0) > 400)
            if fresh and phases.get(info["id"]) not in ("waiting", "copying"):
                queue_card(card, {**old, **info}, cfg)
    except Exception as ex:     # a picture only: never an error for a card that is being imported
        log(f"waiting not shown: {ex}")


def card_staging(rec):
    """Partial copies of one card, in a folder of its own: two cards can hold a file with the same name."""
    d = STAGING / hashlib.sha1(rec["id"].encode()).hexdigest()[:10]
    d.mkdir(parents=True, exist_ok=True)
    return d


def import_card(card, rec, folder, cfg):
    stage = card_staging(rec)
    try:
        return copy_card(card, rec, folder, cfg, stage)
    finally:
        try:
            stage.rmdir()       # empty unless something went wrong; anything left is cleared at the next start
        except OSError:
            pass


def copy_card(card, rec, folder, cfg, stage):
    seen = read_ledger(cfg)
    todo = [(src, key, s.st_size) for src, key, s in card_files(card, cfg) if key not in seen]
    name = card_name(rec)
    if not todo:
        return None, True
    need = sum(t[2] for t in todo)
    for where in (HOME_DIR, folder):
        if shutil.disk_usage(where).free < need + 2 * 10**9:
            notify(f"⚠️ Don't format your {name}", f"Not enough space on this Mac ({need / 1e9:.1f} GB needed). "
                   "Nothing was imported.", "problem", rec)
            return [], False
    notify(f"📥 Importing from your {name}", f"{files(len(todo))}, {need / 1e9:.1f} GB. Keep the card in until "
           "it's done.", "start", rec, note="Keep the card in until it's done.")
    placed, keys, copied, failed, done = [], {}, 0, [], 0
    status_count(rec, drive_of(cfg), copied=0, copy_total=len(todo), uploaded=0, upload_total=len(todo))
    batch = new_batch(rec, folder)
    for src, key, _ in todo:
        tmp = stage / src.name
        try:
            h = copy_verified(src, tmp)
            dst, new = place(tmp, src, h, folder)
            placed.append(str(dst))     # files already there also need their upload confirmed
            keys[str(dst)] = key
            copied += new
            # Waiting first, imported second: a crash between the two must leave a file waiting, never imported
            # and forgotten.
            add_pending(batch, str(dst), key)
            append_durably(LEDGER, key)
            append_durably(LEDGER, f"sha|{key}|{h}")
            done += 1
            status_count(rec, copied=done)
        except CardGone:
            tmp.unlink(missing_ok=True)
            left = len(todo) - done
            notify(f"⚠️ Don't format your {name}", f"It was taken out with {left} of {files(len(todo))} not copied "
                   "yet. Insert it again to finish.", "problem", rec)
            return (placed, keys), False
        except OSError as e:
            failed.append(src.name)
            log(f"FAILED {src}: {e}")
            if tmp.exists():
                tmp.unlink()
    backup_state(cfg)
    log(f"{name}: {copied} copied, {len(placed) - copied} already there → {folder}")
    widget_hint(copied)
    if failed:
        notify(f"⚠️ Don't format your {name}", f"{files(len(failed))} couldn't be copied "
               f"({', '.join(failed[:3])}{'…' if len(failed) > 3 else ''}). Insert the card again to retry.",
               "problem", rec)
    else:
        review = [f"review={folder}"] if copied and after_import(cfg) == "button" else []
        notify(f"☁️ Don't format your {name} yet", f"{files(len(placed))} copied to {folder.name}, now "
               f"uploading to {drive_of(cfg)}.", "progress", rec, review,
               # Still true until the card is ejected, which says so a moment later (tell_copied): one line that changes
               # once, not a line that goes and comes back.
               note="Keep the card in until it's done.", drive=drive_of(cfg))
    rec["copied"] = copied
    return (placed, keys), not failed


def widget_hint(copied):
    """Tell Fuji Keep's desktop widget how many files were just copied, so it can say so while the app is closed.
    Only a convenience: any failure is ignored, and nothing about safety depends on it."""
    if not copied:
        return
    try:
        path = HOME_DIR.parent / "FujiCull/Widget/imported.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            files = int(json.loads(path.read_text()).get("files", 0))
        except (OSError, ValueError, AttributeError):
            files = 0
        path.write_text(json.dumps({"files": files + copied, "at": time.time()}))
    except Exception as e:
        log(f"widget note not written: {e}")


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


def waiting_keys():
    return {b["keys"][p] for b in load_pending() for p in b["files"] if p in b.get("keys", {})}


def load_pending():
    return json.loads(PENDING.read_text()) if PENDING.exists() else []


def save_pending(batches):
    write_atomically(PENDING, json.dumps(batches, indent=1, ensure_ascii=False) + "\n")


def new_batch(rec, folder):
    now = time.time()
    return {"id": f"{rec['id']}@{now}", "card": rec["id"], "started": now, "files": [], "keys": {}, "sizes": {},
            "folder_inode": folder.stat().st_ino, "total": 0, "warned": 0}


def add_pending(batch, path, key):
    """Record one file as waiting for its upload, durably, as soon as it is in the destination."""
    batches = load_pending()
    b = next((x for x in batches if x.get("id") == batch["id"]), None)
    if b is None:
        b = dict(batch, files=[], keys={}, sizes={})
        batches.append(b)
    if path not in b["files"]:
        b["files"].append(path)
        b["total"] += 1
    b["keys"][path] = key
    b["sizes"][path] = Path(path).stat().st_size
    save_pending(batches)


def ledger_hashes(cfg):
    """key -> checksums of the imported files with that key (two photos can share name, size and time)."""
    out = {}
    for line in read_ledger(cfg):
        if line.startswith("sha|"):
            _, name, size, mtime, h = line.split("|")
            out.setdefault(f"{name}|{size}|{mtime}", set()).add(h)
    return out


def same_content(path, size, known):
    """Is the file at path the photo that was copied? Compared by checksum; a file already evicted from this Mac is
    downloaded for it. Raises OSError if it can't be read. Only history from before checksums leaves the size."""
    p = Path(path)
    if p.stat().st_size != size:
        return False
    if not known:
        return True
    return digest(p, nocache=False) in known


def follow_renamed_folder(batches, cfg, hashes):
    """Renaming the photo folder in Nextcloud moves every file waiting there: follow them, don't report them missing.
    Only when the folder now configured is the very same folder (same inode), and only to the same photo."""
    folder = Path(cfg["destination"]).expanduser()
    if any(not Path(p).parent.is_dir() for b in batches for p in b["files"]) and not folder.is_dir():
        folder = find_moved(cfg)
    if not folder or not folder.is_dir():
        return
    ino = folder.stat().st_ino
    for b in batches:
        if b.get("folder_inode") != ino:
            continue

        def follow(p):
            new = folder / Path(p).name
            try:
                if not Path(p).parent.is_dir() and same_content(new, b.get("sizes", {})[p],
                                                                  hashes.get(b.get("keys", {}).get(p))):
                    return str(new)
            except (OSError, KeyError):
                pass
            return p
        moved = {p: follow(p) for p in b["files"]}
        b["files"] = list(moved.values())
        for k in ("keys", "sizes", "error_since", "suspect_since"):
            if k in b:
                b[k] = {moved.get(p, p): v for p, v in b[k].items()}


def drive_gone(path):
    """The cloud folder itself is not there (Nextcloud signed out, its domain unmounted): files are not lost."""
    root = cloud_root(path)
    return root is not None and not root.is_dir()


def changed(path, b, hashes):
    """Saved over before the upload was confirmed: what reached the server is not the photo from the card.
    None if that can't be told now (file unreadable): it then keeps waiting."""
    if path not in b.get("sizes", {}):
        return False        # recorded by an earlier version, which kept no size
    try:
        return not same_content(path, b["sizes"][path], hashes.get(b.get("keys", {}).get(path)))
    except OSError as e:
        log(f"Cannot read {path} to confirm its upload: {e}")
        return None


def final(status, path):
    """Uploaded, or on a disk that is not a cloud drive. "local" inside a cloud folder is not final: the provider
    may just have failed to say."""
    return status == "uploaded" or status == "local" and cloud_root(path) is None


def check_uploads(cfg):
    """Drop files the server has, warn about upload problems, then update card states. Returns files waiting."""
    batches = load_pending()
    hashes = ledger_hashes(cfg) if batches else {}
    follow_renamed_folder(batches, cfg, hashes)
    status = upload_status([p for b in batches for p in b["files"]])
    keep, waiting, checks, confirmed = [], 0, load_checks(), []
    cards_ = read_cards()
    for b in batches:
        rec = cards_.get(b["card"])
        name = card_name(rec) if rec else "card"
        errors = [p for p in b["files"] if status.get(p, "").startswith("error")]
        since = b.setdefault("error_since", {})     # short outages clear by themselves: alert only lasting errors
        for p in list(since):
            if p not in errors:
                del since[p]
        for p in errors:
            if p not in since:
                since[p] = time.time()
                log(f"{name}: upload error for {Path(p).name} ({status[p][6:]}); alerting if it lasts")
        lasting = [p for p in errors if time.time() - since[p] >= ERROR_GRACE]
        gone = [p for p in b["files"] if status.get(p) == "missing" and not drive_gone(p)]
        done = []
        for p in b["files"]:
            if final(status.get(p), p):
                c = changed(p, b, hashes)
                if c:
                    gone.append(p)
                elif c is False:
                    done.append(p)
        # Gone or changed: looked at again on the next checks, still waiting, and only then "please check". A file
        # back with the checksum of the copy and uploaded is confirmed like any other; anything else is not.
        suspect = b.setdefault("suspect_since", {})
        for p in list(suspect):
            if p not in gone:
                if p in done:
                    log(f"{name}: {Path(p).name} is back, the same photo as the one copied")
                del suspect[p]
        for p in gone:
            if p not in suspect:
                suspect[p] = time.time()
                if CHECK_GRACE > 0:
                    log(f"{name}: {Path(p).name} moved, deleted or changed before upload could be confirmed; "
                        "looking again before warning")
        missing = [p for p in gone if time.time() - suspect[p] >= CHECK_GRACE]
        for p in missing:
            del suspect[p]
        b["files"] = [p for p in b["files"] if p not in done and p not in missing]
        keys = b.get("keys", {})
        confirmed += [keys[p] for p in done if p in keys]
        if missing:
            log(f"{name}: {len(missing)} files were moved, deleted or changed before upload could be confirmed: "
                + ", ".join(Path(p).name for p in missing[:10]))
            checks.update({keys[p]: "moved, deleted or changed before the upload was confirmed"
                           for p in missing if p in keys})
        if not b["files"]:
            continue
        waiting += len(b["files"])
        age = time.time() - b["started"]
        if lasting and time.time() - b["warned"] > 3600:
            b["warned"] = time.time()
            notify(f"⚠️ Don't format your {name}", f"{drive_of(cfg)} couldn't upload {files(len(lasting))} "
                   f"({status[lasting[0]][6:]}).", "problem", rec)
        elif age > 3600 and time.time() - b["warned"] > 6 * 3600:
            b["warned"] = time.time()
            drive = drive_of(cfg)
            hint = " Open Nextcloud." if drive == "Nextcloud" and not nextcloud_running() else ""
            notify(f"⚠️ Don't format your {name} yet", f"{files(len(b['files']))} still waiting to upload to "
                   f"{drive} after {hours(age)}.{hint}", "problem", rec)
        keep.append(b)
    confirm(confirmed)              # confirmed before the waiting record goes: a crash leaves it waiting, not lost
    if checks != load_checks():
        save_checks(checks)
    save_pending(keep)
    if checks and time.time() - stamp_age(CHECKS_LOOKED) >= RECHECK_EVERY:
        waiting += recheck_flagged(cfg, checks)
    # So another Mac knows these reached the server. Not on every check while a card uploads: each backup is a new
    # file holding the whole history. Until it is written, another Mac only says "please check", never "safe".
    if not keep or confirmed and time.time() - stamp_age(CONFIRMED_BACKUP) >= 3600:
        backup_state(cfg)
        CONFIRMED_BACKUP.touch()
    if waiting and not QUIET and not nextcloud_running():   # e.g. not set to launch at login
        if subprocess.run(["open", "-g", "-a", "Nextcloud"], capture_output=True).returncode == 0:
            log("Nextcloud was not running; started it so the uploads can finish")
    left = {}
    for b in keep:
        left[b["card"]] = left.get(b["card"], 0) + len(b["files"])
    for cid, n in left.items():     # numbers for the ring only; what a card's state is comes from refresh_cards
        if cid in cards_:
            status_left(cards_[cid], n)
    refresh_cards(cfg)
    check_backup()
    return waiting


def recheck_flagged(cfg, checks):
    """Files to check may come back (Nextcloud put its copy back late, the user moved them back): look for them on
    the regular checks too, not only when their card is put back in. Returns how many are now waiting to upload."""
    CHECKS_LOOKED.touch()
    folder = Path(cfg["destination"]).expanduser()
    if not folder.is_dir():
        return 0
    before = len(waiting_keys())
    for rec in read_cards().values():
        if any(k in checks for k in rec.get("keys", [])):
            verify_card(rec, folder, cfg, only=checks)
    return len(waiting_keys()) - before


def verify_card(rec, folder, cfg, only=None):
    """Files on the card imported but never confirmed (history from another Mac, an interrupted import) or flagged
    to check: look for them in the folder, by checksum. Found and uploaded: confirmed, and a "please check" clears.
    Found but not uploaded yet: followed like a new import. Not found: they stay as they are. only: look just for
    these keys."""
    confirmed, checks, hashes = read_confirmed(cfg), load_checks(), ledger_hashes(cfg)
    waiting = waiting_keys()
    todo = [k for k in rec["keys"] if (k not in confirmed or k in checks) and k not in waiting and k in hashes
            and (only is None or k in only)]
    if not todo:
        return
    found = {}
    for key in todo:
        name, size = key.split("|")[0], int(key.split("|")[1])
        stem, suffix = Path(name).stem, Path(name).suffix
        for cand in [folder / name] + sorted(folder.glob(f"{stem}_*{suffix}")):
            try:
                if cand.is_file() and same_content(cand, size, hashes[key]):
                    found[str(cand)] = key
                    break
            except OSError:
                continue
    if not found:
        return
    status, batch, now_confirmed = upload_status(list(found)), new_batch(rec, folder), []
    for path, key in found.items():
        if final(status.get(path), path):
            now_confirmed.append(key)
        else:
            add_pending(batch, path, key)
        checks.pop(key, None)
    confirm(now_confirmed)
    save_checks(checks)
    log(f"{card_name(rec)}: found {files(len(found))} in {folder.name} that could not be confirmed before"
        f" ({len(now_confirmed)} uploaded)")
    if now_confirmed:
        backup_state(cfg)


def nextcloud_running():
    return subprocess.run(["pgrep", "-x", "Nextcloud"], capture_output=True).returncode == 0


# ---------------------------------------------------------------- main

def main():
    if os.environ.get("FUJI_IMPORT_HELPER"):    # started by an old app given a command it doesn't know (HELPER_ENV)
        sys.exit(70)
    for d in (HOME_DIR, STAGING):
        d.mkdir(parents=True, exist_ok=True)
    if "--settings" in sys.argv:        # for Fuji Import's window
        cfg = load_config()
        print(json.dumps({"eject": eject_choice(cfg), "after_import": after_import(cfg),
                          "status_window": status_window(cfg)}))
        return
    if "--set" in sys.argv:             # --set eject=safe: from Fuji Import's window, while an import may be running
        change_setting(*sys.argv[sys.argv.index("--set") + 1].split("=", 1))
        return
    cfg = load_config()
    if "--eject" in sys.argv:           # the Eject Card button; not behind the import lock, which a run holds while
        eject_asked(sys.argv[sys.argv.index("--eject") + 1], cfg)   # it waits for uploads
        return
    lock = (HOME_DIR / "lock").open("w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        if not {"--check", "--backup", "--choose-folder"} & set(sys.argv):     # a card put in, not a service run
            tell_waiting(cfg)
        return
    migrate_state()
    manual = "--manual" in sys.argv and not AUTO_MARK.exists()
    AUTO_MARK.unlink(missing_ok=True)
    for leftover in STAGING.iterdir():          # partial copies from a crash or power loss
        shutil.rmtree(leftover, ignore_errors=True) if leftover.is_dir() else leftover.unlink()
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
    tidy_cards()
    done, copied = set(), []
    imported = import_cards(cfg, done, copied, manual)
    if imported is None:
        return
    photo_less_cards(cfg, manual)
    waiting = check_uploads(cfg)
    tell_copied(cfg, copied)
    if manual and not done:     # button clicked with no card in: say whether uploads are done
        if waiting:
            notify("☁️ Uploading", f"{files(waiting)} left. Don't format your cards yet.")
        else:
            # No ✅ while a card still needs checking: "uploaded" must not read as "every card is fine".
            open_ = [r for r in read_cards().values() if r.get("state") in ("check", "unconfirmed", "unimported",
                                                                            "incomplete")]
            if open_:
                notify("Nothing left to upload", f"Check before formatting: {', '.join(card_name(r) for r in open_[:2])}"
                       f"{'…' if len(open_) > 2 else ''}.")
            else:
                notify("✅ Everything is uploaded", f"Nothing left to upload to {drive_of(cfg)}.")
    deadline = time.time() + UPLOAD_WAIT
    while waiting and imported and time.time() < deadline:
        time.sleep(15)
        # A card inserted meanwhile, or taken out and put back with new photos: the run started for it on insertion
        # found this one holding the lock and stopped, so import it here.
        if any(c not in done or rescan_needed(c, cfg) for c in cards()):
            more = import_cards(cfg, done, copied, manual)
            if more is None:
                return
            imported = imported or more
        clear_waiting()
        photo_less_cards(cfg)
        waiting = check_uploads(cfg)
        tell_copied(cfg, copied)
    if imported and waiting:
        log("Upload still in progress; the background check will report when it is done.")


def tell_copied(cfg, copied):
    """Cards copied and still uploading: they can come out (ejected if enabled), not be formatted. Told after an
    upload check, so a card done by then is told safe instead."""
    while copied:
        rec = read_cards().get(copied.pop(0))
        if rec and rec.get("state") == "uploading":
            announce(rec, cfg)
            keep_eject_pending(rec)


def import_cards(cfg, done, copied, manual):
    """Import every card mounted now that isn't done, or whose contents changed since it was scanned. Returns
    whether anything was imported, or None if no destination folder was chosen."""
    imported = False
    for _ in range(20):     # rescan, so a second card inserted mid-import is handled too
        new = [c for c in cards() if c not in done or rescan_needed(c, cfg)]
        if not new:
            break
        seen, recs = {}, {}
        for card in new:
            recognise(card, cfg)
        for card in new:            # record what is on each card first, so its state is right even if we stop
            info = card_info(card, cfg)
            with card_db() as data:
                adopt_old_id(data, info["id"])
                rec = data["cards"].setdefault(info["id"], {})
                # inserted now, not the 5-minute recheck of a card that stayed in
                seen[card] = (rec.get("insertion") != info["insertion"] if info["insertion"]
                              else time.time() - rec.get("seen", 0) > 400)
                rec.update(info, seen=time.time(), mount=str(card))
                recs[card] = dict(rec)
                if seen[card] or manual:
                    log(f"{card_name(rec)} inserted ({card.name}, id {info['id']}): {rec['photos']} photos, "
                        f"{rec['first']} → {rec['last']}")
                    status_set(rec, "inserted")     # an older verdict (and its live activity) ends: the card is being looked at again
        refresh_cards(cfg, quiet=True)
        folder = destination(cfg)
        if not folder:
            notify("⚠️ Import cancelled", "No folder chosen. Your card wasn't changed.", "problem")
            return None
        clear_waiting()
        count = {c: to_copy(c, cfg) for c in new}
        ahead = False
        for card in new:            # in line behind a card that has files to copy: say so now, not when its turn comes
            if count[card]:
                if ahead:
                    queue_card(card, recs[card], cfg, count[card])
                ahead = True
        for n, card in enumerate(new):
            done.add(card)
            info = card_info(card, cfg)
            with card_db() as data:
                rec = data["cards"][info["id"]] = {**data["cards"].get(info["id"], {}), **info, "importing": True}
            try:
                result, ok = import_card(card, rec, folder, cfg)
            finally:
                with card_db() as data:
                    data["cards"][info["id"]].pop("importing", None)
            if rec.get("copied") or result is None and (seen[card] or manual):
                with card_db() as data:     # Review Photos on its notifications from now on; or nothing new on it
                    if rec.get("copied"):
                        data["cards"][info["id"]]["review"] = str(folder)
                    else:
                        data["cards"][info["id"]].pop("review", None)
            if result and result[0]:
                imported = True
            if rec.get("copied") and ok and after_import(cfg) == "open":
                open_cull(folder)
            before = read_cards().get(info["id"], {}).get("state")
            verify_card(rec, folder, cfg)
            rec = refresh_cards(cfg, quiet=True)["cards"][info["id"]]
            if rec["state"] == "uploading" and (result and result[0] and ok or result is None and (seen[card] or manual)):
                if any(count[c] for c in new[n + 1:]):
                    announce(rec, cfg)          # another card is next: this one comes out now, not when that is copied
                    keep_eject_pending(rec)
                elif info["id"] not in copied:
                    copied.append(info["id"])   # told after the next upload check (tell_copied)
            elif result is None and (seen[card] or manual) and not rec["keys"] and not rec.get("skipped"):
                tell_no_photos(card, cfg, rec)      # a camera folder, but empty: not "safe to format", not ejected
            elif result is None and (seen[card] or manual):    # nothing new on it: say where it stands
                announce(rec, cfg, earlier=True)
                keep_eject_pending(rec)
            elif rec["state"] == "safe" and before in ("check", "unconfirmed"):
                announce(rec, cfg, earlier=True)    # cleared while it stayed in: the last word must not be a warning
                keep_eject_pending(rec)
    return imported


if __name__ == "__main__":
    try:
        main()
    except Exception as e:
        notify("⚠️ Import failed", f"Don't format your card. Error: {e}", "problem")
        raise
