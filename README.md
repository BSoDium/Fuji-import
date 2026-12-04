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
   Settings and the import history are restored from the `FujiImport` folder in your Nextcloud.
3. Insert a card. Click **Allow** when macOS asks for access to the card and to Nextcloud.

## Use

- **Automatic:** insert a card. You get a notification when the import starts and when it ends, then an alert when everything is on the server ("safe to format").
- **Button:** open **Fuji Import** (in `~/Applications`, or via Spotlight). It imports any inserted card, then opens the status window.
- **Status window:** every card seen in the last 30 days, with its state (importing, not fully imported, uploading, check, safe to format), whether it is inserted, and what is on it. **Name a card…** gives a card a nickname, such as the letter on a sticker. Names are kept on the Mac and in the Nextcloud backup, never written to the card.
- **Change folder:** `/usr/bin/python3 "$HOME/Library/Application Support/FujiImport/fuji_import.py" --choose-folder`
- **Uninstall:** `bash "$HOME/Library/Application Support/FujiImport/uninstall.sh"`

Renaming or moving the destination folder inside Nextcloud is followed automatically. If it can't be found, you're asked to pick a folder.

## How it works

1. A LaunchAgent runs on every mount and every 5 minutes. It starts the app only if a camera card is present (`/Volumes/*/DCIM/*FUJI`, or RAF files in `DCIM`) or uploads are still awaiting confirmation.
2. Each new file (not in the import history) is read from the card while bypassing the RAM cache, written to a private staging folder, flushed to disk (`F_FULLFSYNC`), then read again from both card and copy. All three checksums must match.
3. The copy is moved into the destination without ever overwriting: if a different file has the same name (camera counter reset), the new one gets a date suffix. Then it is recorded in the history.
4. The app asks macOS's File Provider for each file's upload state, the same state Finder's cloud icons show. When every file from the card is uploaded, it announces "Safe to format". Errors and long delays raise an alert.

The card is only ever read. The Mac is kept awake during an import.

## What happens when things go wrong

| Event | Result |
|---|---|
| Card pulled out mid-import | Alert with how many files were not imported. Reinsert to finish. Never reported safe to format. |
| Crash, power loss, killed process | Partial copies are discarded on next run; finished files are on disk. Reinsert to finish. |
| Network down, Nextcloud closed or server down | Files wait on the Mac. Upload errors raise an alert; after an hour without upload, a reminder (and a hint if Nextcloud isn't running). |
| Nextcloud folder unavailable | Nothing is imported; alert. |
| Card read error or bad copy | File is skipped and listed; alert says not to format. |
| Disk full | Nothing is imported; alert. |
| Mac lost | History and settings are in Nextcloud. Anything not yet "safe to format" is still on the card. |

## Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and every card from one camera has the same volume name. So Fuji Import describes each card by what you can check on the camera:

> Card "A" (64 GB) is safe to format: everything on it is on the server (312 photos, frames 100-0699 → 101-1120, last shot 4 Dec 14:32). Before formatting, open playback for that slot: the last frame must be 101-1120.

**Rule:** before formatting a slot, play back its last photo. Its frame number and time must match a card the status window marks **SAFE TO FORMAT**.

On the X-T4: during playback the top right shows the slot icon and the frame number as `folder-file` (`101-1120`). Press and hold the playback button to switch slots (playback menu > SWITCH SLOT). FORMAT (set-up menu > USER SETTING) then asks for the slot: pick the one you just checked.

"Safe" is worked out from the files actually on the card: new photos on it make it unsafe again until they are imported and uploaded. A card is identified by its own serial number, which the Mac's built-in reader reports and formatting doesn't change, so nicknames stay. (Fujifilm cameras leave the volume ID blank, so it can't tell cards apart.) With a reader that doesn't report the serial, a card is identified by its first file instead, and its nickname must be given again after each format.

## Files

- `fuji_import.py`: the importer (uses the system Python 3.9, no dependencies)
- `upload_status.swift`: reads upload state from the File Provider, compiled at install
- `install.sh`, `uninstall.sh`
- `tests/run.sh`: failure tests on a virtual card (crash, card removal, name clash, missing drive, two cards)
- `tests/card-check.sh`: read-only check with a real card inserted

Runtime data: `~/Library/Application Support/FujiImport` (`config.json`, `imported.txt`, `pending.json`, `cards.json`, `import.log`).
