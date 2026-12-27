#!/usr/bin/python3
"""What happens to photos after they are imported, on cards made of plain folders.

Runs on macOS and Linux with no setup: /usr/bin/python3 tests/test_importer.py
(tests/run.sh runs it too, after the scenarios that need real FAT cards made with hdiutil.)

Nextcloud is played by a stand-in for the upload-status tool: each file's upload state is whatever the test sets,
and a file that is not there is "missing", as with the real tool.
"""
import contextlib, hashlib, unittest.mock, warnings, importlib, io, json, os, shutil, sys, tempfile, time, unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO))

STATUS_STUB = """#!{python}
import json, os, sys
cfg = json.load(open(sys.argv[0] + ".json"))
for line in sys.stdin:
    p = line.rstrip("\\n")
    if p:
        print((cfg["paths"].get(p, cfg["default"]) if os.path.exists(p) else "missing") + "\\t" + p)
"""
T0 = 1764849600     # 4 Dec 2025 12:00 UTC: card times are fixed, so a shift is exactly what the test makes it


class Importer(unittest.TestCase):
    """One Mac, one Nextcloud folder, cards made of folders. Each test starts from nothing."""
    extensions = ["jpg", "raf"]

    def setUp(self):
        self.t = Path(tempfile.mkdtemp(prefix="fuji-import-test-"))
        self.addCleanup(shutil.rmtree, self.t, ignore_errors=True)
        self.home, self.vols = self.t / "home", self.t / "vols"
        self.cloud = self.t / "Library/CloudStorage/Nextcloud-test"      # looks like a File Provider folder
        self.dest = self.cloud / "Photos"
        for d in (self.home, self.vols, self.dest):
            d.mkdir(parents=True)
        env = {"FUJI_IMPORT_HOME": str(self.home), "FUJI_IMPORT_VOLUMES": str(self.vols), "FUJI_IMPORT_QUIET": "1",
               "FUJI_IMPORT_UPLOAD_WAIT": "0", "FUJI_IMPORT_CHECK_GRACE": "0", "FUJI_IMPORT_RECHECK": "0"}
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        self.addCleanup(lambda: [os.environ.pop(k) if v is None else os.environ.__setitem__(k, v)
                                 for k, v in old.items()])
        import fuji_import
        self.f = importlib.reload(fuji_import)          # picks up the paths above
        self.f.filesystem = lambda vol: "msdos"         # folders stand in for FAT cards
        self.f.volume_info = lambda vol: {}             # on a Mac, diskutil would describe the disk holding the folder
        self.f.removable = lambda vol: True             # ... and say it isn't removable
        stub = self.home / "upload-status"
        stub.write_text(STATUS_STUB.format(python=sys.executable))
        stub.chmod(0o755)
        self.uploads("uploaded")
        self.config(destination=str(self.dest), extensions=self.extensions,
                    backup_dir=str(self.cloud / "FujiImport"))

    # ------------------------------------------------------------ helpers

    def config(self, **changes):
        path = self.home / "config.json"
        cfg = json.loads(path.read_text()) if path.exists() else {}
        cfg.update(changes)
        path.write_text(json.dumps(cfg))

    def uploads(self, default, **paths):
        """Upload state Nextcloud reports: default for every file, or per file (path=state)."""
        (self.home / "upload-status.json").write_text(json.dumps({"default": default, "paths": paths}))

    def uploading(self, *files):
        self.uploads("uploaded", **{str(p): "uploading" for p in files})

    def card(self, name="CARD", folder="100_FUJI"):
        d = self.vols / name / "DCIM" / folder
        d.mkdir(parents=True, exist_ok=True)
        return d

    def photo(self, folder, name, data=None, when=T0):
        p = folder / name
        p.write_bytes(data if data is not None else os.urandom(3000) + name.encode())
        os.utime(p, (when, when))
        return p

    def shift(self, path, seconds):
        s = path.stat()
        os.utime(path, (s.st_atime, s.st_mtime + seconds))

    def run_app(self, *args):
        """One run of the importer, as the LaunchAgent or the button starts it."""
        sys.argv = ["fuji_import.py", *args]
        with contextlib.redirect_stdout(io.StringIO()), warnings.catch_warnings():
            warnings.simplefilter("ignore", ResourceWarning)   # the importer keeps its lock open until it exits
            self.f.main()

    def log(self):
        return (self.home / "import.log").read_text() if (self.home / "import.log").exists() else ""

    def states(self):
        return sorted(r["state"] for r in self.f.read_cards().values())

    def state(self):
        s = self.states()
        self.assertEqual(len(s), 1, s)
        return s[0]

    def dest_files(self):
        return sorted(p.name for p in self.dest.iterdir())

    def sha(self, path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def warnings(self, text):
        return sum(1 for line in self.log().splitlines() if "PROBLEM" in line and text in line)

    def safe_card(self, n=3):
        """A card whose photos are imported and uploaded: safe to format."""
        folder = self.card()
        photos = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in range(1, n + 1)]
        self.run_app()
        self.assertEqual(self.state(), "safe")
        return folder, photos


class AfterUpload(Importer):
    """Changes made in Nextcloud once the upload is confirmed don't bring photos back or change the card's state."""

    def test_deleted_in_nextcloud_is_not_imported_again(self):
        folder, photos = self.safe_card()
        (self.dest / "DSCF0002.RAF").unlink()
        self.run_app()
        self.run_app("--check")
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0003.RAF"])
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.warnings(""), 0)

    def test_deleted_and_history_lost_on_this_mac_is_not_imported_again(self):
        """New Mac, or the local history deleted: the backup in Nextcloud still knows the photo."""
        folder, photos = self.safe_card()
        (self.dest / "DSCF0002.RAF").unlink()
        (self.home / "imported.txt").unlink()
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0003.RAF"])

    def test_edited_and_saved_over_is_kept(self):
        folder, photos = self.safe_card()
        edited = b"edited in Lightroom" * 500
        (self.dest / "DSCF0001.RAF").write_bytes(edited)
        self.run_app()
        self.run_app("--check")
        self.assertEqual((self.dest / "DSCF0001.RAF").read_bytes(), edited)
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0002.RAF", "DSCF0003.RAF"])
        self.assertEqual(self.state(), "safe")

    def test_edit_saved_as_new_file_is_left_alone(self):
        folder, photos = self.safe_card()
        (self.dest / "DSCF0001-edit.jpg").write_bytes(b"export")
        self.run_app()
        self.run_app("--check")
        self.assertEqual((self.dest / "DSCF0001-edit.jpg").read_bytes(), b"export")
        self.assertEqual(self.sha(self.dest / "DSCF0001.RAF"), self.sha(photos[0]))
        self.assertEqual(len(self.dest_files()), 4)
        self.assertEqual(self.state(), "safe")

    def test_export_named_like_a_future_photo_is_not_overwritten(self):
        """An export that happens to be called DSCF0004.JPG, before the camera's own DSCF0004.JPG is imported."""
        folder, photos = self.safe_card()
        (self.dest / "DSCF0004.JPG").write_bytes(b"my export")
        new = self.photo(folder, "DSCF0004.JPG")
        self.run_app()
        self.assertEqual((self.dest / "DSCF0004.JPG").read_bytes(), b"my export")
        copies = [p for p in self.dest.glob("DSCF0004_*.JPG")]
        self.assertEqual(len(copies), 1)
        self.assertEqual(self.sha(copies[0]), self.sha(new))
        self.assertEqual(self.state(), "safe")

    def test_moved_to_subfolder_is_not_imported_again(self):
        folder, photos = self.safe_card()
        (self.dest / "Keepers").mkdir()
        (self.dest / "DSCF0001.RAF").rename(self.dest / "Keepers/DSCF0001.RAF")
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0002.RAF", "DSCF0003.RAF", "Keepers"])
        self.assertEqual(self.state(), "safe")


class BeforeUpload(Importer):
    """A photo deleted, moved or changed before Nextcloud confirmed its upload: the card is not called safe."""

    def import_waiting(self, n=3):
        folder = self.card()
        photos = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in range(1, n + 1)]
        self.uploads("uploading")
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        return folder, photos

    def test_deleted_before_upload_asks_to_check(self):
        self.import_waiting()
        (self.dest / "DSCF0002.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertEqual(self.warnings("Check before formatting"), 1)
        self.assertIn("1 file was moved, deleted or changed before the upload was confirmed", self.log())
        self.assertNotIn("safe to format", self.log())

    def test_button_with_no_card_in_never_says_all_good_while_a_card_needs_checking(self):
        self.import_waiting()
        (self.dest / "DSCF0002.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        shutil.rmtree(self.vols / "CARD")              # taken out
        self.f.AUTO_MARK.unlink(missing_ok=True)
        mark = len(self.log())
        self.run_app("--manual")
        said = self.log()[mark:]
        self.assertNotIn("✅", said)
        self.assertNotIn("Everything is uploaded", said)
        self.assertIn("Nothing left to upload. Check before formatting: ", said)

    def test_moved_out_before_upload_asks_to_check(self):
        self.import_waiting()
        (self.dest / "DSCF0001.RAF").rename(self.cloud / "DSCF0001.RAF")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_check_is_said_once_then_again_when_the_card_is_reinserted(self):
        self.import_waiting()
        (self.dest / "DSCF0002.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.run_app("--check")
        self.run_app()
        self.assertEqual(self.warnings("Check before formatting"), 1)
        self.f.AUTO_MARK.unlink(missing_ok=True)
        self.run_app("--manual")        # the button: says where the card stands
        self.assertEqual(self.warnings("Check before formatting"), 2)
        self.assertEqual(self.state(), "check")

    def test_deleted_before_upload_is_not_imported_again(self):
        self.import_waiting()
        (self.dest / "DSCF0002.RAF").unlink()
        self.run_app()
        self.assertNotIn("DSCF0002.RAF", self.dest_files())

    def test_saved_over_before_upload_asks_to_check(self):
        """The edit reached Nextcloud, the original from the card did not."""
        self.import_waiting()
        (self.dest / "DSCF0001.RAF").write_bytes(b"edited before upload")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertEqual((self.dest / "DSCF0001.RAF").read_bytes(), b"edited before upload")

    def test_edit_saved_as_new_file_before_upload_is_fine(self):
        self.import_waiting()
        (self.dest / "DSCF0001-edit.jpg").write_bytes(b"export")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")

    def test_uploads_that_finish_make_the_card_safe(self):
        folder, photos = self.import_waiting()
        self.uploading(self.dest / "DSCF0003.RAF")
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.log().count("safe to format"), 1)
        self.assertFalse(json.loads((self.home / "pending.json").read_text()))

    def test_destination_renamed_before_upload_is_followed(self):
        """Renaming the photo folder in Nextcloud moves every waiting file: that is not a reason to worry."""
        self.import_waiting()
        self.dest.rename(self.cloud / "Photos 2026")
        self.dest = self.cloud / "Photos 2026"
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.warnings(""), 0)
        self.assertEqual(json.loads((self.home / "config.json").read_text())["destination"], str(self.dest))

    def test_nextcloud_folder_gone_is_not_mistaken_for_deleted_photos(self):
        """Nextcloud signed out or its folder unmounted: the files are not missing, the drive is."""
        self.import_waiting()
        away = self.t / "away"
        self.cloud.rename(away)
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.assertEqual(self.warnings("Check before formatting"), 0)
        away.rename(self.cloud)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")


class ClockShift(Importer):
    """FAT stores local time: a clock or time-zone change shifts every file's time on the card."""

    def test_shift_both_ways_imports_nothing_again(self):
        folder, photos = self.safe_card()
        for seconds in (3600, -7200, 9 * 3600):
            for p in photos:
                self.shift(p, seconds)
            self.run_app()
            self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0002.RAF", "DSCF0003.RAF"], seconds)
            self.assertEqual(self.state(), "safe")
        self.assertEqual(self.log().count("already imported, only its time differs"), 9)

    def test_shift_after_culling_on_nextcloud_stays_safe(self):
        """Confirmed, then deleted on Nextcloud, then the clock changed: the confirmation follows the new time."""
        folder, photos = self.safe_card()
        (self.dest / "DSCF0002.RAF").unlink()
        self.shift(photos[1], 3600)
        self.run_app()
        self.assertEqual(self.state(), "safe")
        self.assertNotIn("DSCF0002.RAF", self.dest_files())

    def test_shift_reads_only_files_whose_time_changed(self):
        folder, photos = self.safe_card()
        self.shift(photos[0], 3600)
        self.run_app()
        self.assertEqual(self.log().count("already imported, only its time differs"), 1)
        self.run_app()
        self.assertEqual(self.log().count("already imported, only its time differs"), 1)

    def test_shift_while_upload_is_waiting(self):
        """The waiting upload follows the file to its new time, so the card still becomes safe."""
        folder = self.card()
        photos = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2)]
        self.uploads("uploading")
        self.run_app()
        for p in photos:
            self.shift(p, 3600)
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0002.RAF"])

    def test_shift_after_deletion_before_upload_still_asks_to_check(self):
        folder = self.card()
        photos = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2)]
        self.uploads("uploading")
        self.run_app()
        (self.dest / "DSCF0001.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        for p in photos:
            self.shift(p, 3600)
        self.run_app()
        self.assertEqual(self.state(), "check")
        self.assertNotIn("DSCF0001.RAF", self.dest_files())

    def test_card_known_by_an_earlier_version_keeps_what_to_check(self):
        """Earlier versions put the first file's time in the id of a card with no serial: carried over, not lost."""
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        self.uploads("uploading")
        self.run_app()
        (self.dest / "DSCF0001.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.photo(folder, "DSCF0002.RAF")
        self.uploads("uploading")
        self.run_app()                     # DSCF0002 waits for its upload
        with self.f.card_db() as data:     # rewrite the record and the waiting upload as the earlier version had them
            (cid, rec), = data["cards"].items()
            old = f"{cid.rsplit('|h', 1)[0]}|{T0}"
            data["cards"] = {old: {**rec, "id": old}}
        batches = self.f.load_pending()
        self.assertEqual(len(batches), 1)
        batches[0]["card"] = old
        self.f.save_pending(batches)
        self.run_app()
        self.assertEqual(list(self.f.read_cards()), [cid])
        self.assertEqual([b["card"] for b in self.f.load_pending()], [cid])
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")     # DSCF0001, deleted before upload, is not forgotten

    def test_shifted_photo_with_new_content_is_imported(self):
        """Counter reset: same name and size, other time and other photo. Both are kept."""
        folder, photos = self.safe_card(1)
        old = self.sha(photos[0])
        size = photos[0].stat().st_size
        self.photo(folder, "DSCF0001.RAF", os.urandom(size), when=T0 + 86400)
        self.run_app()
        self.assertEqual(len(self.dest_files()), 2)
        self.assertEqual(self.sha(self.dest / "DSCF0001.RAF"), old)
        self.assertEqual(self.states(), ["safe", "safe"])   # another first photo: seen as the card reformatted

    def test_history_from_before_checksums_gets_them_once(self):
        folder, photos = self.safe_card()
        ledger = self.home / "imported.txt"
        ledger.write_text("".join(l + "\n" for l in ledger.read_text().splitlines() if not l.startswith("sha|")))
        shutil.rmtree(self.cloud / "FujiImport")        # and no backup that still has them
        self.run_app()
        self.assertEqual(sum(l.startswith("sha|") for l in ledger.read_text().splitlines()), 3)
        (self.dest / "DSCF0002.RAF").unlink()
        self.shift(photos[1], 3600)
        self.run_app()
        self.assertNotIn("DSCF0002.RAF", self.dest_files())

    def test_shift_before_checksums_were_recorded_imports_again(self):
        """Known limit: history from before checksums, and the time already shifted. The photo comes back, once."""
        folder, photos = self.safe_card(1)
        (self.home / "imported.txt").write_text(f"DSCF0001.RAF|{photos[0].stat().st_size}|{T0}\n")
        shutil.rmtree(self.cloud / "FujiImport")
        (self.dest / "DSCF0001.RAF").unlink()
        self.shift(photos[0], 3600)
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF"])


class Checksums(Importer):
    """A file is recorded only when card, copy and destination read back identically."""

    def test_every_copy_matches_the_card_and_is_recorded_with_its_checksum(self):
        folder, photos = self.safe_card()
        ledger = (self.home / "imported.txt").read_text().splitlines()
        for p in photos:
            s = p.stat()
            self.assertEqual(self.sha(self.dest / p.name), self.sha(p))
            self.assertIn(f"sha|{p.name}|{s.st_size}|{int(s.st_mtime)}|{self.sha(p)}", ledger)

    def test_card_reading_differently_twice_is_not_recorded(self):
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        bad = self.photo(folder, "DSCF0002.RAF")
        real = self.f.digest

        def failing(path, nocache=True):
            return "0" * 64 if Path(path) == bad else real(path, nocache)
        self.f.digest = failing
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF"])
        self.assertNotIn("DSCF0002.RAF", (self.home / "imported.txt").read_text())
        self.assertEqual(list(self.f.STAGING.iterdir()), [])
        self.assertEqual(self.state(), "incomplete")
        self.assertEqual(self.warnings("couldn't be copied (DSCF0002.RAF)"), 1)
        self.f.digest = real                              # card reads fine again
        self.run_app()
        self.assertEqual(self.sha(self.dest / "DSCF0002.RAF"), self.sha(bad))
        self.assertEqual(self.state(), "safe")

    def test_bad_copy_in_destination_is_removed(self):
        """The destination doesn't read back like the card: that copy is ours and wrong, so it doesn't stay."""
        folder = self.card()
        p = self.photo(folder, "DSCF0001.RAF")
        real = self.f.digest

        def failing(path, nocache=True):
            return "0" * 64 if Path(path).parent == self.dest else real(path, nocache)
        self.f.digest = failing
        self.run_app()
        self.assertEqual(self.dest_files(), [])
        self.assertEqual(self.state(), "incomplete")
        self.f.digest = real
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF"])
        self.assertEqual(self.sha(self.dest / "DSCF0001.RAF"), self.sha(p))

    def test_same_photo_already_in_destination_is_not_copied_twice(self):
        folder = self.card()
        p = self.photo(folder, "DSCF0001.RAF")
        shutil.copy2(p, self.dest / "DSCF0001.RAF")
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF"])
        self.assertEqual(self.state(), "safe")

    def test_same_name_in_two_folders_of_the_card(self):
        """Folder 101 can restart at DSCF0001: both photos are kept, neither overwritten."""
        a = self.photo(self.card(folder="100_FUJI"), "DSCF0001.RAF")
        b = self.photo(self.card(folder="101_FUJI"), "DSCF0001.RAF")
        self.run_app()
        self.assertEqual({self.sha(p) for p in self.dest.iterdir()}, {self.sha(a), self.sha(b)})
        self.assertEqual(self.state(), "safe")


class CardContents(Importer):
    def test_only_configured_kinds_of_file_and_no_hidden_files(self):
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        self.photo(folder, "DSCF0001.JPG")
        self.photo(folder, "._DSCF0001.RAF")              # macOS metadata, written by Finder
        self.photo(folder, "DSCF0002.WAV")                # voice memo: not in the list
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.JPG", "DSCF0001.RAF"])

    def test_upper_and_lower_case_extensions(self):
        folder = self.card()
        self.photo(folder, "DSCF0001.raf")
        self.photo(folder, "DSCF0002.Jpg")
        self.run_app()
        self.assertEqual(len(self.dest_files()), 2)

    def test_second_run_while_one_is_running_does_nothing(self):
        import fcntl
        self.photo(self.card(), "DSCF0001.RAF")
        with (self.home / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.run_app()
        self.assertEqual(self.dest_files(), [])
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF"])


class Sony(Importer):
    """Sony cards as the cameras lay them out (from Sony's help guides and ExifTool's notes; no real Sony card tried):
    photos in DCIM/100MSDCF, XAVC video in PRIVATE/M4ROOT with clip metadata, thumbnails and an index beside it,
    older or AVCHD-mode video in PRIVATE/AVCHD."""
    extensions = None

    def setUp(self):
        super().setUp()
        self.config(extensions=self.f.DEFAULT_EXTENSIONS)
        self.f.filesystem = lambda vol: "exfat"

    def sony_card(self, name="CARD", photos=True, proxies=False, shot=T0):
        root = self.vols / name
        if photos:
            d = self.card(name=name, folder="100MSDCF")
            for n in ("DSC00001.ARW", "DSC00001.JPG", "DSC00002.ARW", "DSC00002.HIF", "DSC00003.ARQ"):
                self.photo(d, n)
        m4 = root / "PRIVATE/M4ROOT"
        for sub in ("CLIP", "THMBNL", "GENERAL", "SUB"):
            (m4 / sub).mkdir(parents=True, exist_ok=True)
        for n in ("MEDIAPRO.XML", "STATUS.BIN"):
            self.photo(m4, n)
        for i in (1, 2):
            self.photo(m4 / "CLIP", f"C000{i}.MP4", when=shot + 60 * i)
            self.photo(m4 / "CLIP", f"C000{i}M01.XML")
            self.photo(m4 / "THMBNL", f"C000{i}T01.JPG")
            if proxies:
                self.photo(m4 / "SUB", f"C000{i}S03.MP4")
        (root / "PRIVATE/SONY").mkdir(parents=True)
        self.photo(root / "PRIVATE/SONY", "SONYCARD.IND")
        (root / "AVF_INFO").mkdir()
        for n in ("AVIN0001.BNP", "AVIN0001.INP", "AVIN0001.INT"):
            self.photo(root / "AVF_INFO", n)
        return root

    def test_photos_and_xavc_clips_are_imported_and_the_card_is_safe(self):
        self.sony_card(proxies=True)
        self.run_app()
        self.assertEqual(self.dest_files(), ["C0001.MP4", "C0001S03.MP4", "C0002.MP4", "C0002S03.MP4",
                                             "DSC00001.ARW", "DSC00001.JPG", "DSC00002.ARW", "DSC00002.HIF",
                                             "DSC00003.ARQ"])
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.warnings(""), 0)
        rec = self.f.read_cards().popitem()[1]
        self.assertEqual(rec["skipped"], [])
        self.assertEqual((rec["photos"], rec["last"], rec["clips"]), (3, "100-0003", False))  # playback: stills

    def test_a_clip_not_uploaded_keeps_the_card_unsafe(self):
        self.sony_card()
        self.uploading(self.dest / "C0002.MP4")
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.assertNotIn("is safe to format", self.log())

    def test_video_only_card_without_dcim(self):
        """A camera used only for video may leave no DCIM folder: the card is still found, and named by its last clip."""
        self.sony_card(photos=False, proxies=True)
        self.run_app()
        self.assertEqual(self.dest_files(), ["C0001.MP4", "C0001S03.MP4", "C0002.MP4", "C0002S03.MP4"])
        self.assertEqual(self.state(), "safe")
        rec = self.f.read_cards().popitem()[1]
        self.assertEqual((rec["last"], rec["clips"]), ("C0002", True))
        self.assertEqual(self.f.last_photo(rec), "Last clip: C0002, " +
                         time.strftime("%-d %b %H:%M", time.localtime(T0 + 120)) + ".")

    def test_video_folders_on_a_mac_disk_are_ignored(self):
        self.f.filesystem = lambda vol: "apfs"
        self.sony_card(photos=False)
        self.run_app()
        self.assertEqual(self.dest_files(), [])
        self.assertEqual(self.states(), [])

    def test_video_type_left_out_of_the_settings(self):
        self.sony_card()
        self.config(extensions=[e for e in self.f.DEFAULT_EXTENSIONS if e != "mp4"])
        self.run_app()
        self.assertEqual(self.state(), "unimported")
        self.assertEqual(self.f.read_cards().popitem()[1]["skipped"], ["PRIVATE/M4ROOT/CLIP/C0001.MP4",
                                                                       "PRIVATE/M4ROOT/CLIP/C0002.MP4"])

    def test_unknown_files_in_the_video_folders_fail_closed(self):
        root = self.sony_card()
        self.photo(root / "PRIVATE/M4ROOT/CLIP", "C0003.XYZ")             # an unknown format
        self.photo(root / "PRIVATE/M4ROOT/THMBNL", "C0003T01.MP4")        # not a thumbnail
        (root / "PRIVATE/M4ROOT/NEWFOLDER").mkdir()
        self.photo(root / "PRIVATE/M4ROOT/NEWFOLDER", "C0004.MP4")         # video in a folder not known
        self.photo(root / "PRIVATE", "STILL.JPG")                          # a JPEG outside DCIM and THMBNL
        self.run_app()
        self.assertEqual(self.state(), "unimported")
        self.assertEqual(self.f.read_cards().popitem()[1]["skipped"], [
            "PRIVATE/STILL.JPG", "PRIVATE/M4ROOT/CLIP/C0003.XYZ", "PRIVATE/M4ROOT/NEWFOLDER/C0004.MP4",
            "PRIVATE/M4ROOT/THMBNL/C0003T01.MP4"])
        self.assertNotIn("is safe to format", self.log())

    def test_photos_and_clips_name_the_last_clip_too(self):
        """A clip taken after the last photo doesn't change it: messages name the last clip as well."""
        self.sony_card(shot=T0 + 3600)                                      # clips an hour after the photos
        self.run_app()
        rec = self.f.read_cards().popitem()[1]
        at = lambda t: time.strftime("%-d %b %H:%M", time.localtime(t))
        self.assertEqual((rec["last"], rec["last_clip"]), ("100-0003", "C0002"))
        self.assertEqual(self.f.last_photo(rec), f"Last photo: 100-0003, {at(T0)}. Last clip: C0002, {at(T0 + 3720)}.")
        notes = []
        self.f.notify = lambda headline, detail="", kind="start", card=None, *a, **kw: notes.append((headline, detail))
        shutil.rmtree(self.vols / "CARD")                                   # taken out once uploaded
        self.f.announce_safe(rec, None)
        self.assertIn("is fully uploaded", notes[-1][0])
        self.assertIn("if you haven't shot on it since", notes[-1][1])
        self.assertIn(f"its last photo in the camera should still be 100-0003, {at(T0)} and its last clip C0002, {at(T0 + 3720)}",
                      notes[-1][1])

    def test_video_folder_names_match_without_case(self):
        self.sony_card(photos=False)
        os.rename(self.vols / "CARD/PRIVATE/M4ROOT/CLIP", self.vols / "CARD/PRIVATE/M4ROOT/clip")
        os.rename(self.vols / "CARD/PRIVATE/M4ROOT", self.vols / "CARD/PRIVATE/m4root")
        self.assertEqual(sorted(p.name for p, _, _ in self.f.card_files(self.vols / "CARD", self.f.load_config())),
                         ["C0001.MP4", "C0002.MP4"])

    def test_unreadable_video_folder_keeps_the_photos(self):
        self.sony_card()
        real = Path.iterdir
        def iterdir(path):
            if path.name == "M4ROOT":
                raise PermissionError("no")
            return real(path)
        with unittest.mock.patch.object(Path, "iterdir", iterdir):
            roots = [r.name for r in self.f.media_roots(self.vols / "CARD")]
        self.assertEqual(roots, ["DCIM"])

    def test_toy_camera_photos_are_not_clips(self):
        d = self.vols / "CARD/SPIDCIM/100PHOTO"
        d.mkdir(parents=True)
        self.photo(d, "PICT0001.JPG")
        info = self.f.card_info(self.vols / "CARD", self.f.load_config())
        self.assertIsNone(info.get("last_clip"))
        self.assertFalse(info.get("clips"))

    def test_photo_only_card_says_photos_only(self):
        self.photo(self.card(folder="100MSDCF"), "DSC00001.ARW")
        self.run_app()
        rec = self.f.read_cards().popitem()[1]
        self.assertIsNone(rec["last_clip"])
        notes = []
        self.f.notify = lambda headline, detail="", kind="start", card=None, *a, **kw: notes.append((headline, detail))
        self.f.announce_safe(rec, None)
        self.assertIn("if you haven't shot on it since", notes[-1][1])
        self.assertNotIn("clip", notes[-1][1])

    def test_clips_with_an_empty_or_folderless_dcim_are_found(self):
        self.sony_card(name="EMPTY", photos=False)
        (self.vols / "EMPTY/DCIM").mkdir()                                  # empty DCIM
        self.sony_card(name="ODD", photos=False, shot=T0 + 86400)
        (self.vols / "ODD/DCIM/MISC").mkdir(parents=True)                   # no camera folder in it
        self.run_app()
        self.assertEqual(self.states(), ["safe", "safe"])
        self.assertEqual(len([n for n in self.dest_files() if n.startswith("C000")]), 4, self.dest_files())

    def test_older_sony_mp4_in_mp_root(self):
        d = self.vols / "CARD/MP_ROOT/100ANV01"
        d.mkdir(parents=True)
        self.photo(d, "MAH00001.MP4")
        self.photo(d, "MAH00001.THM")
        self.run_app()
        self.assertEqual(self.dest_files(), ["MAH00001.MP4"])
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.f.read_cards().popitem()[1]["last"], "100-0001")

    def test_avchd(self):
        self.photo(self.card(folder="100MSDCF"), "DSC00001.JPG")
        root = self.vols / "CARD/PRIVATE/AVCHD/BDMV"
        for sub in ("STREAM", "CLIPINF", "PLAYLIST"):
            (root / sub).mkdir(parents=True)
        self.photo(root / "STREAM", "00000.MTS")
        self.photo(root / "STREAM", "00001.MTS")
        self.photo(root / "CLIPINF", "00000.CPI")
        self.photo(root / "PLAYLIST", "00000.MPL")
        self.photo(root, "INDEX.BDM")
        self.photo(root, "MOVIEOBJ.BDM")
        self.run_app()
        self.assertEqual(self.dest_files(), ["00000.MTS", "00001.MTS", "DSC00001.JPG"])
        self.assertEqual(self.state(), "safe")

    def test_clips_from_two_cards_with_the_same_names_are_both_kept(self):
        """Clip numbers can start again on another card: neither clip is overwritten or skipped."""
        self.sony_card(name="A", photos=False)
        self.sony_card(name="B", photos=False, shot=T0 + 86400)
        self.run_app()
        self.assertEqual(len([n for n in self.dest_files() if n.startswith("C0001")]), 2, self.dest_files())
        self.assertEqual(self.states(), ["safe", "safe"])


class OtherCameras(Importer):
    """Cards from other makes, laid out as their cameras do (DCF: DCIM/100XXXXX). None tested with a real camera."""
    extensions = None       # the defaults a new install gets

    def setUp(self):
        super().setUp()
        cfg = json.loads((self.home / "config.json").read_text())
        cfg["extensions"] = self.f.DEFAULT_EXTENSIONS
        (self.home / "config.json").write_text(json.dumps(cfg))

    LAYOUTS = {
        "Canon": ("100CANON", ["IMG_0001.CR3", "IMG_0001.JPG", "MVI_0002.MP4"]),
        "Nikon": ("100NCZ_6", ["DSC_0001.NEF", "DSC_0001.JPG", "DSC_0002.MOV"]),
        "Sony": ("100MSDCF", ["DSC00001.ARW", "DSC00001.JPG", "DSC00002.HEIF"]),
        "Panasonic": ("100_PANA", ["P1000001.RW2", "P1000001.JPG", "P1000002.MP4"]),
        "OM System": ("100OMSYS", ["P1010001.ORF", "P1010001.JPG"]),
        "Pentax": ("100_0101", ["IMGP0001.PEF", "IMGP0001.DNG", "IMGP0001.JPG"]),
        "Leica": ("100LEICA", ["L1000001.DNG", "L1000001.JPG"]),
        "Ricoh GR": ("100RICOH", ["R0000001.DNG", "R0000001.JPG"]),
        "GoPro": ("100GOPRO", ["GOPR0001.JPG", "GX010001.MP4"]),
        "DJI": ("100MEDIA", ["DJI_0001.DNG", "DJI_0001.JPG", "DJI_0002.MP4"]),
    }

    def test_each_make_is_imported(self):
        for make, (folder, names) in self.LAYOUTS.items():
            d = self.card(name=make.replace(" ", "_"), folder=folder)
            for n in names:
                self.photo(d, n)
        self.run_app()
        recs = {r["volume"]: r for r in self.f.read_cards().values()}
        for make, (folder, names) in self.LAYOUTS.items():
            with self.subTest(make):
                for n in names:
                    self.assertTrue((self.dest / n).exists(), n)
                self.assertEqual(recs[make.replace(" ", "_")]["state"], "safe")

    def test_last_photo_is_named_as_in_playback(self):
        d = self.card(folder="100CANON")
        self.photo(d, "IMG_0041.CR3")
        self.photo(d, "IMG_0042.CR3")
        self.run_app()
        self.assertEqual([r["last"] for r in self.f.read_cards().values()], ["100-0042"])

    def test_fujifilm_still_found_on_any_file_system(self):
        self.f.filesystem = lambda vol: "apfs"
        self.photo(self.card(folder="100_FUJI"), "DSCF0001.RAF")
        self.photo(self.card(name="RENAMED", folder="MYPHOTOS"), "DSCF0002.RAF")
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0002.RAF"])

    def charmera(self, name="NO NAME"):
        """A Kodak Charmera: pictures straight in DCIM (no camera folder), a few more in SPIDCIM."""
        dcim = self.vols / name / "DCIM"
        dcim.mkdir(parents=True)
        spi = self.vols / name / "SPIDCIM"
        spi.mkdir()
        return dcim, spi

    def test_camera_writing_straight_into_dcim_is_imported(self):
        dcim, spi = self.charmera()
        self.photo(dcim, "PICT0000.jpg")
        self.photo(dcim, "MOVI0011.avi", when=T0 + 5)
        self.photo(spi, "SPI00.jpg", when=T0 + 9)
        self.f.extensions = None
        self.config(extensions=self.f.DEFAULT_EXTENSIONS)
        self.run_app()
        self.assertEqual(self.dest_files(), ["MOVI0011.avi", "PICT0000.jpg", "SPI00.jpg"])
        self.assertNotIn("No photos on your", self.log())

    def test_flat_dcim_on_a_mac_disk_or_without_media_is_not_a_card(self):
        dcim, _ = self.charmera("Backup")
        self.photo(dcim, "PICT0000.jpg")
        dcim2, _ = self.charmera("EMPTYISH")
        (dcim2 / "notes.xyz").write_bytes(b"x")
        self.f.removable = lambda vol: vol.name != "Backup"
        self.run_app()
        self.assertEqual(self.dest_files(), [])

    def test_unknown_files_in_a_flat_dcim_never_make_the_card_safe(self):
        dcim, spi = self.charmera()
        self.photo(dcim, "PICT0000.jpg")
        self.photo(dcim, "CLIP0001.xyz")        # a format nobody listed
        self.run_app()
        self.assertEqual(self.dest_files(), ["PICT0000.jpg"])
        self.assertNotIn("safe to format", self.log())
        self.assertIn("CLIP0001.xyz", self.log())

    def test_not_a_camera_card(self):
        self.photo(self.card(name="Backup_SSD", folder="Camera"), "IMG_0001.JPG")   # phone-style folder
        self.photo(self.card(name="Archive", folder="2024 Holidays"), "IMG_0002.JPG")
        (self.vols / "USB_STICK").mkdir()
        self.photo(self.vols / "USB_STICK", "IMG_0003.JPG")                           # no DCIM at all
        self.run_app()
        self.assertEqual(self.dest_files(), [])
        self.assertEqual(self.states(), [])

    def test_camera_folders_on_a_mac_disk_are_ignored(self):
        """A drive formatted for the Mac (APFS, HFS+) with an old card copied onto it is not a card."""
        self.f.filesystem = lambda vol: "apfs"
        self.photo(self.card(name="Archive", folder="100CANON"), "IMG_0001.CR3")
        self.photo(self.card(name="iPhone_dump", folder="100APPLE"), "IMG_0002.HEIC")
        self.run_app()
        self.assertEqual(self.dest_files(), [])

    def test_external_exfat_drive_is_not_a_card(self):
        """Backup SSDs are often exFAT too: only removable media (cards) count."""
        self.f.filesystem = lambda vol: "exfat"
        self.f.removable = lambda vol: False
        self.photo(self.card(name="Backup_SSD", folder="100CANON"), "IMG_0001.CR3")
        self.run_app()
        self.assertEqual(self.dest_files(), [])

    def test_exfat_card(self):
        self.f.filesystem = lambda vol: "exfat"
        self.photo(self.card(folder="100CANON"), "IMG_0001.CR3")
        self.run_app()
        self.assertEqual(self.dest_files(), ["IMG_0001.CR3"])

    def install_config(self, data, config=None):
        """Run install.sh's settings step (only that: it writes nothing outside data)."""
        import subprocess
        script = (REPO / "install.sh").read_text().split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
        data.mkdir(exist_ok=True)
        shutil.copy(REPO / "fuji_import.py", data)
        if config is not None:
            (data / "config.json").write_text(json.dumps(config))
        subprocess.run([sys.executable, "-", str(data), str(self.dest)], input=script, text=True, check=True,
                       capture_output=True, env={**os.environ, "HOME": str(self.t)})
        return json.loads((data / "config.json").read_text())

    def test_install_offers_the_same_file_types(self):
        self.assertEqual(self.install_config(self.t / "new")["extensions"], self.f.DEFAULT_EXTENSIONS)

    def test_update_adds_new_types_and_keeps_removed_ones_removed(self):
        before = {"destination": str(self.dest), "extensions": ["jpg", "raf", "hif", "mp4", "xyz"]}   # took out mov
        cfg = self.install_config(self.t / "old", before)
        self.assertIn("cr3", cfg["extensions"])
        self.assertIn("xyz", cfg["extensions"])
        self.assertNotIn("mov", cfg["extensions"])
        cfg["extensions"].remove("cr3")                 # and now cr3 too
        cfg = self.install_config(self.t / "old", cfg)
        self.assertNotIn("cr3", cfg["extensions"])
        self.assertNotIn("mov", cfg["extensions"])

    def test_mount_table_is_read(self):
        table = ("/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)\n"
                 "/dev/disk4s1 on /Volumes/NO NAME (msdos, local, nodev, nosuid, noowners, noatime)\n"
                 "/dev/disk5s1 on /Volumes/EOS_DIGITAL (exfat, local, nodev, nosuid, noowners)\n")
        self.assertEqual(self.f.parse_mounts(table), {"/": "apfs", "/Volumes/NO NAME": "msdos",
                                                      "/Volumes/EOS_DIGITAL": "exfat"})



class NotImported(Importer):
    """Media the app doesn't import stays on the card: the card is never called safe, it asks to check."""
    extensions = ["jpg", "raf", "mp4"]

    def test_type_left_out_of_the_settings(self):
        d = self.card()
        self.photo(d, "DSCF0001.RAF")
        self.photo(d, "DSCF0002.MOV")             # mov not in this config
        self.photo(d, "DSCF0003.WAV")             # voice memo
        self.run_app()
        self.assertEqual(self.state(), "unimported")
        self.assertEqual(self.f.read_cards().popitem()[1]["skipped"], ["DCIM/100_FUJI/DSCF0002.MOV",
                                                                       "DCIM/100_FUJI/DSCF0003.WAV"])
        self.config(extensions=["jpg", "raf", "mov", "wav"])
        self.run_app()
        self.assertEqual(self.state(), "safe")

    def test_camera_files_that_are_not_photos_are_ignored(self):
        d = self.card()
        self.photo(d, "DSCF0001.RAF")
        self.photo(self.vols / "CARD/DCIM", "._DSCF0002.MOV")
        (self.vols / "CARD/MISC").mkdir()
        self.photo(self.vols / "CARD/MISC", "AUTPRINT.MRK")
        (self.vols / "CARD/.Spotlight-V100").mkdir()
        self.photo(self.vols / "CARD/.Spotlight-V100", "store.MOV")
        self.run_app()
        self.assertEqual(self.state(), "safe")


class Identity(Importer):
    """A waiting file is followed, or a card told apart, only when it is really the same one."""

    def wait_for(self, *names):
        folder = self.card()
        photos = [self.photo(folder, n) for n in names]
        self.uploads("uploading")
        self.run_app()
        return photos

    def test_new_folder_then_old_one_deleted_is_not_followed(self):
        """Another folder chosen, the old one deleted before its uploads finished: a photo of the same name and
        size in the new folder is not the deleted one."""
        photos = self.wait_for("DSCF0001.RAF")
        new = self.cloud / "Other"
        new.mkdir()
        self.photo(new, "DSCF0001.RAF", os.urandom(photos[0].stat().st_size))
        self.config(destination=str(new), destination_inode=new.stat().st_ino)
        shutil.rmtree(self.dest)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_renamed_folder_with_the_photo_replaced_is_not_followed(self):
        photos = self.wait_for("DSCF0001.RAF")
        self.config(destination_inode=self.dest.stat().st_ino)
        renamed = self.cloud / "Photos 2026"
        self.dest.rename(renamed)
        (renamed / "DSCF0001.RAF").write_bytes(os.urandom(photos[0].stat().st_size))
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_same_size_edit_before_upload_asks_to_check(self):
        photos = self.wait_for("DSCF0001.RAF")
        p = self.dest / "DSCF0001.RAF"
        p.write_bytes(os.urandom(p.stat().st_size))
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_two_cards_alike_but_for_their_photos(self):
        """Same volume name and capacity, first photo with the same name and size (counter reset, uncompressed
        RAW): still two cards."""
        a = self.photo(self.card(), "DSCF0001.RAF")
        self.run_app()
        a.unlink()
        self.photo(self.card(), "DSCF0001.RAF", os.urandom(a.stat().st_size if a.exists() else 3012))
        self.run_app()
        self.assertEqual(len(self.f.read_cards()), 2)

    def test_no_hard_links_still_never_overwrites(self):
        """Some folders can't take hard links: the copy is then created, never written over an existing file."""
        def no_links(a, b):
            raise OSError(18, "Cross-device link")
        real = os.link
        os.link = no_links
        self.addCleanup(setattr, os, "link", real)
        (self.dest / "DSCF0001.RAF").write_bytes(b"someone else's photo")
        p = self.photo(self.card(), "DSCF0001.RAF")
        self.run_app()
        self.assertEqual((self.dest / "DSCF0001.RAF").read_bytes(), b"someone else's photo")
        copies = list(self.dest.glob("DSCF0001_*.RAF"))
        self.assertEqual([self.sha(c) for c in copies], [self.sha(p)])
        self.assertEqual(list(self.f.STAGING.iterdir()), [])

    def test_file_appearing_while_copying_is_not_overwritten(self):
        """Nextcloud can put a file in the folder at any moment, between "is the name free?" and the copy."""
        target = self.dest / "DSCF0001.RAF"
        real_exists, real_link, calls = Path.exists, os.link, []

        def stale_exists(path):
            if path == target and len(calls) < 2:
                calls.append(path)
                if not real_exists(path):
                    path.write_bytes(b"arrived from Nextcloud")
                return False        # the check ran just before the file arrived
            return real_exists(path)

        def no_links(a, b):
            raise OSError(18, "Cross-device link")
        Path.exists, os.link = stale_exists, no_links
        self.addCleanup(setattr, Path, "exists", real_exists)
        self.addCleanup(setattr, os, "link", real_link)
        p = self.photo(self.card(), "DSCF0001.RAF")
        self.run_app()
        self.assertEqual(target.read_bytes(), b"arrived from Nextcloud")
        self.assertEqual([self.sha(c) for c in self.dest.glob("DSCF0001_*.RAF")], [self.sha(p)])

    def test_renamed_folder_is_followed_only_if_it_is_the_same_folder(self):
        """History from before checksums: name and size are all there is, so the folder must be the same one."""
        photos = self.wait_for("DSCF0001.RAF")
        ledger = self.home / "imported.txt"
        ledger.write_text("".join(l + "\n" for l in ledger.read_text().splitlines() if not l.startswith("sha|")))
        shutil.rmtree(self.cloud / "FujiImport")
        new = self.cloud / "Other"
        new.mkdir()
        self.photo(new, "DSCF0001.RAF", os.urandom(photos[0].stat().st_size))
        self.config(destination=str(new), destination_inode=new.stat().st_ino)
        shutil.rmtree(self.dest)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")


class SafeMeansConfirmed(Importer):
    """A card is safe only when every file on it was seen uploaded: never because nothing says otherwise."""

    def test_crash_between_copy_and_record_leaves_files_waiting(self):
        """Power cut, kernel panic, or macOS ending the app at shutdown, mid-import."""
        folder = self.card()
        for i in (1, 2, 3):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("waiting")
        real, calls = self.f.append_durably, []

        def dying(path, line):
            real(path, line)
            calls.append(line)
            if len(calls) == 6:                     # all 3 recorded as imported: killed before the end of the card
                raise SystemExit("killed")
        self.f.append_durably = dying
        with self.assertRaises(SystemExit):
            self.run_app()
        self.f.append_durably = real
        waiting = [Path(p).name for b in self.f.load_pending() for p in b["files"]]
        self.assertEqual(waiting, ["DSCF0001.RAF", "DSCF0002.RAF", "DSCF0003.RAF"])
        self.run_app()
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.assertNotIn("safe to format", self.log())
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")

    def lose_this_mac(self):
        for n in ("imported.txt", "confirmed.txt", "pending.json", "cards.json", "check.json"):
            (self.home / n).unlink(missing_ok=True)

    def test_history_restored_from_backup_is_not_proof_of_upload(self):
        """Another Mac, or this one reinstalled: its history came back from Nextcloud, the photos never did."""
        folder = self.card()
        for i in (1, 2):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("waiting")
        self.run_app()
        self.lose_this_mac()
        for p in self.dest.iterdir():
            p.unlink()
        self.run_app()
        self.assertEqual(self.dest_files(), [])        # not imported again: the history is right about that
        self.assertEqual(self.state(), "unconfirmed")
        self.assertNotIn("safe to format", self.log())
        self.assertEqual(self.warnings("Couldn't confirm the upload"), 1)

    def test_history_restored_and_photos_on_nextcloud_is_safe(self):
        folder = self.card()
        for i in (1, 2):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("waiting")
        self.run_app()
        self.lose_this_mac()
        self.uploads("uploaded")                       # the photos did reach the server after all
        self.run_app()
        self.assertEqual(self.state(), "safe")

    def test_confirmations_reach_another_mac(self):
        folder, photos = self.safe_card()
        self.lose_this_mac()
        shutil.rmtree(self.dest)                       # culled on Nextcloud after the upload
        self.dest.mkdir()
        self.run_app()
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.dest_files(), [])

    def test_check_belongs_to_the_photo_not_the_card(self):
        """Deleting the first photo on the camera makes the card look like another one: the warning stays."""
        folder = self.card()
        p = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2, 3)]
        self.uploads("uploading")
        self.run_app()
        (self.dest / "DSCF0003.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        p[0].unlink()
        self.run_app()
        self.assertEqual(self.states(), ["check", "check"])
        self.assertNotIn("safe to format", self.log())

    def test_backup_slot_card_with_the_same_photos(self):
        """The X-T4 in Backup mode writes the same photos to both slots: both cards need checking."""
        a = self.card("SLOT1")
        for i in (1, 2):
            self.photo(a, f"DSCF{i:04d}.RAF", data=f"photo{i}".encode() * 500)
        self.uploads("uploading")
        self.run_app()
        (self.dest / "DSCF0002.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        b = self.card("SLOT2")
        for i in (1, 2):
            self.photo(b, f"DSCF{i:04d}.RAF", data=f"photo{i}".encode() * 500)
        self.photo(self.vols / "SLOT2", "pad.txt")
        self.run_app()
        self.assertEqual({r["volume"]: r["state"] for r in self.f.read_cards().values()},
                         {"SLOT1": "check", "SLOT2": "check"})

    def test_check_clears_once_the_photo_is_back(self):
        folder = self.card()
        p = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2)]
        self.uploads("uploading")
        self.run_app()
        (self.dest / "DSCF0002.RAF").rename(self.t / "DSCF0002.RAF")    # moved out before upload
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        (self.t / "DSCF0002.RAF").rename(self.dest / "DSCF0002.RAF")    # and put back
        self.run_app()
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.f.load_checks(), {})

    def test_local_inside_the_cloud_folder_is_not_uploaded(self):
        self.photo(self.card(), "DSCF0001.RAF")
        self.uploads("local")
        self.run_app()
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")

    def test_local_inside_icloud_drive_is_not_uploaded(self):
        """iCloud Drive lives in ~/Library/Mobile Documents, not CloudStorage: still a cloud drive, so a file it
        reports as only on this Mac is waiting, never final."""
        icloud = self.t / "Library/Mobile Documents/com~apple~CloudDocs/Photos"
        icloud.mkdir(parents=True)
        self.assertEqual(self.f.cloud_root(icloud), self.t / "Library/Mobile Documents/com~apple~CloudDocs")
        self.config(destination=str(icloud), destination_inode=icloud.stat().st_ino)
        self.photo(self.card(), "DSCF0001.RAF")
        self.uploads("local")
        self.run_app()
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")

    def test_local_folder_outside_the_cloud_is_final(self):
        plain = self.t / "Pictures"
        plain.mkdir()
        self.config(destination=str(plain), destination_inode=plain.stat().st_ino)
        self.photo(self.card(), "DSCF0001.RAF")
        self.uploads("local")
        self.run_app()
        self.assertEqual(self.state(), "safe")

    def test_file_unreadable_during_the_check_keeps_waiting(self):
        self.photo(self.card(), "DSCF0001.RAF")
        self.uploads("uploading")
        self.run_app()
        p = self.dest / "DSCF0001.RAF"
        p.write_bytes(os.urandom(p.stat().st_size))    # same-size edit
        real = self.f.digest

        def failing(path, nocache=True):
            if str(path).startswith(str(self.dest)):
                raise OSError(5, "Input/output error")
            return real(path, nocache)
        self.f.digest = failing
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.f.digest = real
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_unknown_file_type_is_not_ignored(self):
        self.config(extensions=self.f.DEFAULT_EXTENSIONS)
        d = self.card(folder="100NCZ_9")
        self.photo(d, "DSC_0001.NEF")
        self.photo(d, "DSC_0002.NEV")                  # Nikon N-RAW video
        self.photo(d, "DSC_0003.JXL")
        self.photo(self.vols / "CARD", "NOEXTENSION")
        self.run_app()
        self.assertEqual(self.state(), "unimported")
        self.assertEqual(sorted(self.f.read_cards().popitem()[1]["skipped"]),
                         ["DCIM/100NCZ_9/DSC_0002.NEV", "DCIM/100NCZ_9/DSC_0003.JXL", "NOEXTENSION"])

    def test_voice_memo_is_imported_by_default(self):
        self.config(extensions=self.f.DEFAULT_EXTENSIONS)
        d = self.card()
        self.photo(d, "DSCF0001.RAF")
        self.photo(d, "DSCF0001.WAV")
        self.run_app()
        self.assertEqual(self.dest_files(), ["DSCF0001.RAF", "DSCF0001.WAV"])
        self.assertEqual(self.state(), "safe")

    def test_state_from_an_earlier_version(self):
        """Before the confirmed list: imported here and not waiting meant uploaded; checks were kept per card."""
        self.f.RECHECK_EVERY = float("inf")     # the migration alone, without looking for the file again
        folder = self.card()
        p = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2, 3)]
        self.uploads("uploading")
        self.run_app()
        self.uploading(self.dest / "DSCF0003.RAF")
        self.run_app("--check")                        # 1 and 2 uploaded, 3 waiting
        keys = {Path(k.split("|")[0]).stem: k for k in self.f.read_cards().popitem()[1]["keys"]}
        (self.home / "confirmed.txt").unlink()         # as the earlier version left things
        (self.home / "check.json").unlink(missing_ok=True)
        with self.f.card_db() as data:
            for rec in data["cards"].values():
                rec["unconfirmed"] = [keys["DSCF0002"]]
        self.run_app("--check")
        self.assertEqual(sorted((self.home / "confirmed.txt").read_text().split()), [keys["DSCF0001"]])
        self.assertEqual(list(self.f.load_checks()), [keys["DSCF0002"]])
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")

    def test_backups_are_not_written_on_every_check_while_uploading(self):
        """Each backup is a new file in Nextcloud holding the whole history: one per 15-second check would pile up."""
        folder = self.card()
        for i in range(1, 21):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("uploading")
        self.run_app()
        backups = lambda: len(list((self.cloud / "FujiImport").glob("backup-*.json")))
        after_import = backups()
        for i in range(2, 21, 2):                       # a few more files reach the server before each check
            self.uploads("uploading", **{str(self.dest / f"DSCF{j:04d}.RAF"): "uploaded" for j in range(1, i)})
            self.run_app("--check")
        self.assertLessEqual(backups(), after_import + 1)
        self.uploads("uploaded")
        self.run_app("--check")                         # all done: the confirmations are backed up
        self.assertEqual(self.state(), "safe")
        latest = self.f.latest_backup(self.cloud / "FujiImport")[1]
        self.assertEqual(len(latest["confirmed"]), 20)

    def test_card_cleared_while_inserted_is_announced_safe(self):
        """A "please check" that clears while the card stays in must be followed by "safe", not left as the last word."""
        folder = self.card()
        for i in (1, 2, 3):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("uploading")
        self.run_app()
        hidden = self.t / "hidden"
        shutil.move(self.dest / "DSCF0002.RAF", hidden)    # Nextcloud briefly shows the folder without it
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        shutil.move(hidden, self.dest / "DSCF0002.RAF")
        self.run_app()                                  # the 5-minute run, card still inserted
        self.assertEqual(self.state(), "safe")
        self.assertIn("safe to format", self.log())

class Eject(Importer):
    """A safe card is ejected; when it can't be, the headline says so and Fuji Import tries again later."""

    def setUp(self):
        super().setUp()
        self.notes = []
        self.f.notify = lambda headline, detail="", kind="start", card=None, actions=(), phase=None, **_: self.notes.append((headline, detail))
        self.f.EJECT_WAIT = 0
        self.mount = self.card("EJ").parent.parent
        self.rec = {"id": "card-1", "mount": str(self.mount), "photos": 1, "last": "DSCF0001.JPG",
                    "last_shot": T0, "size": 32e9, "state": "safe", "keys": ["DSCF0001.JPG|1|1"], "skipped": [], "seen": T0}
        self.f.card_info = lambda mount, cfg: {"id": "card-1", "keys": ["DSCF0001.JPG|1|1"], "skipped": []}
        self.f.card_name = lambda rec: "32 GB card"
        self.runs = []
        os.environ["FUJI_IMPORT_LOCKED"] = "0"
        self.addCleanup(os.environ.pop, "FUJI_IMPORT_LOCKED", None)

    def diskutil(self, *answers):
        """diskutil eject answers these (returncode, stderr) in turn; other commands run for real."""
        real, queue = self.f.subprocess.run, list(answers)

        def run(cmd, *a, **k):
            if cmd[:2] == ["diskutil", "eject"]:
                self.runs.append(cmd)
                code, err = queue.pop(0) if queue else (0, "")
                return self.f.subprocess.CompletedProcess(cmd, code, "", err)
            return real(cmd, *a, **k)
        patch = unittest.mock.patch.object(self.f.subprocess, "run", run)
        patch.start()
        self.addCleanup(patch.stop)

    def test_holder_in_words(self):
        h = self.f.eject_holder
        self.assertEqual(h("Unmount was dissented by PID 412 (/System/Library/CoreServices/loginwindow.app/"
                           "Contents/MacOS/loginwindow)"), "macOS refused to release it")
        self.assertEqual(h("dissented by PID 88 (/System/Library/Frameworks/CoreServices.framework/mds_stores)"),
                         "Spotlight is using it")
        self.assertEqual(h("dissented by PID 9 (/Applications/Lightroom.app/Contents/MacOS/Lightroom)"),
                         "Lightroom is using it")
        self.assertIsNone(h("Volume EJ on disk4s1 failed to unmount"))

    def test_ejected_says_take_it_out(self):
        self.diskutil((0, ""))
        self.f.announce_safe(self.rec, self.f.eject(self.rec, {}))
        self.assertEqual(self.notes[-1][0], "✅ Your 32 GB card is safe to format")
        self.assertIn("Ejected, you can take it out", self.notes[-1][1])
        self.assertFalse(self.rec["eject_pending"])

    def test_held_card_retried_then_named_in_headline(self):
        msg = "Unmount was dissented by PID 412 (/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow)"
        self.diskutil(*[(1, msg)] * self.f.EJECT_TRIES)
        self.f.announce_safe(self.rec, self.f.eject(self.rec, {}))
        self.assertEqual(len(self.runs), self.f.EJECT_TRIES)
        headline, detail = self.notes[-1]
        self.assertIn("not ejected", headline)
        self.assertIn("macOS refused to release it", detail)
        self.assertIn("Eject it in the Finder", detail)
        self.assertTrue(self.rec["eject_pending"])

    def test_second_try_succeeds(self):
        self.diskutil((1, "dissented by PID 88 (/x/mds_stores)"), (0, ""))
        self.assertIs(self.f.eject(self.rec, {}), True)
        self.assertEqual(len(self.runs), 2)

    def test_locked_screen_waits_for_unlock(self):
        self.diskutil()
        os.environ["FUJI_IMPORT_LOCKED"] = "1"
        self.f.announce_safe(self.rec, self.f.eject(self.rec, {}))
        self.assertEqual(self.runs, [])                     # not even tried: macOS would refuse
        self.assertIn("not ejected", self.notes[-1][0])
        self.assertIn("unlock", self.notes[-1][1])
        self.assertTrue(self.rec["eject_pending"])
        os.environ["FUJI_IMPORT_LOCKED"] = "0"              # unlocked: the next check ejects it and says so
        self.f.retry_eject(self.rec, {})
        self.assertEqual(len(self.runs), 1)
        self.assertFalse(self.rec["eject_pending"])
        self.assertIn("you can take it out", self.notes[-1][1])
        self.assertNotIn("not ejected", self.notes[-1][0])

    def test_card_gone_says_nothing_about_ejecting(self):
        self.diskutil()
        shutil.rmtree(self.mount)
        self.f.announce_safe(self.rec, self.f.eject(self.rec, {}))
        self.assertEqual(self.notes[-1][0], "✅ Your 32 GB card is fully uploaded")
        self.assertNotIn("eject", self.notes[-1][1].lower())
        self.assertEqual(self.runs, [])

    def test_retry_on_a_card_still_uploading_never_says_safe(self):
        self.diskutil((0, ""))
        self.rec.update(state="uploading", count=1, eject_pending=True)
        self.f.can_come_out = lambda rec, cfg: True
        self.f.retry_eject(self.rec, {})
        self.assertIn("Don't format your", self.notes[-1][0])
        self.assertNotIn("safe to format", self.notes[-1][0])
        self.assertFalse(self.rec["eject_pending"])


class CardsComeOut(Importer):
    """Ejecting moves the card out of the volumes folder, as taking it out of the reader would."""

    def setUp(self):
        super().setUp()
        self.config(eject_when_done=True)
        self.out = self.t / "out"                   # where a card goes when it is taken out of the reader
        self.out.mkdir()
        os.environ["FUJI_IMPORT_LOCKED"] = "0"
        self.addCleanup(os.environ.pop, "FUJI_IMPORT_LOCKED", None)
        self.ejects = 0
        real = self.f.subprocess.run

        def run(cmd, *a, **k):      # diskutil eject: the card disappears from /Volumes
            if list(cmd[:2]) == ["diskutil", "eject"]:
                self.ejects += 1
                shutil.move(cmd[2], self.out / Path(cmd[2]).name)
                return self.f.subprocess.CompletedProcess(cmd, 0, "", "")
            return real(cmd, *a, **k)
        patch = unittest.mock.patch.object(self.f.subprocess, "run", run)
        patch.start()
        self.addCleanup(patch.stop)

    def reinsert(self, name="CARD"):
        """Taken out a while ago and put back (on a Mac, a new insertion is told by its IORegistry entry)."""
        shutil.move(str(self.out / name), str(self.vols / name))
        with self.f.card_db() as data:
            for rec in data["cards"].values():
                rec["seen"] -= 3600
        return self.vols / name / "DCIM" / "100_FUJI"

    def since(self, mark):
        return self.log()[mark:]

    def copied_card(self, n=3):
        folder = self.card()
        for i in range(1, n + 1):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("uploading")
        self.run_app()
        return folder


class EarlyRemoval(CardsComeOut):
    """Once every photo is copied to this Mac and checked, the card is ejected and can come out while the upload
    goes on. It is never called safe to format until every file is confirmed on Nextcloud, and once it is out,
    "safe" is only said about what was imported, with what to check in the camera."""

    def test_copied_card_is_ejected_and_not_called_safe(self):
        self.copied_card()
        self.assertEqual(self.state(), "uploading")
        self.assertFalse((self.vols / "CARD").exists())
        self.assertEqual(self.ejects, 1)
        self.assertIn("Ejected, you can take it out", self.log())
        self.assertIn("Don't format your", self.log())
        self.assertNotIn("safe to format", self.log())
        self.assertNotIn("is fully uploaded", self.log())
        self.assertEqual(len(self.dest_files()), 3)

    def test_uploaded_after_removal_says_what_to_check_not_plain_safe(self):
        self.copied_card()
        mark = len(self.log())
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        said = self.since(mark)
        self.assertIn("is fully uploaded", said)
        self.assertIn("All 3 files imported on", said)
        self.assertIn("only if you haven't shot on it since", said)
        self.assertIn("its last photo in the camera should still be 100-0003", said)
        self.assertIn("Insert the card to check", said)
        self.assertNotIn("safe to format", said)

    def test_reinserted_unchanged_after_upload_is_safe_to_format(self):
        self.copied_card()
        self.uploads("uploaded")
        self.run_app("--check")
        self.reinsert()
        mark = len(self.log())
        self.run_app()
        self.assertIn("safe to format", self.since(mark))
        self.assertEqual(self.ejects, 2)

    def test_photos_taken_after_removal_make_it_unsafe_again(self):
        self.copied_card()
        self.uploads("uploaded")
        self.run_app("--check")
        folder = self.reinsert()
        new = self.photo(folder, "DSCF0004.RAF")
        self.uploads("uploaded", **{str(self.dest / new.name): "uploading"})
        mark = len(self.log())
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.assertIn("DSCF0004.RAF", self.dest_files())
        self.assertNotIn("safe to format", self.since(mark))
        self.assertIn("Ejected, you can take it out", self.since(mark))

    def test_card_reinserted_while_uploading_is_told_copied_again(self):
        self.copied_card()
        self.reinsert()
        mark = len(self.log())
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.assertIn("Ejected, you can take it out", self.since(mark))
        self.assertNotIn("safe to format", self.since(mark))
        self.assertEqual(self.ejects, 2)

    def test_turned_off_keeps_the_card_in_until_safe(self):
        self.config(eject_when_copied=False)
        self.copied_card()
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertIn("Every file is copied to this Mac and checked", self.log())
        self.assertIn("so you can eject the card and take it out", self.log())
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertFalse((self.vols / "CARD").exists())
        self.assertIn("safe to format", self.log())

    def test_card_still_needed_is_not_ejected(self):
        """A file Fuji Import doesn't import (here outside DCIM): the card is needed to copy it by hand."""
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        (self.vols / "CARD" / "PRIVATE").mkdir()
        (self.vols / "CARD" / "PRIVATE" / "CLIP0001.XYZ").write_bytes(b"x")
        self.uploads("uploading")
        self.run_app()
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertEqual(self.ejects, 0)
        self.assertIn("Don't format your", self.log())
        self.assertNotIn("Ejected, you can take it out", self.log())

    def test_locked_mac_ejects_after_unlock_and_still_says_copied(self):
        os.environ["FUJI_IMPORT_LOCKED"] = "1"
        self.copied_card()
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertIn("Not ejected: ", self.log())
        os.environ["FUJI_IMPORT_LOCKED"] = "0"
        mark = len(self.log())
        self.run_app("--check")
        self.assertFalse((self.vols / "CARD").exists())
        self.assertIn("Ejected, you can take it out", self.since(mark))
        self.assertNotIn("safe to format", self.since(mark).replace('"safe to format" notification', ""))

    def test_upload_failing_after_removal_still_says_do_not_format(self):
        self.copied_card()
        self.f.ERROR_GRACE = 0
        self.uploads("error:quota exceeded")
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.assertEqual(self.warnings("Don't format your"), 1)
        self.assertIn("quota exceeded", self.log())
        self.assertNotIn("safe to format", self.log())

    def put_back_with_a_new_photo(self):
        """Taken out after the copy, a photo shot in the camera, and put back: same card id (serial or first photo)."""
        folder = self.reinsert()
        return self.photo(folder, "DSCF0004.RAF")

    def test_put_back_changed_is_never_called_safe_from_the_old_scan(self):
        self.copied_card()
        self.uploads("uploaded")
        self.put_back_with_a_new_photo()
        mark = len(self.log())
        self.run_app("--check")             # uploads of the first 3 confirmed while the changed card is in
        self.assertNotIn("safe to format", self.since(mark))
        self.assertNotIn("is fully uploaded", self.since(mark))
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertEqual(self.ejects, 1)
        self.run_app()                      # the next run imports the new photo
        self.assertIn("DSCF0004.RAF", self.dest_files())
        self.assertEqual(self.state(), "safe")
        self.assertIn("safe to format", self.since(mark))

    def test_put_back_changed_while_the_run_waits_on_uploads_is_imported(self):
        """The run that copied the card is still watching its uploads; the run started by the re-insertion finds it
        holding the lock and stops. The waiting run must import the new photo, not call the card safe."""
        self.f.UPLOAD_WAIT = 600
        sleeps = []

        def sleep(seconds):
            if seconds != 15:               # not the wait between upload checks
                return
            sleeps.append(seconds)
            if len(sleeps) > 50:
                raise RuntimeError("still waiting:\n" + self.log())
            if len(sleeps) == 1:
                self.put_back_with_a_new_photo()
                self.uploads("uploaded")        # the first 3 finish uploading now, so does the new one once copied
        patch = unittest.mock.patch.object(self.f.time, "sleep", sleep)
        patch.start()
        self.addCleanup(patch.stop)
        self.copied_card()
        self.assertIn("DSCF0004.RAF", self.dest_files())
        self.assertEqual(self.state(), "safe")
        said = self.log()
        safe = said.index("safe to format")
        self.assertLess(said.index("1 copied, 0 already there"), safe)    # DSCF0004 imported before "safe"
        rec = next(iter(self.f.read_cards().values()))
        self.assertIn("DSCF0004.RAF", " ".join(rec["keys"]))

    def test_retry_leaves_in_a_card_that_needs_checking(self):
        os.environ["FUJI_IMPORT_LOCKED"] = "1"
        self.copied_card()
        os.environ["FUJI_IMPORT_LOCKED"] = "0"
        (self.dest / "DSCF0002.RAF").unlink()   # deleted in Nextcloud before its upload: the card holds the photo
        self.uploads("uploading")
        self.run_app("--check")
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertEqual(self.ejects, 0)
        self.assertEqual(self.state(), "uploading")

    def test_deleted_in_nextcloud_after_removal_asks_to_check(self):
        self.copied_card()
        (self.dest / "DSCF0002.RAF").unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertNotIn("is fully uploaded", self.log())
        self.assertNotIn("safe to format", self.log())


class FlaggedCardOut(CardsComeOut):
    """A card flagged "please check" that is already out: the regular checks (which the LaunchAgent now also starts
    for flagged files alone) look for its files again. Back, identical and uploaded: the card gets its normal
    message, once. Anything else: it stays "please check"."""

    def flagged(self):
        self.copied_card()
        photo = self.dest / "DSCF0002.RAF"
        self.kept = photo.read_bytes()
        photo.unlink()
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertFalse((self.vols / "CARD").exists())
        return photo

    def test_photo_back_clears_and_says_so_once(self):
        photo = self.flagged()
        photo.write_bytes(self.kept)
        mark = len(self.log())
        self.run_app()                          # as the LaunchAgent starts it: no card in, nothing uploading
        self.assertEqual(self.state(), "safe")
        self.run_app()
        self.run_app("--check")
        said = self.since(mark)
        self.assertEqual(said.count("is fully uploaded"), 1)
        self.assertNotIn("safe to format", said)     # the card is out: not called safe outright
        self.assertEqual(self.f.load_checks(), {})

    def test_different_photo_back_stays_flagged(self):
        photo = self.flagged()
        photo.write_bytes(b"x" * len(self.kept))        # same name and size, other content
        self.run_app()
        self.assertEqual(self.state(), "check")
        self.assertNotIn("is fully uploaded", self.log())

    def test_back_but_not_uploaded_waits(self):
        photo = self.flagged()
        photo.write_bytes(self.kept)
        self.uploading(photo)
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.assertNotIn("is fully uploaded", self.log())
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")

    def test_looked_for_at_most_every_quarter_hour(self):
        photo = self.flagged()
        self.f.RECHECK_EVERY = 900
        self.run_app("--check")                         # looked for, still missing
        photo.write_bytes(self.kept)
        self.run_app("--check")
        self.assertEqual(self.state(), "check")         # too soon to look again
        os.utime(self.home / "checks-looked-at", (T0, T0))
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")


class NoPhotos(Importer):
    """A card with nothing to import (no DCIM, an empty one, or an empty camera folder) is told about once per
    insertion, instead of nothing at all. It is never called safe to format, nor ejected."""

    def setUp(self):
        super().setUp()
        self.config(eject_when_done=True)
        self.ins = {}
        self.bus = "Secure Digital"
        self.f.volume_info = lambda vol: {"ParentWholeDisk": "disk-" + vol.name, "BusProtocol": self.bus,
                                          "MediaName": ""}
        self.f.insertion_id = lambda disk: self.ins.setdefault(disk, 0x1000 + len(self.ins))
        self.f.hardware_serial = lambda disk: None
        self.runs = []
        real = self.f.subprocess.run

        def run(cmd, *a, **k):
            self.runs.append(list(cmd))
            if list(cmd[:2]) == ["diskutil", "eject"]:      # never the real one (and none on Linux)
                return self.f.subprocess.CompletedProcess(cmd, 0, "", "")
            return real(cmd, *a, **k)
        patch = unittest.mock.patch.object(self.f.subprocess, "run", run)
        patch.start()
        self.addCleanup(patch.stop)

    def blank(self, name="NO NAME"):
        """A card as a camera leaves it after a format in another slot: its own log folder, no DCIM."""
        vol = self.vols / name
        (vol / "ACTIVITY").mkdir(parents=True)
        (vol / "ACTIVITY" / "0001.LOG").write_text("POW-ON\n")
        return vol

    def told(self):
        return self.log().count("No photos on your")

    def test_no_dcim_told_once_per_insertion(self):
        self.blank()
        self.run_app()
        self.assertEqual(self.told(), 1)
        self.assertIn("Nothing to import from NO NAME", self.log())
        self.assertNotIn("It has ", self.log())        # its log files are camera housekeeping
        self.run_app()                                  # the 5-minute check, card still in
        self.run_app()
        self.assertEqual(self.told(), 1)
        self.ins["disk-NO NAME"] = 0x2000               # taken out and put back
        self.run_app()
        self.assertEqual(self.told(), 2)

    def test_empty_dcim_told(self):
        vol = self.blank()
        (vol / "DCIM").mkdir()
        self.run_app()
        self.assertEqual(self.told(), 1)
        self.assertEqual(self.f.read_cards(), {})

    def test_empty_camera_folder_is_not_called_safe_or_ejected(self):
        self.card()                                     # DCIM/100_FUJI, nothing in it
        self.run_app()
        self.assertEqual(self.told(), 1)
        self.assertNotIn("safe to format", self.log())
        self.assertFalse(any(c[:2] == ["diskutil", "eject"] for c in self.runs))
        self.run_app()
        self.assertEqual(self.told(), 1)

    def test_manual_click_tells_again(self):
        self.blank()
        self.run_app()
        self.run_app("--manual")
        self.assertEqual(self.told(), 2)

    def test_other_files_are_named(self):
        vol = self.blank()
        (vol / "PRIVATE" / "OTHER").mkdir(parents=True)
        (vol / "PRIVATE" / "OTHER" / "C0001.MP4").write_bytes(b"x")
        self.run_app()
        self.assertIn("has 1 file it doesn't copy (PRIVATE/OTHER/C0001.MP4)", self.log())
        self.assertIn("can't copy anything from your", self.log())
        self.assertNotIn("No photos on your", self.log())

    def test_usb_stick_is_not_told_but_not_looked_at_again(self):
        self.bus = "USB"
        self.blank("STICK")
        self.run_app()
        self.assertEqual(self.told(), 0)
        self.assertEqual((self.home / "no-photos-seen").read_text(), f"disk-STICK {0x1000:#x}\n")

    def test_reader_named_for_cards_counts(self):
        self.bus = "USB"
        self.f.volume_info = lambda vol: {"ParentWholeDisk": "disk-x", "BusProtocol": "USB",
                                          "MediaName": "USB3.0 CRW-SD"}
        self.blank()
        self.run_app()
        self.assertEqual(self.told(), 1)

    def test_mac_disk_is_not_told(self):
        self.f.filesystem = lambda vol: "apfs"
        self.blank("Archive")
        self.run_app()
        self.assertEqual(self.told(), 0)

    def test_seen_list_keeps_only_volumes_still_in(self):
        vol = self.blank()
        self.run_app()
        self.assertIn("disk-NO NAME", (self.home / "no-photos-seen").read_text())
        shutil.rmtree(vol)
        self.run_app()
        self.assertEqual((self.home / "no-photos-seen").read_text(), "")

    def ejected(self):
        return [c[2] for c in self.runs if c[:2] == ["diskutil", "eject"]]

    def press_eject(self, cid):
        os.environ["FUJI_IMPORT_LOCKED"] = "0"
        self.addCleanup(os.environ.pop, "FUJI_IMPORT_LOCKED", None)
        self.run_app("--eject", cid)

    def test_no_photos_has_eject_card_and_it_ejects_that_card(self):
        vol = self.blank()
        self.run_app()
        self.assertIn("No photos on your", self.log())
        self.assertIn("[eject]", self.log())
        kinds, real = [], self.f.notify
        self.f.notify = lambda h, d="", kind="start", card=None, actions=(), phase=None, **_: (kinds.append((kind, list(actions))),
                                                                              real(h, d, kind, card, actions))
        self.press_eject(f"no-photos-disk-NO NAME {0x1000:#x}")
        self.assertEqual(self.ejected(), [str(vol)])
        self.assertIn("is ejected", self.log().splitlines()[-1])
        self.assertNotIn("safe to format", self.log())
        self.assertEqual(kinds, [("progress", [])])     # updated quietly, without its button: no second banner

    def test_eject_leaves_a_card_put_in_again(self):
        self.blank()
        self.run_app()
        self.ins["disk-NO NAME"] = 0x2000               # out and back in: another insertion, another notification
        self.press_eject(f"no-photos-disk-NO NAME {0x1000:#x}")
        self.assertEqual(self.ejected(), [])

    def test_eject_leaves_a_card_that_has_photos_now(self):
        vol = self.blank()
        self.run_app()
        self.photo(self.card("NO NAME"), "DSCF0001.RAF")
        self.press_eject(f"no-photos-disk-NO NAME {0x1000:#x}")
        self.assertEqual(self.ejected(), [])
        self.assertTrue(vol.is_dir())

    def test_empty_camera_folder_has_eject_card(self):
        self.card()
        self.run_app()
        self.assertIn("[eject]", self.log())
        (cid,) = self.f.read_cards()
        self.press_eject(cid)
        self.assertEqual(self.ejected(), [str(self.vols / "CARD")])
        self.assertIn("card is ejected", self.log())
        self.assertNotIn("safe to format", self.log())

    def test_card_with_photos_since_gets_no_eject_notice(self):
        # A card that keeps its ID after shooting: the old Eject Card button must not say "eject it in the Finder"
        self.f.hardware_serial = lambda disk: "SERIAL1"
        card = self.card()
        self.run_app()
        (cid,) = self.f.read_cards()
        self.assertEqual(cid, "hw:SERIAL1")
        self.photo(card, "DSCF0001.RAF")
        before = self.log()
        self.press_eject(cid)
        self.assertEqual(self.ejected(), [])
        after = self.log()[len(before):]
        self.assertNotIn("No photos", after)
        self.assertNotIn("Eject it in the Finder", after)
        self.assertIn("has photos now", after)

    def test_camera_card_with_photos_is_not_told(self):
        self.photo(self.card(), "DSCF0001.RAF")
        self.run_app()
        self.assertEqual(self.told(), 0)
        self.assertEqual(self.state(), "safe")


class Buttons(CardsComeOut):
    """Review Photos (Fuji Keep) and Eject Card on a card's notifications, and the settings behind them."""

    def setUp(self):
        super().setUp()
        self.notes = []
        self.f.EJECT_WAIT = 0
        real = self.f.notify

        def notify(headline, detail="", kind="start", card=None, actions=(), phase=None, **kw):
            self.notes.append((headline, list(actions), kind, detail))
            real(headline, detail, kind, card, actions)
        self.f.notify = notify

    def note(self, text):
        found = [n[1] for n in self.notes if text in n[0] or text in n[3]]   # headline or detail
        self.assertTrue(found, f"no notification with {text!r}: {self.notes}")
        return found[-1]

    def card_id(self):
        (cid,) = self.f.read_cards()
        return cid

    def test_review_photos_offered_once_copied(self):
        self.copied_card()
        review = [f"review={self.dest}"]
        self.assertEqual(self.note("now uploading to"), review)     # as soon as the copy is done
        self.assertEqual(self.note("Ejected, you can take it out"), review)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.note("is fully uploaded"), review)
        self.assertNotIn("Opening Fuji Keep", self.log())

    def test_open_setting_opens_fuji_keep_once(self):
        self.config(after_import="open")
        self.copied_card()
        self.assertEqual(self.log().count(f"Opening Fuji Keep on {self.dest}"), 1)
        self.assertEqual(self.note("Ejected, you can take it out"), [])
        self.reinsert()
        self.run_app()                                  # nothing new on it: not opened again
        self.assertEqual(self.log().count("Opening Fuji Keep"), 1)

    def test_none_setting_offers_nothing(self):
        self.config(after_import="none")
        self.copied_card()
        self.assertEqual(self.note("now uploading to"), [])
        self.assertNotIn("Opening Fuji Keep", self.log())

    def test_nothing_new_on_the_card_no_review(self):
        self.copied_card()
        self.uploads("uploaded")
        self.run_app("--check")
        self.reinsert()
        self.run_app()
        self.assertEqual(self.note("safe to format"), [])

    def test_eject_never_offers_the_button_and_the_button_ejects(self):
        self.config(eject_when_done=False)
        self.copied_card()
        cid = self.card_id()
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())
        self.assertEqual(self.note("so you can eject the card"), [f"review={self.dest}", f"eject={cid}"])
        self.run_app("--eject", cid)
        self.assertEqual(self.ejects, 1)
        self.assertFalse((self.vols / "CARD").exists())
        self.assertIn("Don't format your", self.notes[-1][0])     # ejected is not safe to format
        self.assertEqual(self.notes[-1][2], "progress")    # the click is answered by the card leaving: no banner
        self.assertEqual(self.state(), "uploading")
        self.assertNotIn("safe to format", self.log())

    def test_eject_button_on_a_safe_card(self):
        self.config(eject_when_done=False)
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        self.run_app()
        self.assertEqual(self.state(), "safe")
        self.assertIn(f"eject={self.card_id()}", self.note("safe to format"))
        self.run_app("--eject", self.card_id())
        self.assertEqual(self.ejects, 1)
        self.assertRegex(self.notes[-1][0], r"^✅ .* card ejected, safe to format$")
        self.assertEqual(self.notes[-1][2], "progress")

    def test_eject_button_leaves_a_card_that_still_needs_checking(self):
        self.config(eject_when_done=False)
        folder = self.card()
        self.photo(folder, "DSCF0001.RAF")
        (self.vols / "CARD" / "PRIVATE").mkdir()
        (self.vols / "CARD" / "PRIVATE" / "CLIP0001.XYZ").write_bytes(b"x")
        self.run_app()
        self.assertEqual(self.state(), "unimported")
        self.run_app("--eject", self.card_id())
        self.assertEqual(self.ejects, 0)
        self.assertTrue((self.vols / "CARD" / "DCIM").is_dir())

    def test_refused_eject_is_tried_again_whatever_the_setting(self):
        self.config(eject_when_done=False)
        self.copied_card()
        real, refuse = self.f.subprocess.run, [True]

        def run(cmd, *a, **k):
            if list(cmd[:2]) == ["diskutil", "eject"] and refuse[0]:
                return self.f.subprocess.CompletedProcess(cmd, 1, "", "dissented by PID 88 (/x/mds_stores)")
            return real(cmd, *a, **k)
        with unittest.mock.patch.object(self.f.subprocess, "run", run):
            self.run_app("--eject", self.card_id())
            self.assertIn("Spotlight is using it", self.log())
            self.assertEqual(self.notes[-1][2], "start")   # a refused eject is shown
            refuse[0] = False
            self.run_app("--check")
        self.assertEqual(self.ejects, 1)
        self.assertFalse((self.vols / "CARD").exists())
        self.assertIn("Don't format your", self.notes[-1][0])
        self.assertEqual(self.notes[-1][2], "start")       # ejected later, by itself: told with a banner


class Settings(Importer):
    """The two choices of Fuji Import's window, kept in config.json."""

    def main_output(self, *args):
        out = io.StringIO()
        sys.argv = ["fuji_import.py", *args]
        with contextlib.redirect_stdout(out):
            self.f.main()
        return out.getvalue()

    def test_defaults(self):
        self.config(eject_when_done=True)
        self.assertEqual(json.loads(self.main_output("--settings")), {"eject": "copied", "after_import": "button", "status_window": "show"})

    def test_set_and_read_back(self):
        self.main_output("--set", "eject=safe")
        self.main_output("--set", "after_import=open")
        self.main_output("--set", "status_window=hide")
        cfg = self.f.load_config()
        self.assertEqual((cfg["eject_when_done"], cfg["eject_when_copied"], cfg["after_import"]), (True, False, "open"))
        self.assertEqual(json.loads(self.main_output("--settings")), {"eject": "safe", "after_import": "open", "status_window": "hide"})
        self.main_output("--set", "eject=never")
        self.assertIs(self.f.load_config()["eject_when_done"], False)
        self.assertIn("Setting changed: eject = never", self.log())

    def test_unknown_value_is_refused(self):
        with self.assertRaises(ValueError):
            self.main_output("--set", "eject=sometimes")
        self.assertNotIn("eject_when_done", self.f.load_config())

    def test_a_run_saving_its_config_keeps_a_setting_changed_meanwhile(self):
        cfg = self.f.load_config()                      # a run read the config, then the window changed a setting
        self.f.change_setting("eject", "never")
        cfg["destination"] = str(self.dest)             # the run saves it (its folder moved, say)
        self.f.save_config(cfg)
        self.assertIs(self.f.load_config()["eject_when_done"], False)
        self.assertIs(cfg["eject_when_done"], False)

    def test_settings_are_backed_up(self):
        self.main_output("--set", "eject=never")
        newest = sorted((self.cloud / "FujiImport").glob("backup-*.json"))[-1]
        self.assertIs(json.loads(newest.read_text())["config"]["eject_when_done"], False)


class BackupAlerts(Importer):
    """The settings-backup warnings name the cloud drive the backup is in, not always Nextcloud."""

    def setUp(self):
        super().setUp()
        self.notes = []
        self.f.notify = lambda headline, detail="", kind="start", card=None, actions=(), phase=None, **_: self.notes.append((headline, detail))

    def icloud(self):
        root = self.t / "Library/Mobile Documents/com~apple~CloudDocs"
        photos = root / "Photos"
        photos.mkdir(parents=True)
        self.config(destination=str(photos), destination_inode=photos.stat().st_ino, backup_dir=str(root / "FujiImport"))
        return root

    def write_fails(self):
        cfg = self.f.load_config()
        Path(cfg["backup_dir"]).parent.mkdir(parents=True, exist_ok=True)
        Path(cfg["backup_dir"]).write_text("a file where the folder should be")      # mkdir fails
        self.f.backup_state(cfg)
        self.assertEqual(len(self.notes), 1, self.notes)
        return self.notes[0]

    def not_uploaded(self):
        self.f.backup_state(self.f.load_config())
        waiting = json.loads(self.f.BACKUP_PENDING.read_text())
        waiting["since"] -= self.f.BACKUP_GRACE + 60
        self.f.BACKUP_PENDING.write_text(json.dumps(waiting))
        self.uploads("uploading")
        self.f.check_backup()
        self.assertEqual(len(self.notes), 1, self.notes)
        return self.notes[0]

    def test_write_failure_names_nextcloud(self):
        headline, detail = self.write_fails()
        self.assertEqual(headline, "⚠️ Settings not backed up")
        self.assertIn("FujiImport folder is available in Nextcloud", detail)

    def test_write_failure_names_icloud_drive(self):
        self.icloud()
        headline, detail = self.write_fails()
        self.assertIn("FujiImport folder is available in iCloud Drive", detail)
        self.assertNotIn("Nextcloud", headline + detail)

    def test_upload_delay_names_nextcloud(self):
        headline, detail = self.not_uploaded()
        self.assertEqual(headline, "⚠️ Settings backup hasn't reached Nextcloud")
        self.assertIn("Check that Nextcloud is running", detail)

    def test_upload_delay_names_icloud_drive(self):
        self.icloud()
        headline, detail = self.not_uploaded()
        self.assertEqual(headline, "⚠️ Settings backup hasn't reached iCloud Drive")
        self.assertIn("Check that iCloud Drive is running", detail)

    def test_backup_folder_outside_any_drive_is_called_your_cloud_drive(self):
        self.config(backup_dir=str(self.t / "Elsewhere/FujiImport"))
        headline, detail = self.not_uploaded()
        self.assertEqual(headline, "⚠️ Settings backup hasn't reached your cloud drive")

    def test_drive_names(self):
        L = Path("/Users/x/Library")
        for root, name in [(L / "CloudStorage/Nextcloud-cloud.example.org", "Nextcloud"),
                           (L / "CloudStorage/GoogleDrive-a@b.c", "Google Drive"),
                           (L / "CloudStorage/Dropbox", "Dropbox"), (L / "CloudStorage/OneDrive-Personal", "OneDrive"),
                           (L / "Mobile Documents/com~apple~CloudDocs", "iCloud Drive")]:
            self.assertEqual(self.f.drive_name(root), name)
            self.assertEqual(self.f.drive_label(root / "Photos/2026"), name)
        self.assertEqual(self.f.drive_label("/Users/x/Pictures"), "your cloud drive")


class InstallerRestore(unittest.TestCase):
    """A new install finds the settings of an earlier setup in the cloud drive, whatever style they were saved in:
    backup-*.json (current) or config.json (earlier versions), in a File Provider drive or iCloud Drive. Both the
    Finder installer's check (previous_backup) and install.sh's restore are run as written, with a stand-in home."""

    def setUp(self):
        import re, subprocess
        self.run_ = subprocess.run
        self.t = Path(tempfile.mkdtemp(prefix="fuji-import-install-"))
        self.addCleanup(shutil.rmtree, self.t, ignore_errors=True)
        self.home = self.t / "home"
        self.home.mkdir()
        command = (REPO / "Install Fuji Import.command").read_text()
        self.check = re.search(r"^previous_backup\(\) \{.*?^\}", command, re.S | re.M).group(0)
        install = (REPO / "install.sh").read_text()
        self.restore = re.search(r"<<'PY'\n(.*?)\nPY\n", install, re.S).group(1)
        self.data = self.home / "Library/Application Support/FujiImport"
        self.data.mkdir(parents=True)
        shutil.copy(REPO / "fuji_import.py", self.data)
        self.nextcloud = self.home / "Library/CloudStorage/Nextcloud-cloud.example.org"
        self.icloud = self.home / "Library/Mobile Documents/com~apple~CloudDocs"
    def found(self):
        r = self.run_(["bash", "-c", self.check + "\nprevious_backup"], env={"HOME": str(self.home), "PATH": os.environ["PATH"]})
        return r.returncode == 0
    def install(self, dest=""):
        r = self.run_([sys.executable, "-c", self.restore, str(self.data), dest], capture_output=True, text=True,
                      env={"HOME": str(self.home), "PATH": os.environ["PATH"]})
        cfg = json.loads((self.data / "config.json").read_text()) if (self.data / "config.json").exists() else None
        return r, cfg

    def backup(self, drive, name, config, photos="Photos"):
        (drive / photos).mkdir(parents=True, exist_ok=True)
        (drive / "FujiImport").mkdir(parents=True, exist_ok=True)
        body = config if name == "config.json" else {"config": config, "imported": [], "confirmed": []}
        (drive / "FujiImport" / name).write_text(json.dumps(body))

    OLD = {"destination": "/Users/old/Library/CloudStorage/Nextcloud-x/Photos", "destination_relative": "Photos",
           "extensions": ["jpg", "raf"], "eject_when_done": False}

    def assert_restored(self, cfg, drive):
        self.assertEqual(cfg["destination"], str(drive / "Photos"))
        self.assertEqual(cfg["backup_dir"], str(drive / "FujiImport"))
        self.assertIs(cfg["eject_when_done"], False)            # a setting really came back

    def test_nothing_to_restore(self):
        self.assertFalse(self.found())
        r, cfg = self.install()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("No previous setup found", r.stderr)

    def test_only_a_readme_is_nothing_to_restore(self):
        (self.nextcloud / "FujiImport").mkdir(parents=True)
        (self.nextcloud / "FujiImport/README.md").write_text("x")
        self.assertFalse(self.found())

    def test_new_style_backups_only(self):
        self.backup(self.nextcloud, "backup-20261201-100000-000.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assert_restored(cfg, self.nextcloud)

    def test_old_style_config_only(self):
        self.backup(self.nextcloud, "config.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assert_restored(cfg, self.nextcloud)

    def test_newest_backup_wins_over_older_and_old_style(self):
        self.backup(self.nextcloud, "config.json", {**self.OLD, "eject_when_done": True})
        self.backup(self.nextcloud, "backup-20261101-100000-000.json", {**self.OLD, "eject_when_done": True})
        self.backup(self.nextcloud, "backup-20261201-100000-000.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assert_restored(cfg, self.nextcloud)

    def test_icloud_drive_new_style(self):
        self.backup(self.icloud, "backup-20261201-100000-000.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assert_restored(cfg, self.icloud)

    def test_icloud_drive_old_style(self):
        self.backup(self.icloud, "config.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assert_restored(cfg, self.icloud)

    def test_backup_in_one_drive_while_another_has_none(self):
        (self.home / "Library/CloudStorage/Dropbox").mkdir(parents=True)
        self.backup(self.nextcloud, "backup-20261201-100000-000.json", self.OLD)
        self.assertTrue(self.found())
        r, cfg = self.install()
        self.assert_restored(cfg, self.nextcloud)

    def test_chosen_folder_in_icloud_gets_a_backup_folder(self):
        photos = self.icloud / "Photos"
        photos.mkdir(parents=True)
        r, cfg = self.install(str(photos))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(cfg["destination"], str(photos))
        self.assertEqual(cfg["backup_dir"], str(self.icloud / "FujiImport"))

    def test_chosen_folder_outside_drives_gets_no_backup_folder(self):
        plain = self.home / "Pictures"
        plain.mkdir()
        r, cfg = self.install(str(plain))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("backup_dir", cfg)
class SwappedByNextcloud(Importer):
    """Nextcloud can swap a file for its own copy just after uploading it (12:28 on 8 Dec 2026: DSCF1562.JPG got a
    new file ID 30 s after the copy). Gone or changed is looked at again before "please check", and the file keeps
    waiting meanwhile: never "safe" until a file with the copy's checksum is uploaded."""

    def setUp(self):
        super().setUp()
        self.f.CHECK_GRACE = 600

    def import_waiting(self):
        folder = self.card()
        photos = [self.photo(folder, f"DSCF{i:04d}.RAF") for i in (1, 2, 3)]
        self.uploads("uploading")
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        return photos

    def grace_over(self):
        batches = json.loads((self.home / "pending.json").read_text())
        for b in batches:
            b["suspect_since"] = {p: t - 601 for p, t in b.get("suspect_since", {}).items()}
        (self.home / "pending.json").write_text(json.dumps(batches))

    def test_identical_copy_swapped_in_is_not_a_problem(self):
        self.import_waiting()
        p = self.dest / "DSCF0002.RAF"
        data = p.read_bytes()
        p.unlink()                      # the check runs while Nextcloud replaces it
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        p.write_bytes(data)             # its own copy: same photo, new file
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.warnings("Check before formatting"), 0)
        self.assertEqual(self.f.load_checks(), {})
        self.assertIn("DSCF0002.RAF is back", self.log())

    def test_different_content_waits_then_asks_to_check(self):
        self.import_waiting()
        p = self.dest / "DSCF0002.RAF"
        p.write_bytes(os.urandom(p.stat().st_size))
        self.run_app("--check")
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.assertEqual(self.warnings("Check before formatting"), 0)
        self.grace_over()
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertEqual(self.warnings("Check before formatting"), 1)
        self.assertNotIn("safe to format", self.log())

    def test_deleted_waits_then_asks_to_check(self):
        self.import_waiting()
        (self.dest / "DSCF0003.RAF").unlink()
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.grace_over()
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.run_app("--check")
        self.assertEqual(self.warnings("Check before formatting"), 1)
        self.assertNotIn("safe to format", self.log())

    def test_back_but_not_uploaded_keeps_waiting(self):
        self.import_waiting()
        p = self.dest / "DSCF0001.RAF"
        data = p.read_bytes()
        p.unlink()
        self.run_app("--check")
        p.write_bytes(data)
        self.uploading(p)
        self.grace_over()
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")


class CheckClearsByItself(Importer):
    """A file flagged "please check" that comes back is found on the regular checks, without reinserting the card."""

    def flagged(self):
        folder = self.card()
        for i in (1, 2):
            self.photo(folder, f"DSCF{i:04d}.RAF")
        self.uploads("uploading")
        self.run_app()
        p = self.dest / "DSCF0002.RAF"
        p.rename(self.t / p.name)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        return p

    def test_same_photo_back_clears_and_is_announced_safe(self):
        p = self.flagged()
        (self.t / p.name).rename(p)
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        self.assertEqual(self.f.load_checks(), {})
        self.assertEqual(self.log().count("safe to format"), 1)

    def test_other_photo_with_the_name_does_not_clear(self):
        p = self.flagged()
        p.write_bytes(os.urandom((self.t / p.name).stat().st_size))
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        self.assertNotIn("safe to format", self.log())

    def test_same_photo_back_but_not_uploaded_waits_for_it(self):
        p = self.flagged()
        (self.t / p.name).rename(p)
        self.uploading(p)
        self.run_app("--check")
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")

    def test_looked_for_at_most_every_so_often(self):
        p = self.flagged()
        self.f.RECHECK_EVERY = 900
        self.f.CHECKS_LOOKED.touch()
        (self.t / p.name).rename(p)
        self.run_app("--check")
        self.assertEqual(self.state(), "check")
        os.utime(self.f.CHECKS_LOOKED, (time.time() - 901, time.time() - 901))
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")


class OneSurfacePerEvent(Importer):
    """A problem opens an alert that stays: its notification is only updated quietly, not shown a second time."""

    def setUp(self):
        super().setUp()
        self.f.QUIET = False
        self.sent, self.alerts, self.scripts = self.home / "sent", [], []
        stub = self.home / "notifier"
        stub.write_text(f"#!/bin/sh\nprintf '%s\\n' \"$4\" >> '{self.sent}'\n")
        stub.chmod(0o755)
        self.f.NOTIFIER = stub
        self.f.alert = lambda title, detail: self.alerts.append(title)
        self.f.osascript = lambda *a, **k: self.scripts.append(a)

    def kinds(self):
        return self.sent.read_text().split() if self.sent.exists() else []

    def test_problem_is_one_alert_and_a_quiet_update(self):
        self.f.notify("⚠️ Check before formatting your card", "1 file moved", "problem")
        self.assertEqual(self.alerts, ["Check before formatting your card"])
        self.assertEqual(self.kinds(), ["progress"])
        self.assertEqual(self.scripts, [])

    def test_problem_without_notifications_is_still_alerted_once(self):
        self.f.NOTIFIER = self.home / "no-app"
        self.f.notify("⚠️ Don't format your card", "", "problem")
        self.assertEqual(len(self.alerts), 1)
        self.assertEqual(self.scripts, [])

    def test_other_news_is_a_banner_without_alert(self):
        self.f.notify("✅ Your card is safe to format", "", "safe")
        self.f.notify("☁️ Uploading", "", "start")
        self.assertEqual(self.kinds(), ["safe", "start"])
        self.assertEqual(self.alerts, [])


class SwapStress(Importer):
    """Harder versions of the 8 Dec false alarm, on generated files only. Whatever the cloud drive does to a file
    while its upload is unconfirmed (swaps it for an identical copy under a new inode, replaces it over and over,
    leaves it half-written for a while, the Mac sleeps or the importer restarts in the middle), the card is never
    called safe before every photo is back with the checksum of the copy and uploaded, and no "please check" appears
    for a photo that comes back within the grace period. A real loss still gets exactly one "please check", and that
    clears by itself once the photo is back. The grace period's clock is the time stored in pending.json."""

    GRACE = 600

    def setUp(self):
        super().setUp()
        self.f.CHECK_GRACE = self.GRACE

    def import_waiting(self, n=3, name="DSCF{:04d}.RAF"):
        folder = self.card()
        for i in range(1, n + 1):
            self.photo(folder, name.format(i))
        self.uploads("uploading")
        self.run_app()
        self.assertEqual(self.state(), "uploading")
        self.uploads("uploaded")
        return sorted(self.dest.iterdir())

    def age_suspects(self, seconds):
        """The Mac slept, or the clock moved: every "looking again" started this much earlier."""
        batches = json.loads(self.f.PENDING.read_text())
        for b in batches:
            b["suspect_since"] = {p: t - seconds for p, t in b.get("suspect_since", {}).items()}
        self.f.PENDING.write_text(json.dumps(batches))

    def suspects(self):
        return {Path(p).name for b in self.f.load_pending() for p in b.get("suspect_since", {})}

    def swap(self, p, data=None):
        """The cloud client puts its own copy in place: a new file (new inode) atomically renamed over the old one."""
        old = p.stat().st_ino
        tmp = p.with_name("." + p.name + ".swap")
        tmp.write_bytes(p.read_bytes() if data is None else data)
        os.replace(tmp, p)
        self.assertNotEqual(p.stat().st_ino, old)

    def check(self, expect_state=None):
        self.run_app("--check")
        if expect_state:
            self.assertEqual(self.state(), expect_state)
        self.assertNotIn("safe to format", self.log()) if expect_state != "safe" else None

    def no_warning(self):
        self.assertEqual(self.warnings("Check before formatting"), 0, self.log())
        self.assertEqual(self.f.load_checks(), {})

    # ------------------------------------------------ the cloud client swaps files

    def test_identical_swap_new_inode_while_uploading_then_uploaded(self):
        files = self.import_waiting()
        for p in files:
            self.swap(p)
        self.uploading(*files)
        self.check("uploading")
        self.uploads("uploaded")
        self.check("safe")
        self.no_warning()
        self.assertEqual(self.suspects(), set())

    def test_identical_swap_after_upload_reported(self):
        files = self.import_waiting()
        for p in files:
            self.swap(p)                # already "uploaded" when the check sees the new file
        self.check("safe")
        self.no_warning()

    def test_rapid_replace_cycles_never_warn_or_call_safe_early(self):
        files = self.import_waiting()
        self.uploading(*files)          # nothing confirmed while the client keeps replacing
        p = files[1]
        data = p.read_bytes()
        for cycle in range(25):         # gone, back, swapped again, checked at every step
            p.unlink()
            self.check("uploading")
            p.write_bytes(data)
            self.check("uploading")
            self.swap(p)
            self.check("uploading")
            p.unlink()
            self.check("uploading")
            p.write_bytes(data)
            self.age_suspects(self.GRACE // 5)   # 25 cycles take far longer than the grace period in all
        self.uploads("uploaded")
        self.check("safe")
        self.no_warning()

    def test_replace_cycles_with_a_different_photo_in_between(self):
        """Briefly someone else's bytes (a conflict copy, a half-synced edit), then the photo again: no alarm."""
        files = self.import_waiting()
        self.uploading(*files)
        p = files[0]
        data = p.read_bytes()
        others = {str(f): "uploading" for f in files if f != p}
        for _ in range(10):
            self.swap(p, os.urandom(len(data)))
            self.uploads("uploaded", **others)      # the wrong bytes are even reported uploaded
            self.check("uploading")
            self.assertEqual(self.suspects(), {p.name})
            self.age_suspects(self.GRACE - 60)
            self.check("uploading")
            self.swap(p, data)
            self.uploading(*files)
            self.check("uploading")
            self.assertEqual(self.suspects(), set())
        self.uploads("uploaded")
        self.check("safe")
        self.no_warning()

    # ------------------------------------------------ partial and delayed uploads

    def test_half_written_copy_then_complete(self):
        files = self.import_waiting()
        p = files[2]
        data = p.read_bytes()
        self.swap(p, data[: len(data) // 2])      # the client is still writing its copy
        self.check("uploading")
        self.age_suspects(self.GRACE - 1)
        self.check("uploading")
        self.swap(p, data)
        self.check("safe")
        self.no_warning()

    def test_file_reported_local_for_long_is_never_safe(self):
        """Inside a cloud folder, "local" is not proof of upload: it waits, however long."""
        files = self.import_waiting()
        self.uploads("uploaded", **{str(files[0]): "local"})
        for _ in range(5):
            self.check("uploading")
            self.age_suspects(3600)
        self.uploads("uploaded")
        self.check("safe")
        self.no_warning()

    def test_unreadable_copy_keeps_waiting_without_alarm(self):
        files = self.import_waiting()
        p = files[0]
        p.chmod(0)
        self.addCleanup(p.chmod, 0o644)
        try:
            p.read_bytes()
            self.skipTest("running as a user who can read anything")
        except PermissionError:
            pass
        for _ in range(3):
            self.check("uploading")
            self.age_suspects(self.GRACE + 1)
        p.chmod(0o644)
        self.check("safe")
        self.no_warning()

    # ------------------------------------------------ sleep and restart in the middle of the grace period

    def test_restart_mid_grace_keeps_the_clock(self):
        files = self.import_waiting()
        p = files[1]
        data = p.read_bytes()
        p.unlink()
        self.check("uploading")
        started = {Path(q).name: t for b in self.f.load_pending() for q, t in b["suspect_since"].items()}
        self.f = importlib.reload(self.f)       # the importer is a new process on every LaunchAgent run
        self.f.CHECK_GRACE = self.GRACE
        self.age_suspects(self.GRACE // 2)
        self.check("uploading")
        after = {Path(q).name: t for b in self.f.load_pending() for q, t in b["suspect_since"].items()}
        self.assertEqual(set(after), set(started))
        self.assertLess(after[p.name], started[p.name])     # not restarted from zero
        p.write_bytes(data)
        self.check("safe")
        self.no_warning()

    def test_sleep_longer_than_grace_and_file_came_back_meanwhile(self):
        files = self.import_waiting()
        p = files[0]
        data = p.read_bytes()
        p.unlink()
        self.check("uploading")
        self.age_suspects(8 * 3600)             # lid closed overnight; the swap finished before sleep
        p.write_bytes(data)
        self.check("safe")
        self.no_warning()

    def test_sleep_longer_than_grace_still_gone_warns_once_then_clears(self):
        files = self.import_waiting()
        p = files[0]
        data = p.read_bytes()
        p.unlink()
        self.check("uploading")
        self.age_suspects(8 * 3600)
        self.check("check")
        for _ in range(3):
            self.check("check")
        self.assertEqual(self.warnings("Check before formatting"), 1)
        p.write_bytes(data)                     # the cloud client finally puts it back
        self.check("safe")
        self.assertEqual(self.f.load_checks(), {})
        self.assertEqual(self.log().count("safe to format"), 1)

    def test_clock_set_back_does_not_shorten_or_trip_the_grace(self):
        files = self.import_waiting()
        files[0].unlink()
        self.check("uploading")
        self.age_suspects(-3 * 3600)            # suspect time now in the future
        for _ in range(3):
            self.check("uploading")
        self.no_warning()

    # ------------------------------------------------ many files at once

    def test_many_files_all_swapped_at_once(self):
        files = self.import_waiting(n=300, name="DSCF{:04d}.JPG")
        self.assertEqual(len(files), 300)
        datas = {p: p.read_bytes() for p in files}
        for p in files[::2]:
            p.unlink()                          # half are gone at the first check
        for p in files[1::2]:
            self.swap(p)
        self.uploading(*files[1::2])
        self.check("uploading")
        self.assertEqual(len(self.suspects()), 150)
        for p in files[::2]:
            p.write_bytes(datas[p])
        self.uploading(*files[:10])
        self.age_suspects(self.GRACE + 1)
        self.check("uploading")
        self.assertEqual(self.suspects(), set())
        self.uploads("uploaded")
        self.check("safe")
        self.no_warning()

    def test_many_files_one_really_lost_is_the_only_one_flagged(self):
        files = self.import_waiting(n=200, name="DSCF{:04d}.JPG")
        for p in files:
            self.swap(p)
        lost = files[137]
        lost.write_bytes(os.urandom(lost.stat().st_size))   # really changed: not the photo from the card
        self.check("uploading")
        self.age_suspects(self.GRACE + 1)
        self.check("check")
        self.assertEqual(self.warnings("Check before formatting"), 1)
        self.assertEqual(len(self.f.load_checks()), 1)
        self.assertIn(lost.name, next(iter(self.f.load_checks())))
        self.assertNotIn("safe to format", self.log())


class OldAppHelper(unittest.TestCase):
    """The new alert and choose-folder commands sent to an older Fuji Import.app, which runs the importer for any
    command it doesn't know: that run must stop at once (exit 70), so the AppleScript fallback shows the alert or
    the folder chooser instead of a second import run that could lose the alert or say everything is backed up."""

    def test_run_started_by_a_helper_command_does_nothing(self):
        import subprocess
        t = Path(tempfile.mkdtemp(prefix="fuji-import-helper-"))
        self.addCleanup(shutil.rmtree, t, ignore_errors=True)
        env = dict(os.environ, FUJI_IMPORT_HOME=str(t / "home"), FUJI_IMPORT_VOLUMES=str(t / "vols"),
                   FUJI_IMPORT_QUIET="1", FUJI_IMPORT_HELPER="1")
        r = subprocess.run([sys.executable, str(REPO / "fuji_import.py"), "--manual"], env=env, timeout=30)
        self.assertEqual(r.returncode, 70)
        self.assertFalse((t / "home").exists())


class WidgetNote(Importer):
    """Fuji Keep's widget is told how many files came in; the note never gets in the way of an import."""

    def note(self):
        return json.loads((self.t / "FujiCull/Widget/imported.json").read_text())

    def test_counts_add_up_and_nothing_is_written_for_zero(self):
        self.f.HOME_DIR = self.t / "FujiImport"
        self.f.widget_hint(0)
        self.assertFalse((self.t / "FujiCull").exists())
        self.f.widget_hint(3)
        self.f.widget_hint(2)
        self.assertEqual(self.note()["files"], 5)

    def test_a_folder_that_cannot_be_written_is_ignored(self):
        self.f.HOME_DIR = self.t / "FujiImport"
        (self.t / "FujiCull").write_text("a file where the folder should be")
        self.f.widget_hint(1)       # must not raise


class StatusFeed(CardsComeOut):
    """status.json, which Fuji Import's window and live activity show: the notification's own words, a phase, and progress
    numbers that only draw a ring. "safe" comes from the code that sends the safe notification, nothing else."""

    def status(self):
        cards = json.loads((self.home / "status.json").read_text())["cards"]
        self.assertEqual(len(cards), 1, cards)
        return next(iter(cards.values()))

    def rec(self):
        return next(iter(self.f.read_cards().values()))

    def test_an_import_in_progress_says_uploading_with_its_numbers(self):
        self.copied_card(3)
        s = self.status()
        self.assertEqual(s["phase"], "uploading")
        self.assertTrue(s["title"].startswith("Don't format your"), s["title"])
        self.assertIn(s["title"], self.log())     # the notification's own words
        self.assertEqual((s["copied"], s["copy_total"], s["uploaded"], s["upload_total"]), (3, 3, 0, 3))

    def test_the_window_gets_a_short_note_and_the_drive_and_never_a_verdict_from_them(self):
        self.copied_card(3)
        s = self.status()
        # The note is part of the notification's own text; the counts it leaves out are in the window's rows.
        self.assertIn(s["note"], s["detail"])
        self.assertNotIn("safe", s["note"])
        self.assertTrue(s["drive"])
        self.assertIn(s["drive"], s["detail"])
        # A later notification without a note doesn't keep the old one; the drive stays for the upload row.
        self.f.notify("⚠️ Check before formatting your 32 GB card", "1 file was moved.", "problem", self.rec())
        s = self.status()
        self.assertNotIn("note", s)
        self.assertTrue(s["drive"])

    def test_the_note_changes_once_between_the_copy_and_the_eject(self):
        # A line that went and came back made everything under it in the window jump as the copy ended.
        notes, real = [], self.f.notify

        def notify(*a, note=None, **kw):
            notes.append(note)
            real(*a, note=note, **kw)
        self.f.notify = notify
        self.copied_card(3)
        kept = [n for i, n in enumerate(notes) if i == 0 or n != notes[i - 1]]
        self.assertEqual(kept, ["Keep the card in until it's done.", "Ejected, you can take it out."])

    def test_safe_only_when_the_card_is_safe(self):
        self.copied_card(3)
        self.assertNotEqual(self.status()["phase"], "safe")
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.state(), "safe")
        s = self.status()
        # The card was ejected early, so nobody can look at it: "fully uploaded", which is not "safe to format".
        self.assertEqual(s["phase"], "uploaded")
        self.assertIn("fully uploaded", s["title"])
        self.assertNotIn("safe to format", s["title"] + s["detail"].split("Format it only")[0])

    def test_safe_is_for_a_card_that_is_still_in(self):
        self.config(eject_when_done=False)
        self.copied_card(3)
        self.uploads("uploaded")
        self.run_app("--check")
        s = self.status()
        self.assertEqual((self.state(), s["phase"]), ("safe", "safe"))
        self.assertIn("safe to format", s["title"])

    def test_a_safe_card_that_turns_into_a_problem_says_so(self):
        self.config(eject_when_done=False)
        self.copied_card(3)
        self.uploads("uploaded")
        self.run_app("--check")
        self.assertEqual(self.status()["phase"], "safe")
        self.f.notify("⚠️ Check before formatting your 32 GB card", "1 file was moved.", "problem", self.rec())
        s = self.status()
        self.assertEqual((s["phase"], s["title"]), ("problem", "Check before formatting your 32 GB card"))

    def test_a_new_import_shows_no_numbers_of_the_last_one(self):
        self.copied_card(3)
        self.f.status_set(self.rec(), "inserted")
        self.f.status_set(self.rec(), "copying", "Importing", "")
        s = self.status()
        self.assertEqual(s["phase"], "copying")
        self.assertFalse({"copied", "copy_total", "uploaded", "upload_total"} & set(s))

    def test_numbers_never_make_a_card_safe(self):
        self.copied_card(3)
        before = self.status()["session"]
        self.f.status_count(self.rec(), copied=3, copy_total=3, uploaded=3, upload_total=3)
        self.f.status_left(self.rec(), 0)
        s = self.status()
        self.assertEqual((s["phase"], s["session"]), ("uploading", before))
        self.assertEqual(self.state(), "uploading")

    def test_only_the_safe_notifications_say_safe(self):
        import ast
        tree = ast.parse((REPO / "fuji_import.py").read_text())
        found = set()
        for fn in (n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef)):
            for call in (c for c in ast.walk(fn) if isinstance(c, ast.Call)):
                name = getattr(call.func, "id", "")
                args = [a.value for a in call.args if isinstance(a, ast.Constant)]
                phases = [k.value.value for k in call.keywords if k.arg == "phase" and isinstance(k.value, ast.Constant)]
                kinds = [k.value.value for k in call.keywords if k.arg == "kind" and isinstance(k.value, ast.Constant)]
                if (name == "notify" and "safe" in args + kinds) or "safe" in phases \
                        or (name == "status_set" and "safe" in args):
                    found.add(fn.name)
        self.assertEqual(found, {"announce_safe", "retry_eject"})

    def test_a_card_put_in_again_ends_the_old_verdict(self):
        self.safe_card(3)
        old = self.status()
        self.assertEqual(old["phase"], "safe")
        self.reinsert()
        seen = []
        real = self.f.status_set
        self.f.status_set = lambda rec, phase, *a: (seen.append(phase), real(rec, phase, *a))[1]
        self.run_app()
        self.assertEqual(seen[0], "inserted")       # the app ends the old live activity on this
        self.assertNotEqual(self.status()["session"], old["session"])

    def test_a_new_import_starts_from_zero(self):
        self.copied_card(3)
        folder = self.reinsert()
        self.photo(folder, "DSCF0099.RAF")
        self.run_app()
        s = self.status()
        self.assertEqual((s["copied"], s["copy_total"]), (1, 1))

    def test_a_problem_is_a_problem_with_the_notifications_words(self):
        self.copied_card(3)
        self.f.notify("⚠️ Check before formatting your 32 GB card", "2 files were moved.", "problem", self.rec())
        s = self.status()
        self.assertEqual((s["phase"], s["title"], s["detail"]), ("problem", "Check before formatting your 32 GB card",
                                                                  "2 files were moved."))

    def test_a_notice_without_a_card_or_a_state_is_not_shown(self):
        self.f.notify("✅ Everything is uploaded", "Nothing left to upload to Nextcloud.")
        self.assertFalse((self.home / "status.json").exists())
        self.f.notify("No photos on your 32 GB card", "Nothing to import.", "start", {"id": "x", "capacity": 32e9})
        self.assertFalse((self.home / "status.json").exists())

    def test_a_status_that_cannot_be_written_never_stops_an_import(self):
        with unittest.mock.patch.object(self.f, "status_db", side_effect=OSError("disk full")):
            self.copied_card(3)
        self.assertEqual(self.state(), "uploading")
        self.assertEqual(len(self.dest_files()), 3)
        self.assertIn("status not written", self.log())

    def test_old_entries_are_dropped(self):
        self.copied_card(3)
        data = json.loads((self.home / "status.json").read_text())
        for e in data["cards"].values():
            e["updated"] -= 3 * 86400
        (self.home / "status.json").write_text(json.dumps(data))
        self.f.status_count(self.rec(), copied=1)       # any write
        self.assertEqual(json.loads((self.home / "status.json").read_text())["cards"], {})

    def test_the_window_setting(self):
        self.assertEqual(self.f.status_window({}), "show")
        self.assertEqual(self.f.status_window({"status_window": "nonsense"}), "show")
        with self.assertRaises(ValueError):
            self.main_output("--set", "status_window=sometimes")

    def main_output(self, *args):
        out = io.StringIO()
        sys.argv = ["fuji_import.py", *args]
        with contextlib.redirect_stdout(out):
            self.f.main()
        return out.getvalue()



class SeveralCards(CardsComeOut):
    """A second card put in while the first is being copied, or while it uploads: each has its own row and its own
    verdict, the first comes out as soon as it is copied, and nothing is shared that could mix two cards up."""

    def two_cards(self, n=3):
        a, b = self.card("CARD"), self.card("CARD2")
        for i in range(1, n + 1):
            self.photo(a, f"DSCF{i:04d}.RAF")
            self.photo(b, f"DSCF{i + 100:04d}.RAF")
        return a, b

    def cards_status(self):
        return json.loads((self.home / "status.json").read_text())["cards"]

    def watch_copies(self, on_first_of):
        """Calls on_first_of[folder name](tmp) just before the first file of that card is copied."""
        real, seen = self.f.copy_verified, set()

        def copy(src, tmp):
            card = src.parents[2].name
            if card in on_first_of and card not in seen:
                seen.add(card)
                on_first_of[card](tmp)
            return real(src, tmp)
        self.f.copy_verified = copy

    def test_the_first_card_comes_out_before_the_second_is_copied(self):
        self.two_cards()
        self.uploads("uploading")
        out = {}
        self.watch_copies({"CARD2": lambda tmp: out.update(ejects=self.ejects, there=(self.vols / "CARD").exists())})
        self.run_app()
        self.assertEqual(out, {"ejects": 1, "there": False})
        self.assertEqual(self.ejects, 2)
        self.assertEqual(self.states(), ["uploading", "uploading"])

    def test_the_second_card_waits_in_its_own_row_while_the_first_copies(self):
        self.two_cards()
        self.uploads("uploading")
        seen = {}

        def look(tmp):
            seen.update(self.cards_status())
        self.watch_copies({"CARD": look})
        self.run_app()
        phases = {i: v["phase"] for i, v in seen.items()}
        self.assertEqual(sorted(phases.values()), ["copying", "waiting"], phases)
        queued = next(v for v in seen.values() if v["phase"] == "waiting")
        self.assertEqual(queued["copy_total"], 3)
        self.assertIn("is next", queued["title"])
        self.assertTrue(queued["note"])
        final = {v["phase"] for v in self.cards_status().values()}
        self.assertEqual(final, {"uploading"})      # nobody is left waiting once everything is copied

    def test_a_card_with_nothing_new_is_not_called_waiting(self):
        self.two_cards()
        self.run_app()
        rec = next(iter(self.f.read_cards().values()))
        before = self.log().count("is next")
        self.assertFalse(self.f.queue_card(self.out / "CARD2", rec, self.f.load_config()))
        self.assertEqual(self.log().count("is next"), before)

    def test_a_card_put_in_while_another_run_is_busy_is_told_it_is_waiting_once(self):
        self.photo(self.card(), "DSCF0001.RAF")
        self.f.HOME_DIR.mkdir(parents=True, exist_ok=True)
        import fcntl
        with (self.home / "lock").open("w") as lock:     # a run that is copying another card
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.run_app()
            self.run_app()                               # the 5-minute start: not told again
            s = self.status_of_only_card()
            self.assertEqual(s["phase"], "waiting")
            self.assertEqual(s["copy_total"], 1)
            self.assertEqual(self.log().count("is next"), 1)
        self.assertEqual(self.dest_files(), [])           # that run did not copy anything itself

    def test_a_card_the_busy_run_has_just_started_is_not_called_waiting(self):
        """Two cards put in together: the second start must not write "waiting" over a copy that has begun."""
        self.photo(self.card(), "DSCF0001.RAF")
        rec = {"id": "x", "capacity": 32e9}
        self.f.status_set(rec, "copying", "Importing from your 32 GB card", "1 file")
        self.f.say_waiting(rec, 1, "Nextcloud")
        self.assertEqual(self.cards_status()["x"]["phase"], "copying")
        self.assertNotIn("is next", self.log())

    def test_service_runs_do_not_tell_a_card_is_waiting(self):
        self.photo(self.card(), "DSCF0001.RAF")
        import fcntl
        with (self.home / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.run_app("--check")
            self.run_app("--backup")
        self.assertNotIn("is next", self.log())

    def test_a_card_in_line_stays_fresh_while_the_other_copies(self):
        """The window drops a waiting row that has not been touched for a while (a run that ended); the run that is
        copying touches it with every file."""
        rec, line = {"id": "x", "capacity": 32e9}, {"id": "y", "capacity": 64e9}
        self.f.status_set(rec, "copying", "Importing", "")
        self.f.say_waiting(line, 5, "Nextcloud")
        with self.f.status_db() as data:
            data["cards"]["y"]["updated"] -= 1000
        self.f.status_count(rec, copied=1)
        self.assertLess(time.time() - self.cards_status()["y"]["updated"], 5)

    def test_a_waiting_card_that_is_taken_out_stops_waiting(self):
        self.photo(self.card(), "DSCF0001.RAF")
        import fcntl
        with (self.home / "lock").open("w") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.run_app()
        shutil.move(str(self.vols / "CARD"), str(self.out / "CARD"))
        self.f.clear_waiting()
        self.assertNotEqual(self.status_of_only_card()["phase"], "waiting")

    def status_of_only_card(self):
        c = self.cards_status()
        self.assertEqual(len(c), 1, c)
        return next(iter(c.values()))

    def test_each_card_copies_through_a_folder_of_its_own(self):
        a, b = self.card("CARD"), self.card("CARD2")
        self.photo(a, "DSCF0001.RAF", b"a" * 3000)
        self.photo(b, "DSCF0001.RAF", b"b" * 3001)       # the same name on both
        parents = []
        real = self.f.copy_verified
        self.f.copy_verified = lambda src, tmp: (parents.append(tmp.parent), real(src, tmp))[1]
        self.run_app()
        self.assertEqual(len(set(parents)), 2)
        self.assertTrue(all(p.parent == self.f.STAGING for p in parents))
        self.assertEqual(len(self.dest_files()), 2)       # both photos kept, one under a new name
        self.assertEqual(list(self.f.STAGING.iterdir()), [])

    def test_staging_left_by_a_crash_is_cleared_at_the_next_start(self):
        left = self.f.STAGING / "abc123"
        left.mkdir(parents=True)
        (left / "DSCF0001.RAF").write_bytes(b"half")
        (self.f.STAGING / "old.JPG").write_bytes(b"half")
        self.run_app()
        self.assertEqual(list(self.f.STAGING.iterdir()), [])

if __name__ == "__main__":
    unittest.main(verbosity=2)
