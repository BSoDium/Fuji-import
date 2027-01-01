# Fuji Keep (prototype)

A small Mac app to go through the photo folder Fuji Import fills, decide what to keep, and move the rest to the Trash. It shows each JPEG+RAF pair as one photo (a RAF alone is drawn from its embedded preview, but only when it is already on the Mac, never downloaded for a tile) and lets you keep both halves, only the JPEG, only the RAW, or neither.

Status: **prototype, not installed by `install.sh`.** Built and tested on generated photos only, never on a real library. Core tests pass on macOS 27.2 (Swift 6.4); the window has been checked from screenshots the app draws of itself, not yet used by hand on real photos. Before the first real cull, try ⌘⌫ once on a throwaway copy inside the Nextcloud folder (see *Not tested* below).

## Try it

```bash
cd cull
./build.sh test                          # core tests, in temporary folders
./build.sh fixtures /tmp/cull-try        # made-up JPEG+RAF pairs, never your photos
./build.sh                               # builds cull/build/Fuji Keep.app
"build/Fuji Keep.app/Contents/MacOS/Fuji Keep" /tmp/cull-try   # opens that folder without remembering it
```

**Demo library.** Help ▸ Open Demo Library (or `open -a "Fuji Keep" --args --demo`) makes 1,500 generated X-T4-style photos over five days, with bursts, a few JPEG-only and RAW-only photos and Affinity files, in Fuji Keep's own folder (`~/Library/Application Support/FujiCull/Demo`), and opens them. The demo has its own marks file, and its Trash is a folder next to the photos (moves are a little slow on purpose, so the progress shows). Help ▸ Demo switches the pretend Nextcloud state (all uploaded, uploading with progress, upload errors, not in a cloud folder), makes the next move ask for folder access, makes macOS refuse moves, shows the permission dialog, and marks or clears photos at random. Nothing outside the demo folder is read, marked or moved. Help ▸ Leave Demo Library goes back to your folder.

Opened normally (Finder, `open`), it starts on the folder Fuji Import imports into (from its `config.json`), or the last folder you chose. Requires macOS 14 and the Command Line Tools.

To check the window without anyone at the Mac, let the app draw itself: `FUJI_CULL_SNAPSHOT=/tmp/shot FUJI_CULL_SNAPSHOT_QUIT=1 "build/Fuji Keep.app/Contents/MacOS/Fuji Keep" /tmp/cull-try` writes `/tmp/shot-counts-in-<footer|segments|sidebar>-<toolbar mode>.png` (each place for the filter counts, and the toolbar display modes) and describes the toolbar in `/tmp/shot.txt`. An app can always draw its own window, so this needs no Screen Recording or accessibility permission. A snapshot run only opens the folder given on the command line, never the last one or the import folder. With `FUJI_CULL_HOME=/tmp/cull-home` (so the real marks are never touched) and `FUJI_CULL_SNAPSHOT_TRASH=1` it also marks a few photos if none are marked and draws the ⌘⌫ dialog (`/tmp/shot-trash-dialog.png`); it quits with the dialog open, so nothing is moved. `FUJI_CULL_SNAPSHOT_TRASH=checking|moving|denied` draws that step of the dialog instead. The demo library shows real sample photos when a folder of JPEGs is given (`FUJI_CULL_DEMO_PHOTOS=/path`, or `~/Library/Application Support/FujiCull/DemoPhotos`), e.g. free ones from pexels.com; they stay on the Mac and are never added to the repo. Without photos it draws simple generated scenes. `FUJI_CULL_DEMO=1` snapshots the demo library (give it `FUJI_CULL_SNAPSHOT_DELAY=20` the first time, while it is made). With the demo, `FUJI_CULL_SNAPSHOT_NEW=sections|divider` draws the grid split into new and sorted photos in that style, and `FUJI_CULL_SNAPSHOT_LOUPE=burst` the loupe on a burst with its strip. `FUJI_CULL_SNAPSHOT_KEYS=1` draws the Keyboard Shortcuts sheet.

Benches (with `FUJI_CULL_SNAPSHOT`, and `FUJI_CULL_HOME` or the demo): `FUJI_CULL_BENCH_MARKS=0.4` marks that share of the photos first; `FUJI_CULL_SCROLL_BENCH=8` flings the grid up and down and reports late frames; `FUJI_CULL_MARK_BENCH=40` presses mark keys that many times and reports how long each took to reach the screen. The grid's chips are flat (dark base, status colour), not Liquid Glass, which Apple keeps for floating controls. `defaults write local.fuji-cull gridChips glass` (or `baked`) brings back the old looks to compare; `defaults delete local.fuji-cull gridChips` returns to the default.

## New and sorted photos

Photos that came in since you last sorted are **new**. By default they come first under a New heading, and the photos sorted earlier are folded under them (View ▸ New Photos ▸ New Photos Line keeps time order and draws a wavy New line where they start instead). A new photo counts as sorted once you **decide** on it: a mark (Keep Both, Delete both, Keep JPEG only, Keep RAW only) or To Edit. Moving past it with the arrows is not a decision, so it stays new (and in Unmarked) however often you looked at it; the bar over the grid and the loupe count decisions. When the marked photos are moved to the Trash, everything decided on joins the sorted photos; photos you only looked at stay new. Photo ▸ Mark All as Sorted ends a pass by hand, Mark All as New starts over. The first time a folder is opened, photos taken up to its last move to the Trash, or up to its newest marked photo, count as sorted. Kept in `sorted.json` next to the marks.

## Keys

| Key | Does |
|---|---|
| ← → ↑ ↓ | Move (↑ ↓ move a row in the grid) |
| Space or Return | Grid ↔ large view |
| Z or click | Large view: fit ↔ 100% (one photo pixel per screen pixel). Drag or scroll to pan, pinch to zoom. The spot is kept when you move to the next photo, to compare a burst |
| F / G | Large view: 100% at the camera's focus point (Fujifilm, Sony), or at the sharpest area if the photo has none recorded (other makes, converted JPEGs), saying so / hide or show the focus point frame |
| Tab | Large view: the RAW, developed by macOS (downloads the RAF; neutral colours, no film simulation) ↔ the JPEG |
| K or . | Keep Both by default (Settings ▸ K keeps: JPEG and RAW, JPEG only or RAW only; a photo with one file is just kept): decided, keep it. Moves nothing; it tells "I want this" apart from "not decided yet" (Unmarked) and lists the photo under Kept (every keep variant is listed there). P, its old name, still works; "." is Photos' Favorite |
| ⇧J / ⇧R | Like ⇧K, but the kept frame is Keep JPEG only / Keep RAW only (a frame with one file can't take it) |
| ⇧K | On a frame of a burst: keep it and mark every other frame of the burst Delete both (frames you kept, kept as one file, or put on To Edit stay). One ⌘Z takes it back |
| X or ⌫ | Delete both JPEG and RAW (a mark only, as in Photos; ⌘⌫ is what moves it) |
| J | Keep the JPEG only (removes the RAF) |
| R | Keep the RAW only (removes the JPEG) |
| U or 0 | Clear the mark (pressing the same key again also clears it) |
| A | Open in Affinity (the RAF, or the JPEG if there's no RAF) |
| E | To Edit: a flag on a kept photo. On a photo with no mark it keeps it (Keep Both) too, and one ⌘Z takes both back. Delete both takes it off, and so does clearing the mark |
| ⌘⌫ | Move everything marked to the Trash, after a summary that lists the files |
| ⌘Z | Undo the last mark, or put back the files of the last ⌘⌫ (until you quit: undo isn't kept between launches) |
| ⌘] / ⌘[ | Turn the photo (or every selected photo) a quarter turn right / left, for cameras that write no orientation (the Kodak Charmera). Written into the JPEG's EXIF Orientation tag: the picture isn't re-encoded, the RAW isn't touched, ⌘Z puts the tag back. Only for files fully uploaded and on this Mac (Fuji Keep makes the new file next to the old, checks it, swaps it in, and keeps the date) |
| ⌘S | Save the details edited in the panel (see *Editing details*) |
| I or ⌘I | Details panel: exposure, lens, focal length, ISO, date, focus point, and each file's size and Nextcloud state |
| Home / End | First / last photo |
| ⌘= ⌘− ⌘0 | Large view: zoom in (100%) / out / to fit |
| ⌘R / ⇧⌘R | Reload the folder / Show in Finder |

## Editing details

The details panel (I) shows a photo's properties as plain text. **Edit Properties**, under them, turns them into fields without moving them: click one, type, Return (Esc takes back what you typed). Make, Model and Lens are always listed, for cameras that record none (the Kodak Charmera): an empty one can be filled in without that, from a menu of the names used before if you like. While editing, **Add Property** (+) opens a searchable list of the others: aperture, shutter, ISO, exposure compensation, focal length (and its 35 mm equivalent), date taken, coordinates, altitude, artist, copyright, description. The − beside a label deletes that property: a row you just added goes at once, a recorded one stays struck through, with an arrow to keep it, until you save. ⌘Z takes back each of these steps before they are saved. With several photos selected, an edit goes on all of them; "Multiple values" stay as they are unless replaced or deleted.

A photo with coordinates has a small map under them, drawn by Apple Maps; clicking it opens Maps. For that, macOS asks Apple for the map of that place, so it needs a connection; without one there is no map.

Nothing is written until **Save** (⌘S), because every write makes the cloud drive upload the photo again: all changes go in one write, and one ⌘Z takes them back. Unsaved changes are kept while you look at other photos, and quitting asks before dropping them. Only the JPEG is written, under the same rules as a turn: only the changed tags are rewritten, and the picture, the maker's note and everything else are checked to be the same bytes as before the new file replaces the old, and the file's date is kept (so a changed *Taken* doesn't move the photo in the grid). RAW files are read-only.

## Marks and the panel

The details panel (I) also lists the marks, A, ⇧⌘R and E as buttons with their keys, so each key is explained next to the photo it acts on. Holding an arrow key keeps moving.

Marking moves to the next photo. The scope bar under the toolbar filters All, Unmarked, Kept, To Remove and To Edit (⌘1 to ⌘5), each with its count; Sort and View in the toolbar set how the grid is ordered and grouped, the status bar at the bottom says what the grid shows and what the last action did, and the line under the title gives the cloud drive state. Help ▸ Keyboard Shortcuts (⌘/) lists every key. Opening the details panel doesn't move the photos (they scroll sideways, as in the Finder); ⌥⌘K lays them out again for the window as it is. Nothing leaves the folder until ⌘⌫, and marks are kept between launches (`~/Library/Application Support/FujiCull/marks.json`), so a cull can be spread over several sittings.

**A mark belongs to the exact files it was set on.** Each saved mark records its photo's file names, sizes and modification times (to the second). If any of that changes before the mark is used (a RAF that arrives after the JPEG was marked, a half replaced by another file, or a new shot that takes the name of one deleted elsewhere), the mark is cleared and the status line says which photos lost it. A marks file the app can't read, including one from before this change, is set aside as `marks-unreadable-<time>.json` rather than written over.

## Design

**A photo** is the camera's JPEG (or HEIF) and RAW with the same name, in one folder (the import folder is flat). Names match regardless of case. Any other file with that name, such as `DSCF1234.afphoto` or an edited TIFF, is shown with a paperclip and is **never moved**, whatever the mark. Videos and other files are not shown and never touched.

**Previews come from the JPEG only.** Listing the folder reads names, sizes and dates, never contents (a test makes the RAF unreadable to prove it). With Nextcloud's "online only" files, opening a JPEG downloads it (about 10 MB on the X-T4); a RAF (25–50 MB) is downloaded only when you open it in Affinity. A RAW-only photo has a placeholder instead of a preview.

**Keeping one half** (J, R) is offered only for a pair. Delete both (X) works on a lone half too.

**Moving to the Trash.** ⌘⌫ shows how many photos lose both halves, how many lose their RAF, and how many their JPEG, and lists the files (the first dozen photos, then "and N more"). On confirming, the folder is listed again and only what was in the dialog, unchanged, is moved, with the macOS Trash (`FileManager.trashItem`). If the folder can't be read at that moment, nothing moves. If a file fails to move, its photo keeps its mark and the rest goes ahead.

**Dragging photos out.** Drag a photo (or the whole selection, when you start on a selected one) from the grid into the Finder, Mail, Affinity or any app that takes files. A pair gives its JPEG, or its RAW if you hold ⌥ as you start; a closed stack gives all its frames (open it to take one). The drag only copies: nothing is moved or deleted. Drag in the gaps between photos to draw a selection rectangle, and click there to deselect everything.

**Putting back.** ⌘Z puts the last batch back where it was; it never overwrites a file that has taken the name since, and says which files it couldn't restore. ⌘Z only lasts until you quit. After that, don't count on the Finder's Put Back: it is unreliable for files trashed in a batch by an app. Instead drag the files back from the Trash, or restore them from Nextcloud's own trash bin on the web. Every moved file is also appended to `~/Library/Application Support/FujiCull/trash-log.jsonl` (time, original path, place in the Trash), so a batch can always be found again.

**Never at odds with "safe to format".** The importer only calls a card safe once every photo on it was seen uploaded. A file deleted before that makes it say "Check before formatting", and the card copy may then be the only one. So Fuji Keep reads the importer's `pending.json` just before moving anything, and leaves whole any photo with a file still waiting for its upload (shown with a cloud icon). Files are matched by name, so a different path to the same folder can only block more, never less. If `pending.json` exists but can't be read, nothing is moved. It also asks the File Provider for each file's state at that moment and leaves whole any photo with a file that Nextcloud doesn't have yet (uploading or waiting) or whose upload failed, whether or not the importer knows about it (a file copied in by hand, say). Files outside any cloud folder can be moved. Once a photo has uploaded, deleting it is fine: the importer remembers every imported file and never copies it again from the card, and putting it back from the Trash just uploads it again.

Fuji Keep never writes to the photo folder except by moving files to and from the Trash: no sidecars, tags or ratings, so nothing new is uploaded.

**Nextcloud state.** The window's title is the folder; the line under it sums up the files' upload state as the File Provider reports it (the same as Finder's cloud icons): all uploaded, uploading N, or upload errors. It refreshes every 15 seconds and when you come back to the app. A tile shows a cloud arrow while a file uploads and a red cloud on an upload error. Only metadata is read: nothing is downloaded.

**Sharpness hint.** Photos taken within 2 seconds of each other form a burst. Each JPEG is measured (fine detail, at 1600 pixels) and, within a burst, the sharpest frame gets a green "Sharpest" and frames with under 55% of its detail an orange "Soft?". The large view shows the percentage. Scores only compare frames of one burst; a single photo gets no hint.

## Icon

The drawing is `icon/fuji-cull-icon.af` (Affinity). After editing it, export it as `icon/fuji-cull-icon.svg` with "SVG (for export)", keeping the layer names, then run `swift make_icon.swift --layers AppIcon.icon/Assets`. Dark colours are set in `AppIcon.icon/icon.json`. The drawing stays full bleed: the script trims the mountain to stop short of the tile's edge with rounded corners (`margin`, `corner`, `fillet` in `make_icon.swift`).

## Not tested, or guesses

- **Trash inside Nextcloud's folder.** How Nextcloud's File Provider handles `trashItem` (Mac Trash, then server delete and server trash bin) and Put Back (upload again) is assumed, not tried. If the provider deletes for good, Undo says the files couldn't be restored; it doesn't pretend.
- **Affinity.** Found as an app that opens the file and has "Affinity" in its name. On Elliot's Mac that is Affinity 3.3.3 (`com.canva.affinity`), which lists `raf` among the files it opens and which macOS offers for a RAF. Opening a real RAF in it hasn't been tried.
- **Name-clash pairs.** When the importer renamed a file because the camera counter reset, the JPEG and RAF get a suffix from their own file times. Normally the same second, so they still pair; if they differ by a second they show as two lone halves.
- **Large folders.** Previews are loaded lazily and cached, at most 600 thumbnails and 512 MB of decoded pixels; the large view keeps at most 6 full-size images and 600 MB. Not measured on thousands of photos.
- **Focus point.** Read only for makes whose data has been checked, and nothing is drawn for any other (F then zooms on the sharpest area). Fujifilm: from the AF area macOS exposes ({ExifAux} AFInfo), the JPEG's first, then its Fujifilm maker note, then the RAF's, but only if the RAF is already on this Mac (an online-only RAF is never read for it). Sony: macOS doesn't decode Sony's maker note, so Fuji Cull reads its FocusLocation (tag 0x2027) and FocusFrameSize (0x2037) itself from the first bytes of the JPEG or ARW (same rule for an online-only ARW). Checked on CC0 ARW samples of eight models from raw.pixls.us (ILCE-6400A, ILCE-7M5, ILCE-1M2, ILME-FX2, ZV-E10M2, ZV-1M2, DSC-RX100M7A, DSC-RX1RM3): the point lands on the subject. Not shown for a Sony photo in manual focus, at the exact centre with no focus frame (what the camera writes when it doesn't know), or taken in portrait: the samples were all landscape, so the rotation is untested. Verified on free X-T4 sample RAFs, where the frame lands on the subject; the layout of AFInfo (corner + size) is worked out from that, not documented. Checked on three of Elliot's own X-T4 JPEGs (read only): they keep it.
- **Sharpness thresholds** (burst gap 2 s, "soft" under 55%) are first guesses, to tune on real bursts.
- **Kept** marks stay in the app. They're not written as Finder tags or XMP, which would change the files on Nextcloud.
