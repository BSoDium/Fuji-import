// Fuji Import.app: the button, the holder of macOS permissions, and the notifier.
//
//   Fuji Import                      run the importer (when opened from Finder, Spotlight or the LaunchAgent)
//   Fuji Import notify ID GROUP KIND TITLE BODY
//                                    show or update a notification. A notification with the same ID replaces the
//                                    previous one, so each card keeps a single, up-to-date notification.
//                                    KIND: start (banner), progress (silent update), safe / problem (banner + sound).
//                                    Exit 2: notifications not allowed.
//   Fuji Import alert TITLE BODY     a warning alert in Fuji Import's own name and icon, for a problem that must not be
//                                    missed (a notification can be). Exit 0 once it is closed.
//   Fuji Import choose-folder PROMPT the standard Open panel for a folder; prints the folder's path. Exit 1: cancelled.
import AppKit
import UserNotifications

let args = CommandLine.arguments
// Asked for only where needed: outside an app bundle (the alert, a test run) it would stop the process.
var center: UNUserNotificationCenter { UNUserNotificationCenter.current() }

func runImporter() -> Never {
    let script = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FujiImport/fuji_import.py").path
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = [script, "--manual"]
    do { try p.run() } catch { exit(1) }
    p.waitUntilExit()
    exit(p.terminationStatus)
}

func notify() -> Never {
    guard args.count >= 7 else { exit(64) }
    let (id, group, kind, title, body) = (args[2], args[3], args[4], args[5], args[6])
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
    app.finishLaunching()
    // Not activate(): it is only in the macOS 14 SDK, and install.sh compiles this on Macs from macOS 12. A failed
    // build there would leave the new fuji_import.py with the old app (see the FUJI_IMPORT_HELPER guard in it).
    app.activate(ignoringOtherApps: true)
}

func alert() -> Never {
    guard args.count >= 4 else { exit(64) }
    presentInFront()
    let a = NSAlert()
    a.alertStyle = .warning            // macOS badges the app's icon with the caution sign
    a.messageText = args[2]
    a.informativeText = args[3]
    a.addButton(withTitle: "OK")
    // FUJI_IMPORT_SNAPSHOT=/tmp/alert.png (development only): the alert draws itself into that file and closes.
    if let path = ProcessInfo.processInfo.environment["FUJI_IMPORT_SNAPSHOT"] {
        let t = Timer(timeInterval: 1, repeats: false) { _ in
            let w = a.window
            FileHandle.standardError.write("alert window \(w.frame) visible \(w.isVisible)\n".data(using: .utf8)!)
            if let v = w.contentView?.superview ?? w.contentView,
               let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                do { try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
                catch { FileHandle.standardError.write("could not write \(path): \(error)\n".data(using: .utf8)!) }
            }
            exit(0)
        }
        RunLoop.main.add(t, forMode: .modalPanel)
    }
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
runImporter()
