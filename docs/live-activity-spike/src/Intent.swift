import ActivityKit
import AppIntents
import AppKit

struct StartImportActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Import Activity"
    static let openAppWhenRun = false

    @Parameter(title: "Card name", default: "X100VI (intent)") var cardName: String
    @Parameter(title: "Done", default: 0) var done: Int
    @Parameter(title: "Total", default: 311) var total: Int

    @MainActor func perform() async throws -> some IntentResult {
        log("INTENT perform card=\(cardName) done=\(done) total=\(total) argv=\(CommandLine.arguments.dropFirst().joined(separator: " ")) windows=\(NSApp?.windows.count ?? -1) policy=\(NSApp?.activationPolicy().rawValue ?? -1)")
        for a in Spike.list() { await a.end(nil, dismissalPolicy: .immediate) }
        log("areActivitiesEnabled=\(ActivityAuthorizationInfo().areActivitiesEnabled) frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-") active=\(NSApp?.isActive ?? false)")
        do {
            let state = SpikeAttributes.ContentState(phase: .copying, done: done, total: total)
            let a = try Activity.request(attributes: SpikeAttributes(cardName: cardName), content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            log("INTENT REQUEST OK id=\(a.id) state=\(a.activityState)")
        } catch {
            log("INTENT REQUEST FAILED \(Spike.describe(error))")
            throw error
        }
        return .result()
    }
}

struct SpikeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartImportActivityIntent(), phrases: ["Start \(.applicationName) import"],
                    shortTitle: "Start Import Activity", systemImageName: "sdcard")
    }
}
