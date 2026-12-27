# Fuji Import

Copies the photos from a camera's SD card to a folder in your cloud drive when you put the card in, and tells you when the card can be formatted.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/import-dark.webp">
  <img src="docs/images/import-light.webp" alt="The progress window during an import: the card is copied to the Mac, the card is ejected, the files upload to Nextcloud, and the window ends on 'Your 32 GB card is safe to format'" width="400">
</picture>

[Download for Mac](https://github.com/BSoDium/Fuji-import/releases/latest) · free · MIT · [How to install](#install)

> [!NOTE]
> **The first time, macOS will refuse to open the download.** These free apps aren't signed by Apple. It takes one click in System Settings or one line in Terminal: see [Opening a downloaded app or installer](#opening-a-downloaded-app-or-installer).

> [!IMPORTANT]
> **Never format a card until Fuji Import says it is safe to format.** Until then the card may hold the only copy of some photos. When you first try it, use a card whose photos also exist somewhere else.

## Why this exists

Getting photos off an SD card is the easy part. The hard part is knowing when you can wipe it.

Drag the files into a synced folder and the Finder says "done" long before your cloud client has uploaded anything. If the Wi-Fi drops, the laptop sleeps or the sync client chokes on a file, that card is still your only copy, and the next thing you do with it is format it in the camera.

Fuji Import is built around that gap. It copies the card, then keeps watching until the cloud drive itself reports every file as uploaded, and only then says "safe to format". Nothing is ever written to the card, and nothing in your photo folder is overwritten.

It was written for a Fujifilm X-T4 and a Nextcloud folder. It reads upload state through macOS's File Provider, so any cloud drive that shows up in the Finder sidebar should work, and cards from other cameras, Sony included, should too ([Supported cameras](#supported-cameras)). Only Fujifilm and Nextcloud have been tried with the real thing.

## What happens when you insert a card

1. **Copy.** Each new file is read from the card (bypassing the RAM cache), written to a staging folder, flushed to disk with `F_FULLFSYNC`, then read back from both the card and the copy. All three checksums have to match.
2. **File.** The copy moves into your photo folder without ever overwriting: if a different file has the same name (the camera's counter wrapped), the new one gets a date suffix. The checksum goes into an import history, so a photo you delete later doesn't come back.
3. **Wait for the upload.** Fuji Import asks macOS for each file's upload state, the same one behind the little cloud icons in the Finder. A file counts once it's reported uploaded *and* still has the checksum it was copied with.
4. **Say so.** The card is called safe only when every file on it is confirmed. Still waiting, lost track of after a crash, imported on another Mac, a file it doesn't recognise: none of these is ever "safe".

You get one notification per card, and it updates itself as things move. If you close the lid or lose the connection, the import picks up where it stopped. The slow details (crash recovery, deleted-before-upload photos, a card that was pulled mid-import) are in [how it works](docs/how-it-works.md).

### Watching it

A **progress window** opens when a card starts copying. It shows up in front of your other windows without taking the keyboard from whatever you're typing in, lists the two steps, copying and uploading, with how many files are done, and closes itself a few seconds after everything is uploaded. Close it earlier with ⌘W or Esc if it's in the way; the import carries on regardless. It only ever says "safe to format" when the notification does.

On macOS 27.3 or later the same progress also appears as a **live activity** in the menu bar: a small ring with a word and a percentage while it works, and the full card when you click it.

<table>
<tr>
<td align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/live-pills-dark.png">
  <img src="docs/images/live-pills-light.png" alt="The live activity in the menu bar in four states: Copying 25%, Uploading, Safe to format, Check card" width="420">
</picture>

</td>
<td align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/live-panel-uploading-dark.png">
  <img src="docs/images/live-panel-uploading-light.png" alt="The live activity opened: don't format your 256 GB card yet, uploading to Nextcloud, 4 of 28" width="420">
</picture>

</td>
</tr>
</table>

<sub>Drawn by the app on a macOS 27 build machine with made-up cards; the menu bar around the pills is left out.</sub>

### What the notification says

| Headline | What it means |
|---|---|
| **Importing from your 32 GB card** | Photos are being copied to your Mac. Keep the card in. |
| **Don't format your 32 GB card yet** | Copied, now uploading. If the body starts with *Ejected, you can take it out*, every photo is on the Mac and checked, and the upload carries on without the card. **Don't format it.** |
| **Your 32 GB card is fully uploaded** | The upload finished after you took the card out. Fuji Import can't see the card any more, so format it only if you haven't shot on it since (its last photo in playback should be the one named). Or put it back in and let it check. |
| **Your 32 GB card is safe to format** | Every photo on it is on your cloud drive and the card is ejected. |
| **32 GB card safe to format, not ejected** | Safe, but macOS couldn't eject it (or the Mac was locked). Eject it in the Finder first. |
| **No photos on your 32 GB card** | Nothing to import: no `DCIM` folder, or an empty one. If you shot something, check which slot the camera saved to. If the card holds files of a kind Fuji Import doesn't copy, it says so instead ("can't copy anything from your card") and never calls the card empty. Shown once per insertion, with an **Eject Card** button. |
| **Don't format your 32 GB card** | Something went wrong. An alert stays up until you close it. |
| **Check before formatting your 32 GB card** | Some files may not be on your cloud drive: a video type Fuji Import doesn't copy, or a photo you deleted before it finished uploading. The message lists them. |

Headlines are short and lead with the verdict, because a banner only shows the title on one line. Only "safe to format" and problems make a sound.

Once photos are copied, the notification has a **Review Photos** button that opens [Fuji Keep](#fuji-keep) on them, so you can sort while they upload. A card you eject yourself gets an **Eject Card** button. Ejecting never makes a card safe to format: wait for the verdict.

**To check where things stand,** open **Fuji Import** from Spotlight or your `Applications` folder in your home directory: it imports any card that's in and tells you whether uploads have finished. Its window also has the settings: when cards are ejected (as soon as they're copied, only once they're safe to format, or never), and what happens once photos are copied (a Review Photos button, Fuji Keep opening by itself, or nothing).

### Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and SD cards all look alike. So the "safe to format" message ends with the card's **last photo**: its number and time, as playback shows them (*Last photo: 101-1122, 4 Dec 18:08*).

Before you format, play back the last photo of that slot on the camera. It has to match the message. On the X-T4, playback shows the slot and photo number (`101-1122`) at the top right, and holding the playback button switches slots. FORMAT (set-up menu ▸ USER SETTING) then asks which slot: pick the one you just checked.

Take new photos on the card and it's no longer safe until those are imported and uploaded too.

## Fuji Keep

Importing is half the job; the other half is deciding what to keep. **Fuji Keep** is a separate, smaller app for going through what Fuji Import brought in. It shows each JPEG and RAW pair as one photo, folds bursts into stacks, and lets you keep both, only the JPEG, only the RAW, or neither with a single key. Nothing leaves the folder until you move it to the Trash, after a summary, and ⌘Z puts it back. It never touches a photo that hasn't finished uploading, so it can't undo a "safe to format".

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-marked-dark.webp">
  <img src="docs/images/keep-marked-light.webp" alt="Fuji Keep: a grid of photos with some marked Keep Both, Delete both or Keep RAW only, filters along the top and a Move to Trash button" width="900">
</picture>

<sub>Fuji Keep's demo library (Help ▸ Open Demo Library), with free sample photos from Pexels ([credits](docs/images/CREDITS.md)). Your photos never leave your Mac or your cloud folder.</sub>

<table>
<tr>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-details-dark.webp">
  <img src="docs/images/keep-details-light.webp" alt="The details panel next to the grid: file sizes, the mark buttons with their keys, and a burst of four frames">
</picture>

*The panel shows the pair's files and every mark with its key. Bursts open as a strip: the app points at the sharpest frame and warns about the soft ones.*

</td>
<td width="50%" valign="top">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-trash-dark.webp">
  <img src="docs/images/keep-trash-light.webp" alt="The Move to Trash summary: how many photos lose both files, their RAW or their JPEG, with thumbnails and Cancel and Move to Trash buttons">
</picture>

*Nothing is deleted until you've seen this. It says exactly what goes, down to the file.*

</td>
</tr>
</table>

Fuji Keep is a preview: it needs macOS 14 or later and a Mac with Apple silicon. To try it, download **Fuji-Keep-….zip** from the [latest release](https://github.com/BSoDium/Fuji-import/releases/latest) (releases before 1.2 call it **Fuji-Cull-….zip**), drag **Fuji Keep** into Applications and open it as described in [Opening a downloaded app](#opening-a-downloaded-app-or-installer). If a release has no Fuji Keep download, it isn't ready yet. The Fuji Import installer doesn't set it up.

It comes with a desktop widget showing how many photos are left to sort: open the app once, right-click the desktop, choose **Edit Widgets** and search "Fuji". *Help ▸ Open Demo Library* gives you made-up photos to practise on, so you can try the keys without risking yours. More in [cull/README.md](cull/README.md).

*Fuji Keep used to be called Fuji Cull. Your marks and settings carry over. If **Fuji Cull.app** is still in Applications, drag it to the Trash once Fuji Keep is in.*

## Install

### What you need

- A Mac with macOS 12 (Monterey) or later.
- A **cloud drive** that shows up in the Finder sidebar: Nextcloud, iCloud Drive, Dropbox, Google Drive or OneDrive, with its app signed in. Fuji Import reads the upload state from there, the same state the Finder's little cloud icons show. Only Nextcloud has been tested so far.
- Apple's free **Command Line Tools**. The installer builds Fuji Import on your Mac with the Python and Swift they contain. If they're missing, the installer asks macOS to offer them: click **Install** and allow about 1 GB of download and 10 minutes or more. Already installed Xcode? Then you have them. To get them ahead of time, open Terminal and run `xcode-select --install`.
- About 10 minutes, and an internet connection for the first install.

### With Homebrew

If you use [Homebrew](https://brew.sh) (it's free, and also needs Apple's Command Line Tools, which Fuji Import needs too), two commands install the apps:

```sh
brew install --cask bsodium/fuji/fuji-import bsodium/fuji/fuji-keep
fuji-import-setup
```

- The first command downloads both apps. Fuji Keep is optional: leave it out if you only want the importer. It needs a Mac with Apple silicon, so on an Intel Mac install only `bsodium/fuji/fuji-import`.
- The second command is the same installer as in the steps below: it asks for your photo folder and sets up the background check. Run it once.
- Fuji Keep's cask removes the "downloaded from the internet" flag from the app, so there's no *Not Opened* message to get past. `fuji-import-setup` runs from Terminal, so macOS doesn't block it either.
- Homebrew asks you to trust a third-party tap. Naming the casks in full, as above, trusts just those two. If you ran `brew tap bsodium/fuji` first and Homebrew refuses to load it, run `brew trust bsodium/fuji`.
- Already installed Fuji Keep by hand? Homebrew stops at "there is already an App". Delete it from Applications first (your marks are kept), or add `--force`.
- **Update:** `brew upgrade` updates Fuji Keep. For Fuji Import, run `fuji-import-setup` again afterwards: it rebuilds the app and keeps your settings and history. A new release can take up to 6 hours to reach the tap.
- **Remove:** run `fuji-import-remove` first (it removes the app and the background check), then `brew uninstall --cask fuji-import fuji-keep`. Homebrew alone doesn't remove what the installer built, and your photos and settings backup are never touched either way.

What the casks run is in the [tap](https://github.com/BSoDium/homebrew-fuji); it's short.

### Steps without Homebrew

1. **Download.** Go to the [latest release](https://github.com/BSoDium/Fuji-import/releases/latest) and click **Fuji-Import-….zip** under *Assets*. Your Mac unzips it into a **Fuji Import** folder in Downloads (if it doesn't, double-click the zip).
2. **Run the installer.** In that folder, double-click **Install Fuji Import**.
   - The first time, macOS says *"Install Fuji Import" Not Opened* and won't run it. That's expected: follow [Opening a downloaded app or installer](#opening-a-downloaded-app-or-installer) just below, then double-click it again.
   - If macOS asks to install the **Command Line Tools**, click **Install** and wait until it's done (free, from Apple, about 1 GB, 10 minutes or more). Then double-click **Install Fuji Import** again.
3. **Choose your photo folder.** Pick the folder in your cloud drive that photos should go into (for example a *Photos* folder in your Nextcloud or iCloud Drive). On a second Mac, or after reinstalling, you aren't asked: your settings come back from your cloud drive.
4. **Allow notifications.** When macOS asks, click **Allow**.
5. **Turn off notification summaries** (only if you use Apple Intelligence). Open **System Settings ▸ Notifications ▸ Summarize Notifications** and turn it off for **Fuji Import**. A summary can shorten "do not format" into something that sounds harmless, so warnings must always be shown word for word. No *Summarize Notifications* there? Then there's nothing to do.
6. **Insert a card.** Click **Allow** when macOS asks whether Fuji Import may read the card and your cloud folder.

You can delete the downloaded folder afterwards. To update later, download the new release and run its installer: your settings and history are kept.

### Opening a downloaded app or installer

**Why macOS blocks it:** Fuji Import and Fuji Keep are free and aren't signed by Apple, because that needs a paid Apple developer account, which this hobby project doesn't have. So macOS can't tell who made them and blocks each one the first time you open it, with a message like:

> **"Install Fuji Import" Not Opened**
> Apple could not verify "Install Fuji Import" is free of malware that may harm your Mac or compromise your privacy.

Click **Done**, not *Move to Trash* (*Move to Bin*). Then use **one** of the two ways below. You only do this once per download, and only for files you downloaded from this page's [Releases](https://github.com/BSoDium/Fuji-import/releases).

#### Way 1: System Settings (no typing)

Works on macOS 15 Sequoia, macOS 26 Tahoe and macOS 27.

1. Open **Apple menu ▸ System Settings ▸ Privacy & Security**.
2. Scroll down to **Security**. You'll see *"Install Fuji Import" was blocked to protect your Mac* (or *"Fuji Keep" was blocked…*). Click **Open Anyway** next to it.
   The button only shows for about an hour after you tried to open the file. If it isn't there, double-click the file again, click **Done**, and come back.
3. macOS asks once more. Click **Open Anyway**, then enter your Mac password (or use Touch ID).

On macOS 12 to 14 it's quicker: **Control-click** (or right-click) the file, choose **Open**, then click **Open**. (macOS 15 and later removed this shortcut.)

#### Way 2: Terminal (one command)

This removes the "downloaded from the internet" mark that macOS puts on these files, and nothing else. It doesn't turn off any protection for other apps.

1. Open **Terminal** (press ⌘ Space, type *Terminal*, press Return).
2. Copy the line for what you're opening, paste it into Terminal and press Return. Nothing is printed when it works.

   For the installer (the **Fuji Import** folder in your Downloads):

   ```sh
   xattr -dr com.apple.quarantine ~/Downloads/"Fuji Import"
   ```

   For Fuji Keep, once it's in Applications:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Fuji Keep.app"
   ```

   Folder somewhere else? Type `xattr -dr com.apple.quarantine ` (with the space at the end), drag the folder or app from the Finder into the Terminal window, and press Return.
3. Double-click the installer or the app as usual. It now opens without the warning.

## Supported cameras

**Tested with a real camera:** Fujifilm X-T4 only (photos, RAW+JPEG, video). That is the camera Fuji Import is made with.

**Expected to work, not yet tried with a real camera:** every other Fujifilm, and cards from other makes, which were only tried as virtual cards laid out the way those cameras write them ([details](docs/how-it-works.md#other-cameras)):

| Make | Fuji Import | Fuji Keep |
|---|---|---|
| Fujifilm (other models) | Photos (RAF, JPEG, HEIF) and video | RAW+JPEG pairs; focus point as on the X-T4 |
| Sony | Photos (ARW, ARQ, JPEG, HEIF) in `DCIM/100MSDCF`, and video: XAVC clips in `PRIVATE/M4ROOT`, older MP4 in `MP_ROOT`, AVCHD clips. A card with only video is found too. Clip metadata files (`.XML`) stay on the card | ARW+JPEG pairs, an ARW alone from its preview. Focus point from Sony's own data, checked on sample files of eight Sony models, landscape photos only for now |
| Canon, Nikon, Panasonic, OM System, Pentax, Leica, Ricoh, GoPro, DJI | Photos and video in `DCIM` | RAW+JPEG pairs; no focus point (F zooms on the sharpest area instead) |

Whatever the camera, a file Fuji Import doesn't recognise is never skipped quietly: the card is then not called safe to format, and the message names the file.

If you try another camera, please [say how it went](https://github.com/BSoDium/Fuji-import/issues/new/choose), even if all was well.

## Remove Fuji Import

Double-click **Uninstall Fuji Import** in the downloaded folder. Your photos, and the settings backup in your cloud drive, stay where they are.

## Questions and problems

- **Something went wrong, or you have a question:** [open an issue](https://github.com/BSoDium/Fuji-import/issues/new/choose). Say what you did, what you expected, and what you saw. Never post photos or files you don't want public.
- **What happens if the card is pulled out, the Mac crashes or the network drops?** See [what happens when things go wrong](docs/how-it-works.md#what-happens-when-things-go-wrong). In short: nothing is ever written to your card, nothing in your folder is overwritten, and a card is only called safe once every file on it was seen uploaded.
- **How it works, settings, other cameras, installing from the source code:** [docs/how-it-works.md](docs/how-it-works.md).
- **Want to help?** See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and trademarks

Fuji Import and Fuji Keep are free software under the [MIT License](LICENSE). They come with no warranty: keep a second copy of photos that matter.

This is an independent hobby project. It is **not made, endorsed or supported by FUJIFILM Corporation** or by Nextcloud GmbH. Fujifilm, X-T4 and Nextcloud are trademarks of their owners and are used here only to say what the software works with. The app icons are original artwork, not Fujifilm's logo.
