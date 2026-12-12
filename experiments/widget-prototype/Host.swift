// The app that carries the widget. macOS only lists a widget that ships inside an app.
import AppKit
import WidgetKit

WidgetCenter.shared.reloadAllTimelines()
// --quiet: ask WidgetKit to reload, say what it knows, and leave without a window.
if CommandLine.arguments.contains("--quiet") {
    WidgetCenter.shared.getCurrentConfigurations { result in
        print("configurations: \(result)"); exit(0)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(10))
    exit(1)
}
let alert = NSAlert()
alert.messageText = "Fuji Widget Prototype"
alert.informativeText = "Add the widget from the desktop: right-click, Edit Widgets, search \"Fuji\"."
NSApplication.shared.setActivationPolicy(.regular)
NSApplication.shared.activate()
alert.runModal()
