<h1 align="center">Fuji Import</h1>

<p align="center"><b>Put your camera's card in your Mac. Your photos copy themselves to your cloud folder,<br>and you're told when the card is safe to format.</b></p>

<p align="center">
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/cull-grid-dark.jpg">
  <img src="docs/images/cull-grid-light.jpg" alt="Fuji Cull window: a grid of photos, some marked Keep JPEG only, Keep RAW only or Delete both, with filters along the top and a Move 482 to Trash button" width="900">
</picture>
</p>

- 📥 **Imports on its own.** Insert an SD card and new photos are copied to your Nextcloud folder, each one checked against the card.
- ✅ **Tells you when it's safe.** One notification per card follows the upload and says "safe to format" only once every photo is on the server.
- 🗂️ **Helps you keep the best.** The companion app, [Fuji Cull](#fuji-cull-preview) (above), shows each JPEG and RAW as one photo: keep both, one, or neither with a single key, then move the rest to the Trash.

<p align="center">
<a href="https://github.com/BSoDium/Fuji-import/releases/latest"><b>⬇&nbsp;Download for Mac</b></a>&nbsp;&nbsp;·&nbsp;&nbsp;free&nbsp;&nbsp;·&nbsp;&nbsp;<a href="#install">How to install</a>
</p>

Made for Fujifilm cameras and Nextcloud. Cards from [other camera makes](docs/how-it-works.md#other-cameras) should work too, but haven't been tried with a real camera.

> [!IMPORTANT]
> **Never format a card until Fuji Import says it is safe to format.** Until then, the card may hold the only copy of some photos.
> When you first try Fuji Import, test it with a card whose photos you also have somewhere else.

## What you need

- A Mac with macOS 12 (Monterey) or later.
- The **Nextcloud** desktop app, signed in, with your Nextcloud showing under **Locations** in the Finder sidebar. Fuji Import reads the upload state from there, the same state the Finder's little cloud icons show.
- About 10 minutes, and an internet connection for the first install.

Other cloud apps that show up under Locations in the Finder (iCloud Drive, Google Drive, Dropbox, OneDrive) may work the same way, but only Nextcloud has been tested.

## Install

1. **Download.** Go to the [latest release](https://github.com/BSoDium/Fuji-import/releases/latest) and click **Fuji-Import-….zip** under *Assets*. Your Mac unzips it into a **Fuji Import** folder in Downloads (if it doesn't, double-click the zip).
2. **Run the installer.** In that folder, double-click **Install Fuji Import**.
   - The first time, macOS says it can't check the file and won't open it. That's expected: see [Opening a downloaded app or installer](#opening-a-downloaded-app-or-installer) just below, then double-click it again.
   - If macOS asks to install the **Command Line Tools**, click **Install** and wait until it's done (it's free, from Apple, and can take 10 minutes or more). Then double-click **Install Fuji Import** again.
3. **Choose your photo folder.** Pick the folder inside your Nextcloud that photos should go into. On a second Mac, or after reinstalling, you aren't asked: your settings come back from your Nextcloud.
4. **Allow notifications.** When macOS asks, click **Allow**. Then open **System Settings ▸ Notifications ▸ Fuji Import** and turn off **Summarise notifications**, so warnings are always shown word for word.
5. **Insert a card.** Click **Allow** when macOS asks whether Fuji Import may read the card and your Nextcloud folder.

You can delete the downloaded folder afterwards. To update later, download the new release and run its installer: your settings and history are kept.

### Opening a downloaded app or installer

Fuji Import and Fuji Cull are free and not registered with Apple (that costs a yearly fee), so macOS doesn't know who made them and blocks them the first time. To open one anyway:

1. Double-click it. macOS says it *cannot be opened* or *could not verify* it. Click **Done** (or **OK**), not Move to Bin.
2. Open **System Settings ▸ Privacy & Security** and scroll down to **Security**. You'll see a line about the app or installer you just tried, with an **Open Anyway** button. Click it, and enter your Mac password if asked.
3. Double-click it again and click **Open**.

You only do this once per download. Only do it for files you downloaded from this page.

## Everyday use

Insert a card. That's it. Each card gets **one notification that updates itself** as it goes:

| You see | Meaning |
|---|---|
| 📥 **Importing from your 32 GB card** | Photos are being copied to your Mac. Keep the card in. |
| ☁️ **You can take out your 32 GB card, but don't format it yet** | Every photo is copied to the Mac and checked, and the card has been ejected. The upload to Nextcloud carries on without it. **Do not format.** |
| ✅ **Everything from your 32 GB card is on Nextcloud** | The upload finished after you took the card out. Fuji Import can't see the card any more, so format it only if you haven't taken photos on it since (its last photo in playback should still be the one named). Or put it back in and let Fuji Import check and say "safe to format". |
| ✅ **Your 32 GB card is safe to format** | Every photo on it is on Nextcloud. The card has been ejected, so you can put it back in the camera and format it. |
| ✅ **…safe to format, still mounted** | Safe, but macOS couldn't eject the card (or the Mac was locked). Eject it in the Finder, or wait: Fuji Import tries again every 5 minutes. |
| **No photos on your 32 GB card** | The card holds nothing to import (no `DCIM` folder, or an empty one). Nothing was copied. If you took photos, check in the camera which card it saved them to. Told once each time the card goes in. |
| ⚠️ **Please do not format your 32 GB card** | Something went wrong. The message says what. This also opens an alert so it can't be missed. |
| ⚠️ **Please check before formatting** | Some files on the card may not be on Nextcloud (for example a video type Fuji Import doesn't copy, or a photo you deleted before it finished uploading). The message lists them. |

Only "safe to format" and problems make a sound. If you close the lid or lose the connection, Fuji Import carries on where it left off.

Once photos are copied, the notification has a **Review Photos** button, which opens [Fuji Cull](#fuji-cull-preview) on them (when it is installed) so you can sort them while they upload. A card left in because you eject cards yourself gets an **Eject Card** button. Ejecting a card never makes it safe to format: wait for "safe to format".

**To check where things stand,** open **Fuji Import** from Spotlight or `Applications` in your home folder. It imports any card that's in, and tells you whether uploads are finished.

**To change when cards are ejected** (as soon as they are copied, only once safe to format, or never), **or what happens once photos are copied** (a Review Photos button, Fuji Cull opening by itself, or nothing), open **Fuji Import**: its window has both choices.

### Formatting the right card

The camera's format menu only says Slot 1 or Slot 2, and cards look alike. So the "safe to format" message ends with the card's **last photo**: its number and time, as the camera shows them in playback (for example *Last photo: 101-1122, 4 Dec 18:08*).

**Before formatting,** play back the last photo of that slot on the camera. It must match the message.

On the X-T4: playback shows the slot and the photo number (`101-1122`) at the top right. Press and hold the playback button to switch slots. FORMAT (set-up menu ▸ USER SETTING) then asks for the slot: pick the one you just checked.

If you take new photos on a card, it is no longer safe to format until those are imported and uploaded too.

## Fuji Cull (preview)

Fuji Cull is a separate app for going through the photos Fuji Import brought in. It shows each JPEG and RAW pair as one photo, and lets you keep both, only the JPEG, only the RAW, or neither, with one key each. Marked photos only go to the Trash when you say so, after a summary, and ⌘Z puts them back.

It never deletes a photo that hasn't finished uploading, so it can't undo a "safe to format".

*The grid at the top of this page: each tile shows whether its JPEG and RAW will be kept, bursts fold into stacks (the small number on a tile), and the bar at the top right shows how many new photos you've sorted.*

<table>
<tr>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/cull-full-screen-dark.jpg">
  <img src="docs/images/cull-full-screen-light.jpg" alt="A single photo shown large, with its file name and RAW label below">
</picture>

*Space shows one photo large. Z zooms to 100% to check focus, Tab switches between the JPEG and the RAW.*

</td>
<td width="50%">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/cull-trash-dark.jpg">
  <img src="docs/images/cull-trash-light.jpg" alt="The Move to Trash summary: how many photos lose both files, their RAW or their JPEG, with thumbnails and Cancel and Move to Trash buttons">
</picture>

*Nothing is deleted until you say so. Move to Trash first shows exactly what will go, and ⌘Z puts it back.*

</td>
</tr>
</table>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/cull-welcome-dark.jpg">
  <img src="docs/images/cull-welcome-light.jpg" alt="The welcome sheet explaining the keys: look through photos, decide on each one, set aside the ones to edit, clean up when done" width="720">
</picture>

*The first time you open it, Fuji Cull explains its handful of keys.*

<sub>Screenshots of the demo library, with free sample photos from Pexels ([credits](docs/images/CREDITS.md)). Your own photos never leave your Mac or Nextcloud.</sub>

Fuji Cull is still a preview: it needs macOS 14 or later and a Mac with Apple silicon (M1 or later). To try it, download **Fuji-Cull-….zip** from the [latest release](https://github.com/BSoDium/Fuji-import/releases/latest), drag **Fuji Cull** into Applications, and open it as described in [Opening a downloaded app](#opening-a-downloaded-app-or-installer). If a release has no Fuji Cull download, it isn't ready yet.

Fuji Cull isn't set up by the Fuji Import installer. More about it, and its keyboard keys, in [cull/README.md](cull/README.md).

**Try it on a copy first.** *Help ▸ Open Demo Library* opens a library of made-up photos to practise on, without touching yours.

## Remove Fuji Import

Double-click **Uninstall Fuji Import** in the downloaded folder. Your photos, and the settings backup in your Nextcloud, stay where they are.

## Questions and problems

- **Something went wrong, or you have a question:** [open an issue](https://github.com/BSoDium/Fuji-import/issues/new/choose). Say what you did, what you expected, and what you saw. Never post photos or files you don't want public.
- **What happens if the card is pulled out, the Mac crashes or the network drops?** See [what happens when things go wrong](docs/how-it-works.md#what-happens-when-things-go-wrong). In short: nothing is ever written to your card, nothing in your folder is overwritten, and a card is only called safe once every file on it was seen uploaded.
- **How it works, settings, other cameras, installing from the source code:** [docs/how-it-works.md](docs/how-it-works.md).
- **Want to help?** See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and trademarks

Fuji Import and Fuji Cull are free software under the [MIT License](LICENSE). They come with no warranty: keep a second copy of photos that matter.

This is an independent hobby project. It is **not made, endorsed or supported by FUJIFILM Corporation** or by Nextcloud GmbH. Fujifilm, X-T4 and Nextcloud are trademarks of their owners and are used here only to say what the software works with. The app icons are original artwork, not Fujifilm's logo.
