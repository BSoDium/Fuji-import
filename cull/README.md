# Fuji Cull (prototype)

A small Mac app to go through the photo folder Fuji Import fills, decide what to keep, and move the rest to the Trash. It shows each JPEG+RAF pair as one photo and lets you keep both halves, only the JPEG, only the RAW, or neither.

Status: **prototype, not installed by `install.sh`.** Built and tested on generated photos only, never on a real library. Core tests pass on macOS 27.2 (Swift 6.4); the window itself hasn't been looked at yet.

## Try it

```bash
cd cull
./build.sh test                          # core tests, in temporary folders
./build.sh fixtures /tmp/cull-try        # made-up JPEG+RAF pairs, never your photos
./build.sh                               # builds cull/build/Fuji Cull.app
"build/Fuji Cull.app/Contents/MacOS/Fuji Cull" /tmp/cull-try   # opens that folder without remembering it
```

Opened normally (Finder, `open`), it starts on the folder Fuji Import imports into (from its `config.json`), or the last folder you chose. Requires macOS 14 and the Command Line Tools.

To check the window without anyone at the Mac, let the app draw itself: `FUJI_CULL_SNAPSHOT=/tmp/shot FUJI_CULL_SNAPSHOT_QUIT=1 "build/Fuji Cull.app/Contents/MacOS/Fuji Cull" /tmp/cull-try` writes `/tmp/shot-counts-in-<footer|segments|sidebar>-<toolbar mode>.png` (each place for the filter counts, and the toolbar display modes) and describes the toolbar in `/tmp/shot.txt`. An app can always draw its own window, so this needs no Screen Recording or accessibility permission.

## Keys

| Key | Does |
|---|---|
| ← → ↑ ↓ | Move (↑ ↓ move a row in the grid) |
| Space or Return | Grid ↔ large view |
| Z or click | Large view: fit ↔ 100% (one photo pixel per screen pixel). Drag or scroll to pan, pinch to zoom. The spot is kept when you move to the next photo, to compare a burst |
| F / G | Large view: 100% at the camera's focus point, or at the sharpest area if the photo has none recorded (other makes, converted JPEGs), saying so / hide or show the focus point frame |
| Tab | Large view: the RAW, developed by macOS (downloads the RAF; neutral colours, no film simulation) ↔ the JPEG |
| P | Pick (moves nothing; a filter for later) |
| X | Delete both JPEG and RAW |
| J | Keep the JPEG only (removes the RAF) |
| R | Keep the RAW only (removes the JPEG) |
| U | Clear the mark (pressing the same key again also clears it) |
| A | Open in Affinity (the RAF, or the JPEG if there's no RAF) |
| ⌘⌫ | Move everything marked to the Trash, after a summary |
| ⌘Z | Undo the last mark, or put back the files of the last ⌘⌫ |
| I or ⌘I | Details panel: exposure, lens, focal length, ISO, date, focus point, and each file's size and Nextcloud state |
| ⌘R / ⇧⌘R | Reload the folder / Show in Finder |

Marking moves to the next photo. The toolbar filters All Photos, Unmarked, Picks and To Remove (⌘1 to ⌘4), each showing its count as a badge; the line under the title says how many photos are shown and the Nextcloud state. Opening the details panel doesn't move the photos (they scroll sideways, as in the Finder); ⌥⌘K lays them out again for the window as it is. Nothing leaves the folder until ⌘⌫, and marks are kept between launches (`~/Library/Application Support/FujiCull/marks.json`), so a cull can be spread over several sittings. The filter at the top shows All, Unmarked, Picks or To remove.

## Design

**A photo** is the camera's JPEG (or HEIF) and RAW with the same name, in one folder (the import folder is flat). Names match regardless of case. Any other file with that name, such as `DSCF1234.afphoto` or an edited TIFF, is shown with a paperclip and is **never moved**, whatever the mark. Videos and other files are not shown and never touched.

**Previews come from the JPEG only.** Listing the folder reads names, sizes and dates, never contents (a test makes the RAF unreadable to prove it). With Nextcloud's "online only" files, opening a JPEG downloads it (about 10 MB on the X-T4); a RAF (25–50 MB) is downloaded only when you open it in Affinity. A RAW-only photo has a placeholder instead of a preview.

**Keeping one half** (J, R) is offered only for a pair. Delete both (X) works on a lone half too.

**Moving to the Trash.** ⌘⌫ shows how many photos lose both halves, how many lose their RAF, and how many their JPEG, then uses the macOS Trash (`FileManager.trashItem`). ⌘Z puts the files back where they were; it never overwrites a file that has taken the name since, and says which files it couldn't restore. The Finder's Put Back works too. If a file fails to move, its photo keeps its mark and the rest goes ahead.

**Never at odds with "safe to format".** The importer only calls a card safe once every photo on it was seen uploaded. A file deleted before that makes it say "Please check before formatting", and the card copy may then be the only one. So Fuji Cull reads the importer's `pending.json` just before moving anything, and leaves whole any photo with a file still waiting for its upload (shown with a cloud icon). Files are matched by name, so a different path to the same folder can only block more, never less. If `pending.json` exists but can't be read, nothing is moved. Once a photo has uploaded, deleting it is fine: the importer remembers every imported file and never copies it again from the card, and putting it back from the Trash just uploads it again.

Fuji Cull never writes to the photo folder except by moving files to and from the Trash: no sidecars, tags or ratings, so nothing new is uploaded.

**Nextcloud state.** The window's title is the folder; the line under it sums up the files' upload state as the File Provider reports it (the same as Finder's cloud icons): all uploaded, uploading N, or upload errors. It refreshes every 15 seconds and when you come back to the app. A tile shows a cloud arrow while a file uploads and a red cloud on an upload error. Only metadata is read: nothing is downloaded.

**Sharpness hint.** Photos taken within 2 seconds of each other form a burst. Each JPEG is measured (fine detail, at 1600 pixels) and, within a burst, the sharpest frame gets a green "Sharpest" and frames with under 55% of its detail an orange "Soft?". The large view shows the percentage. Scores only compare frames of one burst; a single photo gets no hint.

## Not tested, or guesses

- **Trash inside Nextcloud's folder.** How Nextcloud's File Provider handles `trashItem` (Mac Trash, then server delete and server trash bin) and Put Back (upload again) is assumed, not tried. If the provider deletes for good, Undo says the files couldn't be restored; it doesn't pretend.
- **Affinity.** Found as an app that opens the file and has "Affinity" in its name. On Elliot's Mac that is Affinity 3.3.3 (`com.canva.affinity`), which lists `raf` among the files it opens and which macOS offers for a RAF. Opening a real RAF in it hasn't been tried.
- **Name-clash pairs.** When the importer renamed a file because the camera counter reset, the JPEG and RAF get a suffix from their own file times. Normally the same second, so they still pair; if they differ by a second they show as two lone halves.
- **Large folders.** Previews are loaded lazily and cached; not measured on thousands of photos.
- **Focus point.** Read from the AF area macOS exposes ({ExifAux} AFInfo): the JPEG's first, then its Fujifilm maker note, then the RAF's, but only if the RAF is already on this Mac (an online-only RAF is never read for it). Verified on free X-T4 sample RAFs, where the frame lands on the subject; the layout of AFInfo (corner + size) is worked out from that, not documented. Whether the camera's own JPEGs keep it is not checked yet.
- **Sharpness thresholds** (burst gap 2 s, "soft" under 55%) are first guesses, to tune on real bursts.
- **Picks** stay in the app. They're not written as Finder tags or XMP, which would change the files on Nextcloud.
