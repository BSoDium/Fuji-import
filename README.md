# Fuji Import

Copies new photos from a Fujifilm SD card into a cloud folder (Nextcloud) as soon as the card is inserted on a Mac, then tells you when every file has reached the server and the card is safe to format.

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
  - ☁️ **Uploading from your 32 GB card**: copied to the Mac, not yet on Nextcloud. Do not format.
  - ✅ **Your 32 GB card is safe to format**: all your files have been backed up to Nextcloud. The card has been ejected. Last photo: 101-1122, 4 Dec 18:08.
  - ⚠️ **Please do not format your 32 GB card**: something went wrong. These also open an alert, so they can't be missed.
- **Button:** open **Fuji Import** (in `~/Applications`, or via Spotlight). It imports any inserted card and tells you where it stands. With no card in, it says whether uploads are finished.
- **First run:** macOS asks to allow notifications from Fuji Import and access to the card: click **Allow**. If notifications were refused, turn them on in System Settings > Notifications > Fuji Import (until then, plain notifications are used).
- **Eject:** a card is ejected once it is safe to format (not before), so you can pull it out and put it back in the camera. To turn this off, set `"eject_when_done": false` in `config.json`.
- **Change folder:** `/usr/bin/python3 "$HOME/Library/Application Support/FujiImport/fuji_import.py" --choose-folder`
- **Uninstall:** `bash "$HOME/Library/Application Support/FujiImport/uninstall.sh"`

Renaming or moving the destination folder inside Nextcloud is followed automatically. If it can't be found, you're asked to pick a folder.

**Notifications on a new Mac:** in System Settings > Notifications > Fuji Import, turn on *Allow notifications* and turn off *Summarise notifications*, so warnings are never reworded. We found no way for an app to opt out itself.

## How it works

1. A LaunchAgent runs at login, on every mount and every 5 minutes. It starts the app only if a camera card is present (`/Volumes/*/DCIM/*FUJI`, or RAF files in `DCIM`) or uploads (photos or the settings backup) are still awaiting confirmation.
2. Each new file (not in the import history) is read from the card while bypassing the RAM cache, written to a private staging folder, flushed to disk (`F_FULLFSYNC`), then read again from both card and copy. All three checksums must match.
3. The copy is moved into the destination without ever overwriting: if a different file has the same name (camera counter reset), the new one gets a date suffix. Then it is recorded in the history, with its checksum. If a file's time on the card later shifts (clock or daylight saving change), the checksum shows it is the same photo, so photos you deleted don't come back.
4. The app asks macOS's File Provider for each file's upload state, the same state Finder's cloud icons show. When every file from the card is uploaded, it announces "Safe to format". Errors and long delays raise an alert.

The card is only ever read. The Mac is kept awake during an import.

## Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and cards of the same size look alike. So the "safe to format" message ends with the card's last photo: frame number and time, as the camera shows them in playback.

"Safe to format" means every file reached Nextcloud, not that it is all still there: if you delete or move photos afterwards, the card is not re-checked against your folder.

**Before formatting a slot,** play back its last photo. It must match the last "safe to format" message.

On the X-T4: playback shows the slot icon and the frame number (`101-1122`) at the top right. Press and hold the playback button to switch slots (or playback menu > SWITCH SLOT). FORMAT (set-up menu > USER SETTING) then asks for the slot: pick the one you just checked.

"Safe" is worked out from the files actually on the card: new photos make it unsafe again until they are imported and uploaded. Cards are told apart by their serial number, which the Mac's built-in reader reports (Fujifilm cameras leave the volume ID blank, so it can't be used).

## What happens when things go wrong

| Event | Result |
|---|---|
| Card pulled out mid-import | Alert with how many files were not imported. Reinsert to finish. Never reported safe to format. |
| Crash, power loss, killed process | Partial copies are discarded on next run; finished files are on disk. Reinsert to finish. |
| Network down, Nextcloud closed or server down | Files wait on the Mac. If Nextcloud isn't running, it is started. Upload errors raise an alert only if they last over 10 minutes (short outages clear by themselves); after an hour without upload, a reminder. |
| Nextcloud folder unavailable | Nothing is imported; alert. |
| Card read error or bad copy | File is skipped and listed; alert says not to format. |
| Disk full | Nothing is imported; alert. |
| Restart, logout, sleep | Picks up at login: a card left in is imported, waiting uploads are checked again, and Nextcloud is started if needed. |
| Mac lost | History and settings are in Nextcloud. Anything not yet "safe to format" is still on the card. |

## Settings backup

The `FujiImport` folder in your Nextcloud holds the settings and import history, not photos (a `README.md` there says so). Each change is saved as a new `backup-<date>.json`; earlier files are never rewritten, because a file locked on the server (for example after opening it in the web editor) would never receive changes. Old backups are kept.

You are warned if a backup can't be written, or hasn't reached Nextcloud after a day. Photo imports carry on.

## Files

- `fuji_import.py`: the importer (uses the system Python 3.9, no dependencies)
- `upload_status.swift`: reads upload state from the File Provider, compiled at install
- `app/`: the Fuji Import app (button, permissions, notifications) and its icon, built at install
- `install.sh`, `uninstall.sh`
- `tests/run.sh`: failure tests on virtual cards (crash, card removal, name clash, missing drive, two cards, eject, re-insertion, upload errors, settings backup and restore)
- `tests/card-check.sh`: read-only check with a real card inserted

Runtime data: `~/Library/Application Support/FujiImport` (`config.json`, `imported.txt`, `pending.json`, `cards.json`, `import.log`).
