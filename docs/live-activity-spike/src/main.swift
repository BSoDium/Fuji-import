import ActivityKit
import AppIntents
import AppKit

// Modes: run (full sequence, default) | hold (start, stay alive) | start | update | end | list
let args = Array(CommandLine.arguments.dropFirst()).filter { !$0.hasPrefix("-") }
let mode = args.first ?? "idle"
let label = args.count > 1 ? args[1] : "?"
let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Developer/live-activity-spike/log.txt")

func log(_ s: String) {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withTime, .withColonSeparatorInTime]
    f.timeZone = .current
    let line = "\(f.string(from: Date())) [\(label) \(mode) pid \(getpid())] \(s)\n"
    print(line, terminator: "")
    if !FileManager.default.fileExists(atPath: logURL.path) { FileManager.default.createFile(atPath: logURL.path, contents: nil) }
    if let h = try? FileHandle(forWritingTo: logURL) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() }
}

enum Spike {
    typealias State = SpikeAttributes.ContentState
    @MainActor static var window: NSWindow?

    static func content(_ p: State.Phase, _ done: Int) -> ActivityContent<State> {
        ActivityContent(state: State(phase: p, done: done, total: 311), staleDate: nil)
    }
    static func describe(_ e: Error) -> String {
        let n = e as NSError
        return "\(e) | domain=\(n.domain) code=\(n.code) \(n.localizedDescription) reason=\(n.localizedFailureReason ?? "-") info=\(n.userInfo)"
    }
    static func list() -> [Activity<SpikeAttributes>] {
        let a = Activity<SpikeAttributes>.activities
        log("activities=\(a.count) " + a.map { "\($0.id.prefix(8)):\($0.activityState):\($0.content.state.phase.rawValue) \($0.content.state.done)" }.joined(separator: " "))
        return a
    }
    static func request() -> Activity<SpikeAttributes>? {
        log("areActivitiesEnabled=\(ActivityAuthorizationInfo().areActivitiesEnabled) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-") active=\(NSApp?.isActive ?? false) LSUIElement=\(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") ?? "nil")")
        do {
            let a = try Activity.request(attributes: SpikeAttributes(cardName: "X100VI (spike)"), content: content(.copying, 0), pushType: nil)
            log("REQUEST OK id=\(a.id) state=\(a.activityState)")
            Task { for await s in a.activityStateUpdates { log("state -> \(s)") } }
            return a
        } catch {
            log("REQUEST FAILED \(describe(error))")
            return nil
        }
    }
    static func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }

    @MainActor static func run() async {
        // Label suffixes: -R become a regular (Dock) app, -W open a window; either one then activates.
        if ["run", "quickstart"].contains(mode) && (label.contains("-R") || label.contains("-W")) {
            if label.contains("-R") { NSApp.setActivationPolicy(.regular) }
            if label.contains("-W") {
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
                w.title = "LiveSpike test"; w.isReleasedWhenClosed = false; w.center(); if label.contains("-N") { w.orderFront(nil) } else if label.contains("-O") { w.orderFrontRegardless() } else { w.makeKeyAndOrderFront(nil) }
                window = w
            }
            if !label.contains("-N") && !label.contains("-O") { NSApp.activate(ignoringOtherApps: true) }
            await pause(1.5)
        }
        if label.contains("-S") { await pause(3) }
        switch mode {
        case "quickstart":
            for a in list() { await a.end(nil, dismissalPolicy: .immediate) }
            _ = request()
            await pause(2); _ = list()
        case "run":
            for a in list() { await a.end(nil, dismissalPolicy: .immediate) }
            guard let a = request() else { return }
            await pause(2)
            _ = list()
            for n in [40, 90, 150, 220, 311] { await a.update(content(.copying, n)); log("updated copying \(n) state=\(a.activityState)"); await pause(2) }
            for n in [100, 311] { await a.update(content(.uploading, n)); log("updated uploading \(n) state=\(a.activityState)"); await pause(4) }
            await a.update(content(.safe, 311)); log("updated safe state=\(a.activityState)"); _ = list()
            await pause(8)
            await a.end(content(.safe, 311), dismissalPolicy: .after(Date().addingTimeInterval(60)))
            log("ended (dismiss after 60s) state=\(a.activityState)")
        case "hold":
            for a in list() { await a.end(nil, dismissalPolicy: .immediate) }
            _ = request()
            await pause(2); _ = list()
            await pause(600)
        case "start":
            _ = request()
            await pause(2); _ = list()
        case "update":
            guard let a = list().first else { log("nothing to update"); return }
            let p = args.count > 2 ? State.Phase(rawValue: args[2]) ?? .uploading : .uploading
            await a.update(content(p, args.count > 3 ? Int(args[3]) ?? 200 : 200)); await pause(1); _ = list()
        case "end":
            for a in list() { await a.end(content(.safe, 311), dismissalPolicy: .immediate) }
            await pause(1); _ = list()
        default:
            _ = list()
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        if mode == "idle" {
            log("idle launch, windows=\(NSApp.windows.count)")
            Task { @MainActor in try? await Task.sleep(for: .seconds(120)); log("idle exit"); exit(0) }
        } else { go() }
    }
    func go() {
        Task { @MainActor in
            await Spike.run()
            log("done")
            exit(0)
        }
    }
}

log("launched argv=\(CommandLine.arguments.dropFirst().joined(separator: " "))")
if ["idle", "run", "hold", "quickstart"].contains(mode) || label.contains("-A") {
    let app = NSApplication.shared
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(Bundle.main.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true ? .accessory : .regular)
    app.run()
} else {
    // Short-lived CLI run, like the importer's notify calls: no NSApplication.
    Delegate().go()
    dispatchMain()
}
