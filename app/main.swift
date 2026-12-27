// Fuji Import.app: the button, the holder of macOS permissions, the notifier, and its settings.
//
//   Fuji Import                      run the importer (when opened from Finder, Spotlight or the LaunchAgent). Opened
//                                    by hand, it also shows its settings while it looks for cards. Opened by a click on
//                                    a notification's button, it does what the button says instead.
//   Fuji Import notify ID GROUP KIND TITLE BODY [review=FOLDER] [eject=CARD]
//                                    show or update a notification. A notification with the same ID replaces the
//                                    previous one, so each card keeps a single, up-to-date notification.
//                                    KIND: start (banner), progress (silent update), safe / problem (banner + sound).
//                                    review=FOLDER: a Review Photos button, which opens Fuji Keep on FOLDER (only if
//                                    Fuji Keep is installed). eject=CARD: an Eject Card button (fuji_import.py --eject).
//                                    Exit 2: notifications not allowed.
//   Fuji Import alert TITLE BODY     a warning alert in Fuji Import's own name and icon, for a problem that must not be
//                                    missed (a notification can be). Exit 0 once it is closed.
//   Fuji Import choose-folder PROMPT the standard Open panel for a folder; prints the folder's path. Exit 1: cancelled.
//   Fuji Import settings             the settings window alone, without looking for cards.
//   Fuji Import together             the one live activity's words for status.json (development)
//   Fuji Import status-preview       the progress window, from status.json (or the file FUJI_IMPORT_STATUS names), as it
//                                    is drawn for a card in each state. For pictures and for looking at it by hand.
//   Fuji Import activities [end]     the live activities on screen now, or take them all off (only when opened with
//                                    `open -g -n`, which is how Launch Services starts the app for the LaunchAgent).
//   While a card is imported, the progress window (Status.swift) and, on macOS 27.3 and later, a live activity in the
//   menu bar (LiveActivity.swift) show where it stands, from the importer's status.json.
import AppKit
import UserNotifications

let args = CommandLine.arguments
// Asked for only where needed: outside an app bundle (the alert, a test run) it would stop the process.
var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }
let inBundle = Bundle.main.bundleIdentifier != nil
// FUJI_IMPORT_HOME (development only, as in fuji_import.py): another data folder, e.g. a test's.
let dataDir = ProcessInfo.processInfo.environment["FUJI_IMPORT_HOME"].map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/FujiImport")
// FUJI_IMPORT_SCRIPT (development only): another fuji_import.py, e.g. the repository's with a test FUJI_IMPORT_HOME.
let script = ProcessInfo.processInfo.environment["FUJI_IMPORT_SCRIPT"]
    ?? dataDir.appendingPathComponent("fuji_import.py").path
let cullID = "local.fuji-cull"

func importer(_ arguments: [String]) -> Process {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = [script] + arguments
    return p
}

/// The importer's output, for the short commands (--settings, --set). nil if it failed.
func importerOutput(_ arguments: [String]) -> String? {
    let p = importer(arguments), out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
}

var cullURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: cullID) }

// MARK: Notifications

/// The buttons a notification can have, as categories (macOS knows a notification's buttons by its category).
func registerCategories() {
    let review = UNNotificationAction(identifier: "review", title: "Review Photos", options: [])
    let eject = UNNotificationAction(identifier: "eject", title: "Eject Card", options: [])
    center.setNotificationCategories([
        UNNotificationCategory(identifier: "review", actions: [review], intentIdentifiers: [], options: []),
        UNNotificationCategory(identifier: "eject", actions: [eject], intentIdentifiers: [], options: []),
        UNNotificationCategory(identifier: "review-eject", actions: [review, eject], intentIdentifiers: [], options: []),
    ])
}

func notify() -> Never {
    guard args.count >= 7 else { exit(64) }
    let (id, group, kind, title, body) = (args[2], args[3], args[4], args[5], args[6])
    var info: [String: String] = [:]
    for a in args.dropFirst(7) {
        let parts = a.split(separator: "=", maxSplits: 1).map(String.init)
        if parts.count == 2, ["review", "eject"].contains(parts[0]) { info[parts[0]] = parts[1] }
    }
    if cullURL == nil { info["review"] = nil }      // no Fuji Keep here: no button that can't work
    let done = DispatchSemaphore(value: 0)
    var status: Int32 = 0
    center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
        guard granted else { status = 2; done.signal(); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = group
        content.interruptionLevel = kind == "progress" ? .passive : .active   // passive: updates quietly
        if kind == "safe" || kind == "problem" { content.sound = .default }
        content.userInfo = info
        content.categoryIdentifier = ["review", "eject"].filter { info[$0] != nil }.joined(separator: "-")
        if !info.isEmpty { registerCategories() }
        center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { error in
            if error != nil { status = 1 }
            done.signal()
        }
    }
    if done.wait(timeout: .now() + 60) == .timedOut { exit(3) }
    exit(status)
}

func notificationStatus() -> Never {     // "Fuji Import notification-status": for install and diagnostics
    let done = DispatchSemaphore(value: 0)
    center.getNotificationSettings { s in
        let names: [UNAuthorizationStatus: String] = [.notDetermined: "not-asked", .denied: "denied",
                                                      .authorized: "allowed", .provisional: "provisional"]
        print(names[s.authorizationStatus] ?? "other", s.alertStyle == .alert ? "alerts" : s.alertStyle == .banner ? "banners" : "none")
        done.signal()
    }
    done.wait()
    exit(0)
}


/// Shows the app in front for as long as a window of it is up, without a Dock icon (it stays a background app).
func presentInFront() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // A snapshot is drawn in the appearance asked for (FUJI_IMPORT_SNAPSHOT_APPEARANCE=dark), light by default.
    // Development: FUJI_IMPORT_APPEARANCE=dark|light, for filming the windows in each look whatever the system's.
    if let look = ProcessInfo.processInfo.environment["FUJI_IMPORT_APPEARANCE"] {
        app.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
    }
    if ProcessInfo.processInfo.environment["FUJI_IMPORT_SNAPSHOT"] != nil {
        let dark = ProcessInfo.processInfo.environment["FUJI_IMPORT_SNAPSHOT_APPEARANCE"] == "dark"
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }
    app.finishLaunching()
    // Not activate(): it is only in the macOS 14 SDK, and install.sh compiles this on Macs from macOS 12. A failed
    // build there would leave the new fuji_import.py with the old app (see the FUJI_IMPORT_HELPER guard in it).
    app.activate(ignoringOtherApps: true)
}

/// FUJI_IMPORT_SNAPSHOT=/tmp/alert.png (development only): the window draws itself into that file and closes.
func snapshotWhenShown(_ w: NSWindow) {
    guard let path = ProcessInfo.processInfo.environment["FUJI_IMPORT_SNAPSHOT"] else { return }
    let t = Timer(timeInterval: 1, repeats: false) { _ in
        FileHandle.standardError.write("window \(w.frame) visible \(w.isVisible)\n".data(using: .utf8)!)
        let policy = [NSApplication.ActivationPolicy.regular: "regular", .accessory: "accessory", .prohibited: "prohibited"]
        let buttons = [("close", NSWindow.ButtonType.closeButton), ("minimize", .miniaturizeButton), ("zoom", .zoomButton)]
            .map { name, b in w.standardWindowButton(b).map { "\(name) \($0.isHidden ? "hidden" : $0.isEnabled ? "on" : "dimmed")" } ?? "\(name) none" }
        FileHandle.standardError.write(("policy \(policy[NSApp.activationPolicy()] ?? "?"); menus "
            + (NSApp.mainMenu?.items.map(\.title).joined(separator: ", ") ?? "none") + "; "
            + buttons.joined(separator: ", ") + "\n").data(using: .utf8)!)
        if let v = w.contentView?.superview ?? w.contentView {
            // At 2x whatever the screen, so a picture taken on a 1x screen is as sharp as on a Retina one.
            func rep2x() -> NSBitmapImageRep? {
                let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * 2), pixelsHigh: Int(v.bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                r?.size = v.bounds.size
                return r
            }
            if let rep = rep2x(), let out = rep2x(), let ctx = NSGraphicsContext(bitmapImageRep: out) {
                v.cacheDisplay(in: v.bounds, to: rep)
                // Drawn by itself, the window's background comes out clear: lay it on the window's own color.
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = ctx
                w.effectiveAppearance.performAsCurrentDrawingAppearance {
                    NSColor.windowBackgroundColor.setFill()
                    v.bounds.fill()
                }
                rep.draw(in: v.bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                // The progress window's content again, drawn at 2x by itself, over its 1x copy.
                if let sharp = MainActor.assumeIsolated({ StatusCenter.shared.window === w ? StatusCenter.shared.sharpContent() : nil }) {
                    let (inWindow, image) = sharp
                    let r = v.convert(inWindow, from: nil)
                    w.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSColor.windowBackgroundColor.setFill()
                        r.fill()
                    }
                    NSImage(cgImage: image, size: r.size).draw(in: r)
                }
                NSGraphicsContext.restoreGraphicsState()
                do { try out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
                catch { FileHandle.standardError.write("could not write \(path): \(error)\n".data(using: .utf8)!) }
            }
        }
        exit(0)
    }
    RunLoop.main.add(t, forMode: .common)       // also while a window runs modally
}

func alert() -> Never {
    guard args.count >= 4 else { exit(64) }
    presentInFront()
    let a = NSAlert()
    a.alertStyle = .warning            // macOS badges the app's icon with the caution sign
    a.messageText = args[2]
    a.informativeText = args[3]
    a.addButton(withTitle: "OK")
    snapshotWhenShown(a.window)
    a.runModal()
    exit(0)
}

func chooseFolder() -> Never {
    guard args.count >= 3 else { exit(64) }
    presentInFront()
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.message = args[2]
    panel.prompt = "Choose"
    // Start where cloud drives live (Nextcloud, iCloud Drive), when there are any.
    let cloud = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/CloudStorage")
    if FileManager.default.fileExists(atPath: cloud.path) { panel.directoryURL = cloud }
    guard panel.runModal() == .OK, let url = panel.url else { exit(1) }
    print(url.path)
    exit(0)
}

// MARK: Settings

/// The menu bar while the settings are up (Fuji Import has none otherwise): the app's menu with Hide and Quit, and
/// a Window menu. Quit closes the settings, as Done does; an import still running carries on in the background.
final class SettingsMenu: NSObject {
    static let shared = SettingsMenu()
    /// Its items work while the settings window runs modally.
    @objc var worksWhenModal: Bool { true }
    @objc func quit(_ sender: Any?) { settingsWindow?.performClose(nil) }

    lazy var menu: NSMenu = {
        let bar = NSMenu()
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            for i in items { m.addItem(i) }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = m
            bar.addItem(holder)
            return m
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        _ = submenu("Fuji Import", [
            item("Hide Fuji Import", #selector(NSApplication.hide(_:)), "h", target: NSApp),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option], target: NSApp),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), target: NSApp),
            .separator(),
            item("Quit Fuji Import", #selector(quit(_:)), "q", target: self),
        ])
        // Minimize and Zoom go to the window, which turns them off (it can't be minimized or resized), as its
        // title bar buttons are.
        NSApp.windowsMenu = submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        return bar
    }()
}

/// The settings window: Esc and ⌘W close it, as the close button does.
final class SettingsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    override func keyDown(with event: NSEvent) {       // Esc, when the view in focus (a menu) leaves it unhandled
        if event.keyCode == 53 { performClose(nil) } else { super.keyDown(with: event) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The settings window while it is up, to bring it to the front when Fuji Import is opened again.
var settingsWindow: NSWindow?

/// Ends the settings window's modal run, from Done, the close button, Esc or ⌘W.
final class SettingsCloser: NSObject, NSWindowDelegate {
    @objc func done(_ sender: Any?) { NSApp.stopModal(); sender.flatMap { ($0 as? NSView)?.window }?.orderOut(nil) }
    func windowWillClose(_ notification: Notification) { NSApp.stopModal() }
}

/// Two choices, kept in the importer's config.json (fuji_import.py --settings / --set). Ejecting never makes a card
/// safe to format: only the "safe to format" notification says that.
func showSettings(looking: Bool) {
    let ejects = [("copied", "When copied to this Mac"), ("safe", "When safe to format"),
                  ("never", "Never")]
    let afters = [("button", "Show Review Photos button"), ("open", "Open Fuji Keep"),
                  ("none", "Do nothing")]
    let windows = [("show", "Show while importing"), ("hide", "Don't show")]
    let hasActivities = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    let current = importerOutput(["--settings"])
        .flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String] }
    let hasCull = cullURL != nil
    let width: CGFloat = 350

    func text(_ s: String, size: CGFloat = NSFont.systemFontSize, weight: NSFont.Weight = .regular,
              secondary: Bool = false, wraps: Bool = true) -> NSTextField {
        let l = wraps ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        if secondary { l.textColor = .secondaryLabelColor }
        if wraps { l.preferredMaxLayoutWidth = width }
        return l
    }
    /// left on the left edge, right on the right edge of the content, on one line (by their first baselines).
    func spread(_ left: NSView, _ right: NSView) -> NSView {
        let line = NSView()
        for v in [left, right] {
            v.translatesAutoresizingMaskIntoConstraints = false
            line.addSubview(v)
        }
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: width),
            left.leadingAnchor.constraint(equalTo: line.leadingAnchor),
            right.trailingAnchor.constraint(equalTo: line.trailingAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.topAnchor.constraint(equalTo: line.topAnchor),
            right.bottomAnchor.constraint(equalTo: line.bottomAnchor),
            left.firstBaselineAnchor.constraint(equalTo: right.firstBaselineAnchor),
        ])
        return line
    }
    func popup(_ items: [(String, String)], _ value: String?) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: items.map { $0.1 })
        p.selectItem(at: items.firstIndex { $0.0 == value } ?? 0)
        p.widthAnchor.constraint(equalToConstant: 230).isActive = true
        return p
    }
    /// A setting: its name on the left, its menu on the right, a short note under both.
    func row(_ name: String, _ menu: NSPopUpButton, note: String) -> NSView {
        let block = NSStackView(views: [spread(text(name, wraps: false), menu), text(note, size: NSFont.smallSystemFontSize, secondary: true)])
        block.orientation = .vertical
        block.alignment = .leading
        block.spacing = 4
        return block
    }

    // The app's icon, then its name and what the window is for, as in an alert.
    let icon = NSImageView(image: NSApp.applicationIconImage)
    icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
    icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
    let intro = (looking ? "Looking for cards in the background. " : "") + "Open Fuji Import again to change these."
    let heading = NSStackView(views: [text("Fuji Import", size: 22, weight: .bold), text(intro)])
    heading.orientation = .vertical
    heading.alignment = .leading
    heading.spacing = 6
    let header = NSStackView(views: [icon, heading])
    header.orientation = .vertical
    header.alignment = .leading
    header.spacing = 14

    let closer = SettingsCloser()
    let done = NSButton(title: "Done", target: closer, action: #selector(SettingsCloser.done(_:)))
    done.keyEquivalent = "\r"
    done.widthAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
    let footer = spread(text("", wraps: false), done)

    var views: [NSView] = [header]
    let eject = popup(ejects, current?["eject"]), after = popup(afters, current?["after_import"])
    let progress = popup(windows, current?["status_window"])
    after.isEnabled = hasCull
    if current != nil {             // an importer without settings: the heading alone
        views += [row("Eject cards", eject, note: "Ejected doesn't mean safe to format. Wait for the notification."),
                  row("After import", after, note: hasCull ? "Sort new photos in Fuji Keep while they upload."
                                                           : "Fuji Keep isn't installed."),
                  row("Progress window", progress, note: hasActivities ? "Also starts the live activity in the menu bar."
                                                                         : "Shows each card's progress while it is imported.")]
    }
    views.append(footer)
    let content = NSStackView(views: views)
    content.orientation = .vertical
    content.alignment = .leading
    content.spacing = 20
    content.setCustomSpacing(24, after: header)

    // The content runs under the clear title bar, so the window has no empty strip at the top; the header starts
    // below the close button.
    let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
    window.title = "Fuji Import Settings"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.delegate = closer
    // All three title bar buttons, minimize and zoom dimmed (the window can't be minimized or resized), as in the
    // settings windows of the Mac's own apps.
    let probe = NSRect(x: 0, y: 0, width: 100, height: 100)
    let titleBar = NSWindow.frameRect(forContentRect: probe, styleMask: [.titled]).height - probe.height
    // Room above the icon and at its left, so it isn't crowded by the traffic lights (which sit 20 pt from the edge);
    // the same at the right and bottom so the window is even all round.
    content.edgeInsets = NSEdgeInsets(top: titleBar + 16, left: 32, bottom: 28, right: 32)
    window.contentView = content
    window.setContentSize(content.fittingSize)
    window.center()
    window.defaultButtonCell = done.cell as? NSButtonCell
    snapshotWhenShown(window)
    settingsWindow = window
    // A window someone opened: Fuji Import shows in the Dock and the menu bar while it is up, as any app does, and
    // goes back to working out of sight when it closes.
    NSApp.mainMenu = SettingsMenu.shared.menu
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    NSApp.runModal(for: window)
    window.orderOut(nil)
    settingsWindow = nil
    NSApp.setActivationPolicy(StatusCenter.shared.isShowing ? .regular : .accessory)
    guard let current = current else { return }
    let chosenEject = ejects[eject.indexOfSelectedItem].0, chosenAfter = afters[after.indexOfSelectedItem].0
    if chosenEject != current["eject"] { _ = importerOutput(["--set", "eject=" + chosenEject]) }
    if hasCull, chosenAfter != current["after_import"] { _ = importerOutput(["--set", "after_import=" + chosenAfter]) }
    let chosenWindow = windows[progress.indexOfSelectedItem].0
    if chosenWindow != current["status_window"] { _ = importerOutput(["--set", "status_window=" + chosenWindow]) }
}

func settingsOnly() -> Never {
    presentInFront()
    showSettings(looking: false)
    exit(0)
}

/// "status-preview": the progress window for whatever status.json holds, with every card shown whatever its age.
func statusPreview() -> Never {
    presentInFront()
    let window = StatusCenter.shared.preview(readStatus())
    // A picture is of the window as it looks in use: lit, not greyed as a window that isn't in front.
    if ProcessInfo.processInfo.environment["FUJI_IMPORT_SNAPSHOT"] != nil { window.makeKeyAndOrderFront(nil) }
    snapshotWhenShown(window)
    NSApp.run()
    exit(0)
}

// MARK: Running

/// A run of the importer, with the app up meanwhile so a click on a notification's button reaches it: macOS gives
/// the click to the running app, or starts the app for it.
final class Launch: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var run: Process?
    var busy = 0            // buttons being carried out, and the settings window
    var clicked = false     // this launch came from a button

    func applicationWillFinishLaunching(_ notification: Notification) {
        if inBundle { center.delegate = self }      // before launching ends, or a click that started the app is lost
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The progress window, and with it the live activity, unless the settings say not (an importer without that
        // setting answers nothing: shown). A window kept up after the import keeps the app running (see finish).
        let shown = importerOutput(["--settings"])
            .flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String] }?["status_window"]
        StatusCenter.shared.onClose = { [weak self] in self?.finish() }
        StatusCenter.shared.start(enabled: shown != "hide")
        let again = Timer(timeInterval: 20, repeats: true) { [weak self] _ in self?.lookAgain() }
        RunLoop.main.add(again, forMode: .common)
        // The LaunchAgent leaves auto-run for the importer: then nobody is there to see a window.
        if FileManager.default.fileExists(atPath: dataDir.appendingPathComponent("auto-run").path) {
            start()
            return
        }
        // Opened by hand, or by a click on a notification. A button's click comes in at once: give it a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard !self.clicked else { return }
            self.start()
            self.settings()
        }
    }

    /// Opened again while this run looks for cards or waits on uploads: the settings, unless it was the LaunchAgent
    /// (which leaves auto-run; this run already looks for any card it was started for).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let mark = dataDir.appendingPathComponent("auto-run")
        if FileManager.default.fileExists(atPath: mark.path) {
            // Kept running by its progress window after the last import: this is the LaunchAgent's next look, which a
            // new launch would have made. The mark stays for the importer to read, as it does at a launch.
            if lookAgain() { return false }
            // An import is running: it already looks for any card it was started for. Otherwise the mark stays, for the
            // timer (lookAgain is throttled, and this must not lose the look).
            if run?.isRunning == true { try? FileManager.default.removeItem(at: mark) }
            return false
        }
        if StatusCenter.shared.isShowing && settingsWindow == nil {     // the Dock icon of a progress window
            StatusCenter.shared.bringForward()
            return false
        }
        settings()
        return false
    }

    /// Opening Fuji Import again, or clicking its Dock icon, while its settings are up brings them to the front.
    func applicationDidBecomeActive(_ notification: Notification) {
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Quit from the Dock while the settings are up: they close (and keep the choices), as Done does. An import
    /// still running carries on; the app quits by itself once it's done.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let window = settingsWindow ?? StatusCenter.shared.window.flatMap({ $0.isVisible ? $0 : nil }) {
            window.performClose(nil)        // the progress window closes, and the app with it once the import is done
            return .terminateCancel
        }
        return .terminateNow
    }

    private var exiting = false
    private var lastLook = Date.distantPast

    /// The progress window keeps this run alive after its import. The LaunchAgent's next look (it leaves the auto-run
    /// mark, then opens the app again, which arrives here as a reopen or, to be sure, is seen by the timer in
    /// applicationDidFinishLaunching) is carried out by this run: the importer runs again, as a new launch would.
    @discardableResult func lookAgain() -> Bool {
        let mark = dataDir.appendingPathComponent("auto-run")
        guard run?.isRunning != true, StatusCenter.shared.isShowing, FileManager.default.fileExists(atPath: mark.path),
              Date().timeIntervalSince(lastLook) > 60 else { return false }
        lastLook = Date()
        start()
        return true
    }

    var settingsOpen = false
    func settings() {
        guard !settingsOpen else {
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        settingsOpen = true
        busy += 1
        NSApp.activate(ignoringOtherApps: true)
        showSettings(looking: run?.isRunning == true)
        busy -= 1
        settingsOpen = false
        finish()
    }

    func start() {
        let p = importer(["--manual"])
        p.terminationHandler = { _ in DispatchQueue.main.async { self.finish() } }
        do { try p.run(); run = p } catch { exit(1) }
    }

    func finish() {
        // The progress window keeps the app up after the import, so its last word ("safe to format") can be read; the
        // next look of the LaunchAgent arrives as a reopen and carries on from here.
        guard busy == 0, run?.isRunning != true, !StatusCenter.shared.isShowing, !exiting else { return }
        exiting = true
        let code = run?.terminationStatus ?? 0
        // The importer's last word (safe, a problem) may not have been read yet, and the live activity must have taken
        // it before the app goes: an activity left on "uploading" would stay for hours.
        StatusCenter.shared.finalSync { exit(code) }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            defer { completionHandler() }
            if action == "review", let folder = info["review"] as? String, let app = cullURL {
                self.clicked = true
                self.busy += 1
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.open([URL(fileURLWithPath: folder, isDirectory: true)], withApplicationAt: app,
                                        configuration: config) { _, _ in
                    DispatchQueue.main.async { self.busy -= 1; self.finish() }
                }
            } else if action == "eject", let card = info["eject"] as? String {
                self.clicked = true
                self.busy += 1
                let p = importer(["--eject", card])
                p.terminationHandler = { _ in DispatchQueue.main.async { self.busy -= 1; self.finish() } }
                do { try p.run() } catch { self.busy -= 1; self.finish() }
            }
            // A click on the notification itself starts the app as if opened by hand (see above).
        }
    }

    // Shown even while the app is in front (its settings window open).
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}

if args.count > 1 && args[1] == "alert" {
    alert()
}
if args.count > 1 && args[1] == "choose-folder" {
    chooseFolder()
}
if args.count > 1 && args[1] == "notification-status" {
    notificationStatus()
}
if args.count > 1 && args[1] == "notify" {
    notify()
}
if args.count > 1 && args[1] == "settings" {
    settingsOnly()
}
if args.count > 1 && args[1] == "status-preview" {
    statusPreview()
}
if args.count > 1 && args[1] == "together" {         // development: what the one live activity says for status.json
    let cards = Array(readStatus().values)
    let now = (cards.map { $0.updated }.max() ?? 0) + 1
    if let t = together(cards, now: now, since: 0) {
        func lane(_ l: ActivityLanes.Lane?) -> String { l.map { "\($0.done)/\($0.total)" } ?? "-" }
        var line = "phase=\(t.phase) title=\(t.title) done=\(t.allDone.map(String.init) ?? "-") total=\(t.allTotal.map(String.init) ?? "-")"
        line += " cards=\(t.cards.map(String.init) ?? "-")"
        if let l = t.lanes { line += " lanes=copy:\(lane(l.copy)),up:\(lane(l.upload)),queued:\(l.queued)" }
        print(line)
    } else {
        print("nothing")
    }
    exit(0)
}
if args.count > 1 && args[1] == "closes" {           // development: whether the progress window would close by itself
    let now = (readStatus().values.map { $0.updated }.max() ?? 0) + 1
    print(nothingLeftToWatch(readStatus().values.filter { $0.shown(now: now, preview: false) }) ? "closes" : "stays")
    exit(0)
}
if args.count > 1 && args[1] == "activities" {      // development: what the live activity shows now
    if args.count > 2 && args[2] == "end" {
        Task { await LiveActivities.shared.endAll(); print(LiveActivities.shared.describe()); exit(0) }
        dispatchMain()
    }
    print(LiveActivities.shared.describe())
    exit(0)
}
/// The menu bar while a window is up and the app is active: without it, ⌘W, ⌘M and ⌘Q do nothing.
func mainMenu() -> NSMenu {
    let main = NSMenu()
    func add(_ title: String, _ items: [(String, Selector, String)]) {
        let menu = NSMenu(title: title)
        for (name, action, key) in items { menu.addItem(withTitle: name, action: action, keyEquivalent: key) }
        let item = NSMenuItem()
        item.submenu = menu
        main.addItem(item)
    }
    add("Fuji Import", [("Quit Fuji Import", #selector(NSApplication.terminate(_:)), "q")])
    add("File", [("Close Window", #selector(NSWindow.performClose(_:)), "w")])
    add("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
    return main
}

let launch = Launch()
NSApplication.shared.setActivationPolicy(.accessory)
if let look = ProcessInfo.processInfo.environment["FUJI_IMPORT_APPEARANCE"] {      // development, for filming each look
    NSApplication.shared.appearance = NSAppearance(named: look == "dark" ? .darkAqua : .aqua)
}
NSApplication.shared.mainMenu = mainMenu()
NSApplication.shared.delegate = launch
NSApplication.shared.run()
