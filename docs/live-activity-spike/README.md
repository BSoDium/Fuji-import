# Live activity spike (2026-12-18)

A throwaway app (`LiveSpike`, bundle id `local.livespike`, ad-hoc signed, never shipped) that tried macOS 27.3 Live
Activities for import progress, before `app/LiveActivity.swift` and `app/widget/` were written. The source is kept as a
record of what was tried; `build.sh` builds it on a Mac with Xcode 27.3 (it installs to `~/Applications/LiveSpike.app`).
No build products, logs of the Mac's windows or signing material are kept here.

Layout: `src/` the last version (app, widget extension, App Intent, a window lister), `v1-src/` the first, `build.sh`.

## What works (macOS 27.3, Xcode 27.3, no paid developer account)

- **Local live activities work ad-hoc signed.** `Activity.request(... pushType: nil)` from an app with
  `NSSupportsLiveActivities` in its Info.plist, and a WidgetKit extension (`ActivityConfiguration`) carrying the views,
  signed ad hoc with only `com.apple.security.app-sandbox`. No provisioning, no APNs, no prompts. It shows in the menu bar.
- **One menu bar slot.** Several activities share it; macOS picks what to show.
- **Starting needs the app in the foreground.** From a background app `Activity.request` fails with
  `ActivityAuthorization` code 7, "Target is not foreground" (reason `visibility`), whatever the launch route
  (`open -g`, launchd, an accessory app).
- **A visible window is enough, and it does not need to be the active app.** With a window ordered front by `orderFront`
  or `orderFrontRegardless`, the app never activated (`NSApp.isActive == false`), as an accessory (`LSUIElement`) app or
  as a regular one, the request succeeds. With no window it fails. This is what the progress window in Fuji Import relies on.
  Caveat: this was tested while the Mac's screen was locked (loginwindow frontmost); the earlier runs with Chrome in front
  also succeeded (the log is not kept).
- **The request is refused for about a second after the window appears** (seen later, in Fuji Import itself): retry.
- **Updating and ending work from the background**, from another process, as long as that process was started through
  Launch Services (`open -g -n App.app --args ...`). The same binary run directly from a shell sees no activities
  (`Activity.activities` is empty), so a short-lived command like `Fuji Import notify` can't update one.
- Ending with `.after(date)` keeps an ended activity on screen until then (the HIG suggests 15 to 30 minutes); an ended
  activity can still be ended again with `.immediate`, but not updated.

## What does not work

- **Shortcuts / `LiveActivityIntent` route.** Starting from an intent run by Shortcuts (`shortcuts run`) fails ad hoc:
  linkd logs `Failed to generate bundleIdentity: get teamId from local.livespike`. An ad-hoc signature has no Team ID.
  Not tried: signing with a free Apple Development certificate (it would not help other people's installs).
  There is a "LiveSpike start" shortcut in the Shortcuts app from this test to delete by hand.

## Not tested

- Locked screen behaviour beyond the above, a tiny or invisible window, other Macs, macOS below 27.3.
- Whether macOS ever treats a minimized window as foreground.

## Where it went

Fuji Import's progress window (`app/Status.swift`) opens when a card starts copying, ordered in front without activating,
and the live activity (`app/LiveActivity.swift`, extension in `app/widget/`) follows the importer's `status.json`. See
`docs/how-it-works.md`.
