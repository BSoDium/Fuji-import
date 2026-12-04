#!/usr/bin/python3
"""What happens to photos after they are imported, on cards made of plain folders.

Runs on macOS and Linux with no setup: /usr/bin/python3 tests/test_importer.py
(tests/run.sh runs it too, after the scenarios that need real FAT cards made with hdiutil.)

Nextcloud is played by a stand-in for the upload-status tool: each file's upload state is whatever the test sets,
and a file that is not there is "missing", as with the real tool.
"""
import contextlib, hashlib, warnings, importlib, io, json, os, shutil, sys, tempfile, time, unittest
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
               "FUJI_IMPORT_UPLOAD_WAIT": "0"}
        old = {k: os.environ.get(k) for k in env}
        os.environ.update(env)
        self.addCleanup(lambda: [os.environ.pop(k) if v is None else os.environ.__setitem__(k, v)
                                 for k, v in old.items()])
        import fuji_import
        self.f = importlib.reload(fuji_import)          # picks up the paths above
        self.f.filesystem = lambda vol: "msdos"         # folders stand in for FAT cards
        self.f.volume_info = lambda vol: {}             # on a Mac, diskutil would describe the disk holding the folder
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
        self.assertEqual(self.warnings("Please check before formatting"), 1)
        self.assertIn("1 file moved, deleted or changed before the upload could be confirmed", self.log())
        self.assertNotIn("is safe to format", self.log())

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
        self.assertEqual(self.warnings("Please check before formatting"), 1)
        self.f.AUTO_MARK.unlink(missing_ok=True)
        self.run_app("--manual")        # the button: says where the card stands
        self.assertEqual(self.warnings("Please check before formatting"), 2)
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
        self.assertEqual(self.log().count("is safe to format"), 1)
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
        self.assertEqual(self.warnings("Please check"), 0)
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
        with self.f.card_db() as data:     # rewrite the record and the waiting upload as the earlier version had them
            (cid, rec), = data["cards"].items()
            old = f"{cid}|{T0}"
            data["cards"] = {old: {**rec, "id": old}}
        self.f.save_pending([{"card": old, "started": time.time(), "files": [], "keys": {}, "total": 0, "warned": 0}])
        self.run_app()
        self.assertEqual(list(self.f.read_cards()), [cid])
        self.assertEqual(self.state(), "check")
        self.assertEqual(self.f.load_pending(), [])

    def test_shifted_photo_with_new_content_is_imported(self):
        """Counter reset: same name and size, other time and other photo. Both are kept."""
        folder, photos = self.safe_card(1)
        old = self.sha(photos[0])
        size = photos[0].stat().st_size
        self.photo(folder, "DSCF0001.RAF", os.urandom(size), when=T0 + 86400)
        self.run_app()
        self.assertEqual(len(self.dest_files()), 2)
        self.assertEqual(self.sha(self.dest / "DSCF0001.RAF"), old)
        self.assertEqual(self.state(), "safe")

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
        self.assertEqual(self.warnings("could not be copied (DSCF0002.RAF)"), 1)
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
            with self.subTest(make):
                d = self.card(name=make.replace(" ", "_"), folder=folder)
                for n in names:
                    self.photo(d, n)
        self.run_app()
        expected = sorted(n for _, names in self.LAYOUTS.values() for n in names)
        self.assertEqual(self.dest_files(), expected)
        self.assertEqual(self.states(), ["safe"] * len(self.LAYOUTS))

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

    def test_exfat_card(self):
        self.f.filesystem = lambda vol: "exfat"
        self.photo(self.card(folder="100CANON"), "IMG_0001.CR3")
        self.run_app()
        self.assertEqual(self.dest_files(), ["IMG_0001.CR3"])

    def test_install_offers_the_same_file_types(self):
        install = (REPO / "install.sh").read_text()
        for ext in self.f.DEFAULT_EXTENSIONS:
            self.assertIn(f'"{ext}"', install)

    def test_mount_table_is_read(self):
        table = ("/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)\n"
                 "/dev/disk4s1 on /Volumes/NO NAME (msdos, local, nodev, nosuid, noowners, noatime)\n"
                 "/dev/disk5s1 on /Volumes/EOS_DIGITAL (exfat, local, nodev, nosuid, noowners)\n")
        self.assertEqual(self.f.parse_mounts(table), {"/": "apfs", "/Volumes/NO NAME": "msdos",
                                                      "/Volumes/EOS_DIGITAL": "exfat"})


if __name__ == "__main__":
    unittest.main(verbosity=2)
