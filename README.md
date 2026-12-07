# Fuji Import

Copies new photos from a camera's SD card (made for Fujifilm; [other makes](#other-cameras) should work too) into a cloud folder (Nextcloud) as soon as the card is inserted on a Mac, then tells you when every file has reached the server and the card is safe to format.

## Install

Requires macOS, the Nextcloud desktop client (macOS File Provider version), and Apple's Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/BSoDium/fuji-import.git
cd fuji-import
./install.sh ~/Library/CloudStorage/Nextcloud-…/Elliot
```

### On a new Mac

1. Install Nextcloud and sign in. Wait until your folders appear in Finder.
2. Install the Command Line Tools, clone this repository and run `./install.sh` **without** a folder.
   Settings and the import history are restored from the newest backup in the `FujiImport` folder in your Nextcloud.
3. Insert a card. Click **Allow** when macOS asks for access to the card and to Nextcloud.

## Use

- **Automatic:** insert a card. Each card gets **one notification that updates itself** as it goes, grouped per card in Notification Center. Only "safe to format" and problems make a sound:
  - 📥 **Importing from your 32 GB card**: keep the card in.
  - ☁️ **You can take out your 32 GB card, but don't format it yet**: every photo is copied to the Mac and checked against the card, and the card has been ejected. The upload to Nextcloud goes on without it.
  - ✅ **Everything from your 32 GB card is on Nextcloud**: told when the upload finishes after the card was taken out. Fuji Import can't see the card any more, so it says what to check: format it only if you haven't taken photos on it since (its last photo in the camera's playback should still be the one named). Insert it to let Fuji Import check and say "safe to format".
  - ✅ **Your 32 GB card is safe to format**: it has been ejected, you can take it out. All your files have been backed up to Nextcloud. Last photo: 101-1122, 4 Dec 18:08.
  - ✅ **Your 32 GB card is safe to format, still mounted**: macOS couldn't eject it (or the Mac is locked, and macOS releases a card only after the unlock). Eject it in the Finder; Fuji Import also tries again every 5 minutes and updates the notification once it's out.
  - ⚠️ **Please do not format your 32 GB card**: something went wrong. These also open an alert, so they can't be missed.
- **Button:** open **Fuji Import** (in `~/Applications`, or via Spotlight). It imports any inserted card and tells you where it stands. With no card in, it says whether uploads are finished.
- **First run:** macOS asks to allow notifications from Fuji Import and access to the card: click **Allow**. If notifications were refused, turn them on in System Settings > Notifications > Fuji Import (until then, plain notifications are used).
- **Eject:** a card is ejected as soon as every photo is copied to the Mac and checked, so you can take it out while the upload goes on (a card that still holds a file Fuji Import doesn't import, or that has a "please check", stays in). To keep cards in until they are safe to format, as before, set `"eject_when_copied": false` in `config.json`. If something holds it (Spotlight, Photos) Fuji Import tries again a few times; while the Mac is locked it waits for the unlock. The notification says "still mounted" until the card is out. To turn ejecting off, set `"eject_when_done": false` in `config.json`.
- **Change folder:** `/usr/bin/python3 "$HOME/Library/Application Support/FujiImport/fuji_import.py" --choose-folder`
- **Uninstall:** `bash "$HOME/Library/Application Support/FujiImport/uninstall.sh"`

Renaming or moving the destination folder inside Nextcloud is followed automatically. If it can't be found, you're asked to pick a folder.

**Notifications on a new Mac:** in System Settings > Notifications > Fuji Import, turn on *Allow notifications* and turn off *Summarise notifications*, so warnings are never reworded. We found no way for an app to opt out itself.

## How it works

1. A LaunchAgent runs at login, on every mount and every 5 minutes. It starts the app only if a camera card is present (`/Volumes/*/DCIM/*FUJI`, RAF files in `DCIM`, or any camera folder such as `DCIM/100CANON` on a FAT or exFAT card) or uploads (photos or the settings backup) are still awaiting confirmation.
2. Each new file (not in the import history) is read from the card while bypassing the RAM cache, written to a private staging folder, flushed to disk (`F_FULLFSYNC`), then read again from both card and copy. All three checksums must match.
3. The copy is moved into the destination without ever overwriting: if a different file has the same name (camera counter reset), the new one gets a date suffix. Then it is recorded in the history, with its checksum. If a file's time on the card later shifts (clock or daylight saving change), the checksum shows it is the same photo, so photos you deleted don't come back.
4. The app asks macOS's File Provider for each file's upload state, the same state Finder's cloud icons show. When a file is reported uploaded and still has the checksum it was copied with, it goes on the **confirmed list**. A card is announced "Safe to format" only when **every** file on it is on that list. Anything else (still waiting, lost track of after a crash, imported on another Mac, an unknown file on the card) is never "safe". Errors and long delays raise an alert.

The card is only ever read. The Mac is kept awake during an import.

## Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and cards of the same size look alike. So the "safe to format" message ends with the card's last photo: frame number and time, as the camera shows them in playback.

"Safe to format" means every file reached Nextcloud, not that it is all still there: if you delete or move photos afterwards, the card is not re-checked against your folder. Photos you delete or edit in Nextcloud are never imported again from the card.

If a photo is deleted, moved out of the folder or saved over **before** its upload was confirmed, the card is not called safe. You get *"Please check before formatting your 32 GB card"* instead: the original from the card may not be on Nextcloud.

**Before formatting a slot,** play back its last photo. It must match the last "safe to format" message.

On the X-T4: playback shows the slot icon and the frame number (`101-1122`) at the top right. Press and hold the playback button to switch slots (or playback menu > SWITCH SLOT). FORMAT (set-up menu > USER SETTING) then asks for the slot: pick the one you just checked.

"Safe" is worked out from the files actually on the card: new photos make it unsafe again until they are imported and uploaded. A "please check" belongs to the photo, not the card, so it also shows on the second card of the X-T4's Backup mode, and it stays after you delete other photos on the camera. It clears once the photo is found again in your folder, uploaded. Cards are told apart by their serial number, which the Mac's built-in reader reports (Fujifilm cameras leave the volume ID blank, so it can't be used).

## What happens when things go wrong

| Event | Result |
|---|---|
| Card pulled out mid-import | Alert with how many files were not imported. Reinsert to finish. Never reported safe to format. |
| Crash, power loss, killed process | Partial copies are discarded on next run; finished files are on disk and recorded as waiting for upload before they count as imported. Reinsert to finish. |
| Network down, Nextcloud closed or server down | Files wait on the Mac. If Nextcloud isn't running, it is started. Upload errors raise an alert only if they last over 10 minutes (short outages clear by themselves); after an hour without upload, a reminder. |
| Nextcloud folder unavailable | Nothing is imported; alert. Waiting uploads keep waiting: they are not taken for deleted photos. |
| Photo deleted, moved out or saved over before its upload was confirmed | "Please check before formatting" alert. The card is never reported safe to format. An edit is recognised by its checksum (a file Nextcloud already removed from the Mac is downloaded for it). A file that can't be read to check keeps waiting. |
| Videos or other media on the card that the app doesn't import | "Please check before formatting" alert naming them. The card is never reported safe to format. |
| Photo folder renamed or moved in Nextcloud while uploads wait | Followed: uploads are confirmed in the new place. |
| Photo deleted, moved or edited after "safe to format" | Nothing: it is not imported again, and an edit saved over it is kept. |
| Clock or time zone changed (file times on the card shift) | Each photo is recognised by its checksum, so nothing is imported twice and deleted photos stay deleted. |
| Card read error or bad copy | File is skipped and listed; alert says not to format. |
| Disk full | Nothing is imported; alert. |
| Restart, logout, sleep | Picks up at login: a card left in is imported, waiting uploads are checked again, and Nextcloud is started if needed. |
| Mac lost | History and settings are in Nextcloud. Anything not yet "safe to format" is still on the card. |
| New Mac, reinstall or second Mac | The history restored from Nextcloud stops re-imports, but only uploads confirmed by a Mac count as proof. A card with other photos is checked against your folder by checksum: found and uploaded is safe, otherwise "Please check before formatting". |

## Other cameras

Any card a camera formatted should work: the app looks for a camera folder in `DCIM` (`100CANON`, `100MSDCF`, `100NCZ_6`…, as the DCF standard names them) on a FAT or exFAT card that macOS reports as removable media. A Mac disk (APFS, HFS+) or an external SSD or hard disk holding a copy of an old card is ignored. Fujifilm cards are found as before, on any file system.

File types imported by default: JPEG, HEIF/HEIC, TIFF, MOV, MP4, and the RAW formats of Fujifilm (RAF), Canon (CR3, CR2, CRW), Nikon (NEF, NRW), Sony (ARW, SRF, SR2), Panasonic (RW2), OM System/Olympus (ORF), Pentax (PEF), Leica, Ricoh and others (DNG), Samsung, Sigma, Hasselblad, Phase One, GoPro (GPR) and Insta360. Running `./install.sh` again adds types it hasn't offered before; types you added stay, and types you removed from `config.json` stay removed.

**Not tested with a real camera of another make,** only with virtual cards laid out like theirs. Known limits:

- Only files in `DCIM` are imported. Cameras that save video elsewhere (Sony's `PRIVATE/M4ROOT`, AVCHD) won't have their videos imported. Such a card is never called safe to format: you get *"Please check before formatting"*, naming the files to copy yourself. The same goes for any file in `DCIM` whose type is not in your settings or not known (for example Nikon's N-RAW `.NEV`). Only camera housekeeping files (thumbnails, catalogues, print orders) are left out without a word.
- Cards of other makes count only when macOS reports them as removable media. Some CFexpress readers report fixed media: such cards are ignored.
- "Last photo" in the safe-to-format message uses the folder and file numbers (`100-0042` for `100CANON/IMG_0042.CR3`), which matches most cameras' playback, but not all.

## Settings backup

The `FujiImport` folder in your Nextcloud holds the settings and import history, not photos (a `README.md` there says so). Each change is saved as a new `backup-<date>.json`; earlier files are never rewritten, because a file locked on the server (for example after opening it in the web editor) would never receive changes. Old backups are kept.

You are warned if a backup can't be written, or hasn't reached Nextcloud after a day. Photo imports carry on.

## Files

- `fuji_import.py`: the importer (uses the system Python 3.9, no dependencies)
- `upload_status.swift`: reads upload state from the File Provider, compiled at install
- `app/`: the Fuji Import app (button, permissions, notifications) and its icon, built at install
- `install.sh`, `uninstall.sh`
- `cull/`: Fuji Cull, a prototype app to cull JPEG+RAF pairs in the photo folder (not installed; see [cull/README.md](cull/README.md))
- `tests/run.sh`: failure tests on virtual cards (crash, card removal, name clash, missing drive, two cards, eject, re-insertion, upload errors, settings backup and restore, other makes), then `tests/test_importer.py`. macOS only.
- `tests/test_importer.py`: what happens after import (deleting, moving and editing in Nextcloud before and after upload, clock shifts, checksum failures, other makes' card layouts), on cards made of plain folders. Runs anywhere: `python3 tests/test_importer.py`
- `tests/card-check.sh`: read-only check with a real card inserted

Runtime data: `~/Library/Application Support/FujiImport` (`config.json`, `imported.txt`, `pending.json`, `cards.json`, `import.log`).
