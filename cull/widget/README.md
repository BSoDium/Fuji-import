# Desktop widgets

Three widgets ship inside `Fuji Keep.app` (`Contents/PlugIns`), so whoever installs the app has them: open Fuji Keep
once, right-click the desktop, **Edit Widgets**, search "Fuji".

- **Sorting** (small, medium): a progress ring with the photos left to sort; the medium one adds New, To Edit and To
  Remove. Clicking opens the app.
- **Next Up** (medium, large): the next photos to look at as thumbnails. Clicking one opens it in the app
  (`fujicull://photo/ID`). When everything is sorted it shows Recently Sorted's photos under "All sorted".
- **Recently Sorted** (medium, large): the newest photos you decided on (marked or set aside to edit), each with a
  kept / edit / remove mark. Large has one big photo and three more.
- All states: first run, no photos, all sorted, and "Open Fuji Keep to update" when the app hasn't run for a day.
  Tinted desktops colour the ring and icons (`widgetAccentable`) and draw the photos desaturated.

How the data gets there:

- `WidgetCounts.swift` is compiled into the app. It writes `~/Library/Application Support/FujiCull/Widget/counts.json`
  and about six 300 px thumbnails (`thumbs/`) when the counts change, when the app comes to the front and on quit,
  and asks macOS to redraw. The numbers are those of the folder open in Fuji Keep, so they only move while the app
  is running.
- Fuji Import writes `imported.json` in the same folder after it copies files (it already runs when a card is
  inserted), so the widgets can say "+N new files imported" while the app is closed. The app removes it once it has
  counted. Nothing runs in the background for the widgets.
- `Widget.swift` and `CountsView.swift` are the sandboxed extension. It can read that one folder and nothing else.
- No developer account: in a release, both are signed ad-hoc. An app group, Apple's usual way to share data with a
  widget, needs a paid team, so the extension uses a read-only sandbox exception instead.

**Checking every state:** `widget/preview.sh normal|few|no-thumbs|imported|stale|all-sorted|all-sorted-bare|nothing-sorted|no-photos|first-run`
shows a made-up state in the real widgets on the desktop; `widget/preview.sh off` goes back. Your real data is not
touched (the fake one lives in `Widget/preview/`). CI draws all of them as pictures on a pull request.

**After reinstalling the app** a widget process from the old build can keep running and draw empty tiles ("Bundle
version did not match" in the log). `widget/build.sh` stops it; after copying an app by hand, run
`pkill -x FujiCullWidget`.

**To remove the widgets:** delete this folder, then the lines that mention it: two in `../build.sh`, one in
`../App.swift` (`WidgetCounts`) and the `widget/build.sh` lines in `.github/workflows/release.yml`.
