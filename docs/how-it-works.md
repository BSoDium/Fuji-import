# How Fuji Import works

The [README](../README.md) covers installing and everyday use. This page is the detail behind it: how files are copied and checked, what happens when something goes wrong, other camera makes, and where everything is kept.

## Copying and checking

1. A LaunchAgent runs `agent.sh` at login, on every mount and every 5 minutes. It starts the app only if a camera card is present (`/Volumes/*/DCIM/*FUJI`, RAF files in `DCIM`, or any camera folder such as `DCIM/100CANON` on a FAT or exFAT card), uploads (photos or the settings backup) are still awaiting confirmation, files flagged "please check" are due to be looked for again (at most every 15 minutes, so a photo that comes back clears even with its card out), or a FAT or exFAT volume was inserted that Fuji Import hasn't looked at yet. That last one may be a card with no photos, which gets a "No photos on your card" notification once per insertion (each insertion has a new disk registry ID, kept in `no-photos-seen`). USB sticks and Mac disks are left alone: only a volume with a `DCIM` folder, or in a reader that calls itself an SD or card reader, is told about.
2. Each new file (not in the import history) is read from the card while bypassing the RAM cache, written to a private staging folder, flushed to disk (`F_FULLFSYNC`), then read again from both card and copy. All three checksums must match.
3. The copy is moved into the destination without ever overwriting: if a different file has the same name (camera counter reset), the new one gets a date suffix. Then it is recorded in the history, with its checksum. If a file's time on the card later shifts (clock or daylight saving change), the checksum shows it is the same photo, so photos you deleted don't come back.
4. The app asks macOS's File Provider for each file's upload state, the same state Finder's cloud icons show. When a file is reported uploaded and still has the checksum it was copied with, it goes on the **confirmed list**. A card is announced "Safe to format" only when **every** file on it is on that list. Anything else (still waiting, lost track of after a crash, imported on another Mac, an unknown file on the card) is never "safe". Errors and long delays raise an alert.

The card is only ever read. The Mac is kept awake during an import.

## Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and cards of the same size look alike. So the "safe to format" message ends with the card's last photo: frame number and time, as the camera shows them in playback.

"Safe to format" means every file reached Nextcloud, not that it is all still there: if you delete or move photos afterwards, the card is not re-checked against your folder. Photos you delete or edit in Nextcloud are never imported again from the card.

If a photo is deleted, moved out of the folder or saved over **before** its upload was confirmed, the card is not called safe. You get *"Check before formatting your 32 GB card"* instead: the original from the card may not be on Nextcloud. Nextcloud sometimes swaps a file for its own identical copy just after uploading it, so a file that is gone or changed is first looked at again for 10 minutes, still waiting (never "safe"): if a file with the copy's checksum is back and uploaded, it is confirmed with no warning.

**Before formatting a slot,** play back its last photo. It must match the last "safe to format" message.

On the X-T4: playback shows the slot icon and the frame number (`101-1122`) at the top right. Press and hold the playback button to switch slots (or playback menu > SWITCH SLOT). FORMAT (set-up menu > USER SETTING) then asks for the slot: pick the one you just checked.

"Safe" is worked out from the files actually on the card: new photos make it unsafe again until they are imported and uploaded. A "please check" belongs to the photo, not the card, so it also shows on the second card of the X-T4's Backup mode, and it stays after you delete other photos on the camera. It clears once the photo is found again in your folder, uploaded, by its checksum: on the regular checks (every 15 minutes at most) or when the card is put back in. Cards are told apart by their serial number, which the Mac's built-in reader reports (Fujifilm cameras leave the volume ID blank, so it can't be used).

## What happens when things go wrong

| Event | Result |
|---|---|
| Card pulled out mid-import | Alert with how many files were not imported. Reinsert to finish. Never reported safe to format. |
| Crash, power loss, killed process | Partial copies are discarded on next run; finished files are on disk and recorded as waiting for upload before they count as imported. Reinsert to finish. |
| Network down, Nextcloud closed or server down | Files wait on the Mac. If Nextcloud isn't running, it is started. Upload errors raise an alert only if they last over 10 minutes (short outages clear by themselves); after an hour without upload, a reminder. |
| Cloud drive folder unavailable (Nextcloud signed out, …) | Nothing is imported; alert. Waiting uploads keep waiting: they are not taken for deleted photos. |
| Photo deleted, moved out or saved over before its upload was confirmed | Looked at again for 10 minutes (the cloud drive may just be swapping it for its own copy), then a "Check before formatting" alert. The card is never reported safe to format. An edit is recognised by its checksum (a file Nextcloud already removed from the Mac is downloaded for it). A file that can't be read to check keeps waiting. |
| Videos or other media on the card that the app doesn't import | "Check before formatting" alert naming them. The card is never reported safe to format. |
| Photo folder renamed or moved in Nextcloud while uploads wait | Followed: uploads are confirmed in the new place. |
| Photo deleted, moved or edited after "safe to format" | Nothing: it is not imported again, and an edit saved over it is kept. |
| Clock or time zone changed (file times on the card shift) | Each photo is recognised by its checksum, so nothing is imported twice and deleted photos stay deleted. |
| Card read error or bad copy | File is skipped and listed; alert says not to format. |
| Disk full | Nothing is imported; alert. |
| Restart, logout, sleep | Picks up at login: a card left in is imported, waiting uploads are checked again, and Nextcloud is started if needed. |
| Mac lost | History and settings are in Nextcloud. Anything not yet "safe to format" is still on the card. |
| New Mac, reinstall or second Mac | The history restored from Nextcloud stops re-imports, but only uploads confirmed by a Mac count as proof. A card with other photos is checked against your folder by checksum: found and uploaded is safe, otherwise "Check before formatting". |

## Other cameras

Any card a camera formatted should work: the app looks for a camera folder in `DCIM` (`100CANON`, `100MSDCF`, `100NCZ_6`…, as the DCF standard names them), or for a video-only card's `PRIVATE/M4ROOT`, `MP_ROOT` or `AVCHD` folder, on a FAT or exFAT card that macOS reports as removable media. A Mac disk (APFS, HFS+) or an external SSD or hard disk holding a copy of an old card is ignored. Fujifilm cards are found as before, on any file system.

File types imported by default: JPEG, HEIF/HEIC, TIFF, MOV, MP4, and the RAW formats of Fujifilm (RAF), Canon (CR3, CR2, CRW), Nikon (NEF, NRW), Sony (ARW, ARQ pixel-shift, SRF, SR2), Panasonic (RW2), OM System/Olympus (ORF), Pentax (PEF), Leica, Ricoh and others (DNG), Samsung, Sigma, Hasselblad, Phase One, GoPro (GPR) and Insta360. Running the installer again adds types it hasn't offered before; types you added stay, and types you removed from `config.json` stay removed.

**Not tested with a real camera of another make,** only with virtual cards laid out like theirs. Known limits:

- Files are imported from `DCIM` and from the video folders of cameras that keep video outside it: Sony's XAVC clips (`PRIVATE/M4ROOT/CLIP`, and their proxies in `PRIVATE/M4ROOT/SUB` when the camera records them), older Sony MP4 clips (`MP_ROOT`) and AVCHD clips (`PRIVATE/AVCHD/BDMV/STREAM`, `.MTS`). The clips' metadata (`.XML`, such as Sony's `C0001M01.XML`, which some video editors read for timecode and lens data; copy it by hand if you need it), Sony's clip thumbnails (`PRIVATE/M4ROOT/THMBNL/*.JPG`) and AVCHD's indexes and playlists are left out without a word: the camera makes them from the clips. An AVCHD clip is imported as its `.MTS` file, which plays on a Mac, without the folder structure the camera's own playback needs.
- Any other file is never left out silently: a file in a folder Fuji Import doesn't know, or whose type is not in your settings or not known (for example Nikon's N-RAW `.NEV`), means the card is never called safe to format. You get *"Please check before formatting"*, naming the files to copy yourself. Only camera housekeeping files (thumbnails, catalogues, print orders, clip indexes) are left out without a word.
- Cards of other makes count only when macOS reports them as removable media. Some CFexpress readers report fixed media: such cards are ignored.
- "Last photo" in the safe-to-format message uses the folder and file numbers (`100-0042` for `100CANON/IMG_0042.CR3`), which matches most cameras' playback, but not all. A card with only video names its last clip instead (`C0012`), and a card with both names the last photo and the last clip, since a clip taken later doesn't change the last photo.

## Progress window and live activity

The importer writes `status.json` (in the data folder) next to every card notification: the notification's headline and text, a phase (`inserted`, `copying`, `uploading`, `safe`, `problem`) and progress numbers (files copied, files uploaded). `Fuji Import.app` watches the file and shows it. Nothing reads a number to decide a state: `safe` is written only by the code that sends the "safe to format" notification (`announce_safe`, `retry_eject`; a test checks that no other call site can), and the ring only draws the count of the step a card is in.

- The window (`app/Status.swift`) opens when a card starts copying while the app runs, once per insertion; closing it keeps it closed for that card. While it is up the app stays running after the import so the last word can be read; the LaunchAgent's next look, which would have started the app, makes the running one look again.
- How it moves (`app/Motion.swift` has every curve, `app/CardViews.swift` the shapes): one state becomes the next instead of being dissolved into it. A stage's ring closes and fills from the rim inwards while its arrow folds into the check mark, the line runs down to the next stage and wakes its ring, a headline keeps the words the two states share and moves them, and at the end both stages fold up into the card's symbol, which turns into the verdict. Rows and headline keep their height in every state, so nothing jumps. To let the last check mark be seen, the window holds a `safe` or `uploaded` verdict back for about a second (only when it was already showing that import, and never a `problem`; the notification and the live activity don't wait). With Reduce Motion on, states change at once.
- The live activity (`app/LiveActivity.swift`, `app/widget/`) needs macOS 27.3 and an SDK that has it. macOS only lets an app *start* one while it is in the foreground; Fuji Import counts as that while its window is up (ordered in front, it does not have to be the active app; the request is refused for the first moment after the window opens, so it is retried). Updating and ending are allowed from the background, so later runs started by the LaunchAgent carry on with it. It ends when the card is `safe`, after showing that for 4 seconds (macOS takes an ended activity off the menu bar at once; a `problem` arriving during those seconds is shown instead, never a stale check mark), is replaced when a card is put in again, and a `problem` stays until the card is safe. With an older SDK, `app/compile.sh` builds without it (`-DFUJI_NO_LIVE_ACTIVITY`) and `app/widget/build.sh` adds nothing: the app works as before.
- Without a paid developer account: the extension is signed ad hoc and sandboxed, the activity is local (no push), and no Shortcuts route is used (it needs a Team ID).
- `tests/status-demo.py` plays one card through the real status code for trying this by hand; `app/dev-bundle.sh` builds a throwaway copy of the app with its own bundle id; `tests/status-shots.sh` has the app draw its window in each state (`tests/status-fixtures`). `tests/status-film.sh` films a made-up import for looking at the motion frame by frame (`FUJI_IMPORT_SLOW=4` slows it down); it needs a screen nobody is using, such as a CI runner's.

## Settings backup

The `FujiImport` folder in your Nextcloud holds the settings and import history, not photos (a `README.md` there says so). Each change is saved as a new `backup-<date>.json`; earlier files are never rewritten, because a file locked on the server (for example after opening it in the web editor) would never receive changes. Old backups are kept.

You are warned if a backup can't be written, or hasn't reached Nextcloud after a day. Photo imports carry on.

## Settings

Settings live in `~/Library/Application Support/FujiImport/config.json`.

- **Change the photo folder:** `/usr/bin/python3 "$HOME/Library/Application Support/FujiImport/fuji_import.py" --choose-folder`
- **When cards are ejected** (in Fuji Import's window, or `fuji_import.py --set eject=copied|safe|never`): a card is ejected as soon as every photo is copied to the Mac and checked, so you can take it out while the upload goes on (a card that still holds a file Fuji Import doesn't import, or that has a "please check", stays in). `safe` keeps cards in until they are safe to format (`"eject_when_copied": false`); `never` turns ejecting off (`"eject_when_done": false`) and puts an **Eject Card** button on the copied and safe-to-format notifications instead (`fuji_import.py --eject CARD`, which ejects only a card in one of those two states, and then quietly changes its notification to a short "ejected", which keeps "don't format it yet" until the card is safe to format: the card leaving answers the click, and only a failure is shown). If something holds it (Spotlight, Photos) Fuji Import tries again a few times; while the Mac is locked it waits for the unlock, and the notification says "still mounted" until the card is out. Ejecting never makes a card safe to format.
- **Once photos are copied** (in the window, or `--set after_import=button|open|none`): `button` (default) puts a **Review Photos** button on the card's notifications, which opens Fuji Keep on the photo folder; `open` opens Fuji Keep there by itself as soon as the photos are copied, before they are uploaded; `none` does neither. Either way Fuji Keep is opened with `open -b local.fuji-cull FOLDER` (by bundle identifier, so it works whatever the app file is called), and only if it is installed. Fuji Keep shows the photos that came in since you last sorted first.
- **Progress window** (in the window, or `--set status_window=show|hide`): `show` (default) opens a window when a card starts copying, in front of other windows but without making Fuji Import the active app, so the keyboard stays where it was. It closes by itself 6 seconds after every card in it is `safe` or `uploaded`; a problem keeps it open. `hide` turns it off, and with it the live activity (see below).
- A run that saves `config.json` for another reason (the photo folder moved) keeps the file's values for these two settings, so a change made in the window meanwhile is never undone.
- **File types:** the `extensions` list. Running the installer again adds types it hasn't offered before; types you added stay, and types you removed stay removed.

Renaming or moving the photo folder inside Nextcloud is followed automatically. If it can't be found, you're asked to pick a folder.

## Installing from the source code

The release download and a clone of this repository hold the same files. From a clone:

```bash
git clone https://github.com/BSoDium/Fuji-import.git
cd Fuji-import
./install.sh ~/Library/CloudStorage/<your Nextcloud>/<photo folder>
```

`./install.sh` with no folder restores settings from the newest backup in a `FujiImport` folder in your cloud drives (from a previous Mac). `Install Fuji Import.command` is the same with a folder picker in front.

## Files

- `fuji_import.py`: the importer (uses the system Python 3.9, no dependencies)
- `upload_status.swift`: reads upload state from the File Provider, compiled at install
- `app/`: the Fuji Import app (button, permissions, notifications, progress window) and its icon, built at install; `app/widget/` is the live activity's extension
- `install.sh`, `uninstall.sh`: install, update and remove (`Install Fuji Import.command` and `Uninstall Fuji Import.command` run them from the Finder)
- `cull/`: Fuji Keep, the app to cull JPEG+RAF pairs in the photo folder (built separately; see [cull/README.md](../cull/README.md))
- `tests/run.sh`: failure tests on virtual cards (crash, card removal, name clash, missing drive, two cards, eject, re-insertion, upload errors, settings backup and restore, other makes, a card with no photos and the LaunchAgent's script, the Eject Card button), then `tests/test_importer.py`. macOS only.
- `tests/test_importer.py`: what happens after import (deleting, moving and editing in Nextcloud before and after upload, clock shifts, checksum failures, other makes' card layouts), on cards made of plain folders. Runs anywhere: `python3 tests/test_importer.py`
- `tests/card-check.sh`: read-only check with a real card inserted

Runtime data: `~/Library/Application Support/FujiImport` (`config.json`, `imported.txt`, `pending.json`, `cards.json`, `import.log`).
