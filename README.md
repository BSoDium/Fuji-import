<h1 align="center">Fuji Import</h1>

<p align="center"><b>Put your camera's card in your Mac. Your photos copy themselves to your cloud folder,<br>and you're told when the card is safe to format.</b></p>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-grid-dark.jpg">
  <img src="docs/images/keep-grid-light.jpg" alt="Fuji Keep window: a grid of photos, some marked Pick, To Edit or Delete both, with filters along the top and a Move 479 to Trash button" width="900">
</picture>
</p>

- 📥 **Imports on its own.** Insert an SD card and new photos are copied to your Nextcloud folder, each one checked against the card.
- ✅ **Tells you when it's safe.** One notification per card follows the upload and says "safe to format" only once every photo is on the server.
- 🗂️ **Helps you keep the best.** The companion app, [Fuji Keep](#fuji-keep-preview) (above), shows each JPEG and RAW as one photo: keep both, one, or neither with a single key, then move the rest to the Trash.

<p align="center">
<a href="https://github.com/BSoDium/Fuji-import/releases/latest"><b>⬇&nbsp;Download for Mac</b></a>&nbsp;&nbsp;·&nbsp;&nbsp;free&nbsp;&nbsp;·&nbsp;&nbsp;<a href="#install">How to install</a>
</p>

> [!NOTE]
> **The first time, macOS will refuse to open the download.** That's expected: these free apps aren't signed by Apple. It takes one click in System Settings, or one command in Terminal: see [Opening a downloaded app or installer](#opening-a-downloaded-app-or-installer).

Made for Fujifilm cameras and Nextcloud, and meant to work with any cloud drive on your Mac. Cards from [other camera makes](docs/how-it-works.md#other-cameras) should work too, but haven't been tried with a real camera.

> [!IMPORTANT]
> **Never format a card until Fuji Import says it is safe to format.** Until then, the card may hold the only copy of some photos.
> When you first try Fuji Import, test it with a card whose photos you also have somewhere else.

## What you need

- A Mac with macOS 12 (Monterey) or later.
- A **cloud drive** that shows up in the Finder sidebar: Nextcloud, iCloud Drive, Dropbox, Google Drive or OneDrive, with its app signed in. Fuji Import reads the upload state from there, the same state the Finder's little cloud icons show. Only Nextcloud has been tested so far.
- Apple's free **Command Line Tools**. The installer builds Fuji Import on your Mac with the Python and Swift they contain. If they're missing, the installer asks macOS to offer them: click **Install** and allow about 1 GB of download and 10 minutes or more. Already installed Xcode? Then you have them. To get them ahead of time, open Terminal and run `xcode-select --install`.
- About 10 minutes, and an internet connection for the first install.

## Install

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

## Everyday use

Insert a card. That's it. Each card gets **one notification that updates itself** as it goes:

| You see | Meaning |
|---|---|
| 📥 **Importing from your 32 GB card** | Photos are being copied to your Mac. Keep the card in. |
| ☁️ **Don't format your 32 GB card yet** | Copied, now uploading. When the message starts with *Ejected, you can take it out*, every photo is copied to the Mac and checked, and the upload carries on without the card. **Don't format it.** |
| ✅ **Your 32 GB card is fully uploaded** | The upload finished after you took the card out. Fuji Import can't see the card any more, so format it only if you haven't shot on it since (its last photo in playback should still be the one named). Or put it back in and Fuji Import checks it. |
| ✅ **Your 32 GB card is safe to format** | Every photo on it is on your cloud drive. The card is ejected, so you can put it back in the camera and format it. |
| ✅ **32 GB card safe to format, not ejected** | Safe, but macOS couldn't eject the card (or the Mac was locked). Eject it in the Finder before you take it out. |
| **No photos on your 32 GB card** | Nothing to import (no `DCIM` folder, or an empty one). If you took photos, check which card the camera saved them to. Shown once each time the card goes in, with an **Eject Card** button. |
| ⚠️ **Don't format your 32 GB card** | Something went wrong. An alert stays up until you close it, so it can't be missed; the notification only updates quietly, so you don't get it twice. |
| ⚠️ **Check before formatting your 32 GB card** | Some files on the card may not be on your cloud drive (for example a video type Fuji Import doesn't copy, or a photo you deleted before it finished uploading). The message lists them. |

The same words appear in a **progress window** that opens when a card starts copying, in front of other windows but without taking the keyboard from what you are typing in: the two steps, copying and uploading, with how many files are done. It closes by itself a few seconds after everything is uploaded. Close it before that (⌘W or Esc), or leave it behind other windows: nothing changes about the import, the live activity or the notifications. It shows "safe to format" only when the notification does. On macOS 27.3 or later the progress also shows as a **live activity** in the menu bar, for as long as the window was opened for it (see below).

Headlines are short and lead with the verdict, because a banner shows its title on one line.

Only "safe to format" and problems make a sound. If you close the lid or lose the connection, Fuji Import carries on where it left off.

Once photos are copied, the notification has a **Review Photos** button, which opens [Fuji Keep](#fuji-keep-preview) on them (when it is installed) so you can sort them while they upload. A card left in because you eject cards yourself gets an **Eject Card** button. When the button ejects the card, its notification quietly updates to say so (still "Don't format" until it is safe to format), without a second banner; only a card that couldn't be ejected is told about again. Ejecting a card never makes it safe to format: wait for "safe to format".

**To check where things stand,** open **Fuji Import** from Spotlight or `Applications` in your home folder. It imports any card that's in, and tells you whether uploads are finished.

**To change when cards are ejected** (as soon as they are copied, only once safe to format, or never), **or what happens once photos are copied** (a Review Photos button, Fuji Keep opening by itself, or nothing), open **Fuji Import**: its window has both choices.

### Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and cards look alike. So the "safe to format" message ends with the card's **last photo**: its number and time, as the camera shows them in playback (for example *Last photo: 101-1122, 4 Dec 18:08*).

**Before formatting,** play back the last photo of that slot on the camera. It must match the message.

On the X-T4: playback shows the slot and the photo number (`101-1122`) at the top right. Press and hold the playback button to switch slots. FORMAT (set-up menu ▸ USER SETTING) then asks for the slot: pick the one you just checked.

If you take new photos on a card, it is no longer safe to format until those are imported and uploaded too.

## Fuji Keep (preview)

Fuji Keep is a separate app for going through the photos Fuji Import brought in. It shows each JPEG and RAW pair as one photo, and lets you keep both, only the JPEG, only the RAW, or neither, with one key each. Marked photos only go to the Trash when you say so, after a summary, and ⌘Z puts them back.

It never deletes a photo that hasn't finished uploading, so it can't undo a "safe to format".

*Fuji Keep used to be called Fuji Cull. Your marks and settings carry over. If you still have **Fuji Cull.app** in Applications, drag it to the Trash once Fuji Keep is in.*

*The grid at the top of this page: each tile shows whether its JPEG and RAW will be kept, bursts fold into stacks (the small number on a tile), and the bar at the top right shows how many new photos you've sorted.*

<table>
<tr>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-full-screen-dark.jpg">
  <img src="docs/images/keep-full-screen-light.jpg" alt="A single photo shown large, with its file name and RAW label below">
</picture>

*Space shows one photo large. Z zooms to 100% to check focus, Tab switches between the JPEG and the RAW.*

</td>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-trash-dark.jpg">
  <img src="docs/images/keep-trash-light.jpg" alt="The Move to Trash summary: how many photos lose both files, their RAW or their JPEG, with thumbnails and Cancel and Move to Trash buttons">
</picture>

*Nothing is deleted until you say so. Move to Trash first shows exactly what will go, and ⌘Z puts it back.*

</td>
</tr>
</table>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/keep-welcome-dark.jpg">
  <img src="docs/images/keep-welcome-light.jpg" alt="The welcome sheet explaining the keys: look through photos, decide on each one, set aside the ones to edit, clean up when done" width="720">
</picture>

*The first time you open it, Fuji Keep explains its handful of keys.*

<sub>Screenshots of the demo library, with free sample photos from Pexels ([credits](docs/images/CREDITS.md)). Your own photos never leave your Mac or Nextcloud.</sub>

Fuji Keep is still a preview: it needs macOS 14 or later and a Mac with Apple silicon (M1 or later). To try it, download **Fuji-Keep-….zip** from the [latest release](https://github.com/BSoDium/Fuji-import/releases/latest) (releases before 1.2 call it **Fuji-Cull-….zip**, and the app inside is named Fuji Cull), drag **Fuji Keep** into Applications, and open it as described in [Opening a downloaded app](#opening-a-downloaded-app-or-installer) (System Settings, or the Fuji Keep line for Terminal). If a release has no Fuji Keep download, it isn't ready yet.

**Desktop widget.** Fuji Keep comes with a widget showing how many photos are left to sort. Open the app once, then right-click the desktop, choose **Edit Widgets** and search "Fuji". The numbers update while Fuji Keep is open.

Fuji Keep isn't set up by the Fuji Import installer. More about it, and its keyboard keys, in [cull/README.md](cull/README.md).

**Try it on a copy first.** *Help ▸ Open Demo Library* opens a library of made-up photos to practise on, without touching yours.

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
