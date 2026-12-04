// Fuji Import.app: the button, the holder of macOS permissions, and the notifier.
//
//   Fuji Import                      run the importer (when opened from Finder, Spotlight or the LaunchAgent)
//   Fuji Import notify ID GROUP KIND TITLE BODY
//                                    show or update a notification. A notification with the same ID replaces the
//                                    previous one, so each card keeps a single, up-to-date notification.
//                                    KIND: start (banner), progress (silent update), safe / problem (banner + sound).
//                                    Exit 2: notifications not allowed.
import AppKit
import UserNotifications

let args = CommandLine.arguments
let center = UNUserNotificationCenter.current()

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

if args.count > 1 && args[1] == "notification-status" {
    notificationStatus()
}
if args.count > 1 && args[1] == "notify" {
    notify()
}
runImporter()
