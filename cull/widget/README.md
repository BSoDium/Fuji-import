# Desktop widget

One widget, **Sorting**: photos left to sort and sorted, in the small and medium sizes. It ships inside
`Fuji Cull.app` (`Contents/PlugIns`), so whoever installs the app has it: open Fuji Cull once, right-click the
desktop, **Edit Widgets**, search "Fuji".

- `WidgetCounts.swift` is compiled into the app. It writes `~/Library/Application Support/FujiCull/Widget/counts.json`
  when the counts change and asks macOS to redraw. The numbers are those of the folder open in Fuji Cull, so they
  only move while the app is running: photos imported while it is closed are counted the next time it opens.
- `Widget.swift` is the sandboxed extension. It can read that one folder and nothing else.
- No developer account: in a release, both are signed ad-hoc. An app group, Apple's usual way to share data with a
  widget, needs a paid team, so the extension uses a read-only sandbox exception instead.

**To remove the widget:** delete this folder, then the lines that mention it: two in `../build.sh`, one in
`../App.swift` (`WidgetCounts`) and the `widget/build.sh` lines in `.github/workflows/release.yml`.
