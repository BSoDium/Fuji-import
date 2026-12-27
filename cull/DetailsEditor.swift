// A photo's properties in the Details panel: plain text, and with Edit a field per property, a "+" to add more, and one
// Save that writes them all together. Each write makes the cloud drive upload the file again, so nothing is written while typing.
import AppKit
import MapKit
import SwiftUI

/// The changes not saved yet. Kept per photo (or per selection), so looking at another photo loses nothing. An object
/// of its own: typing redraws the panel, not the grid.
@MainActor
final class DetailDrafts: ObservableObject {
    @Published private var drafts: [String: PropertyDraft] = [:]
    /// Drafts that are in the files now, shown until the panel has read the files again.
    private var written: Set<String> = []
    @Published private(set) var saving: String?
    /// Why the last save left something unwritten.
    @Published private(set) var problem: (key: String, text: String)?

    /// Photos and selections whose details are being edited, rather than only shown.
    @Published private var editing: Set<String> = []
    /// The draft of the photo shown before each change to it, newest last, for ⌘Z.
    private var history: [(draft: PropertyDraft, editing: Bool)] = []

    nonisolated static func key(folder: String, ids: [String]) -> String { ([folder] + ids.sorted()).joined(separator: "\n") }
    private func key(_ d: PropertyDraft) -> String { Self.key(folder: d.folder, ids: d.ids) }

    subscript(folder: String, ids: [String]) -> PropertyDraft {
        get { drafts[Self.key(folder: folder, ids: ids)] ?? PropertyDraft(folder: folder, ids: ids) }
        set {
            let k = key(newValue), value = newValue.isEmpty ? nil : newValue
            guard drafts[k] != value else { return }
            written.remove(k)
            if problem?.key == k { problem = nil }
            drafts[k] = value
        }
    }

    /// Changes waiting elsewhere than on the photos shown.
    func others(than folder: String, ids: [String]) -> [PropertyDraft] {
        let here = Self.key(folder: folder, ids: ids)
        return drafts.filter { $0.key != here && $0.value.folder == folder && !written.contains($0.key) && $0.value.hasEdits }
            .sorted { $0.key < $1.key }.map(\.value)
    }
    /// Photos and selections with changes that quitting would lose.
    var unsaved: Int { drafts.filter { !written.contains($0.key) && $0.value.hasEdits }.count }

    func isEditing(_ d: EditableDetails) -> Bool { editing.contains(Self.key(folder: d.folder, ids: d.ids)) }
    func beginEditing(_ d: EditableDetails) { editing.insert(Self.key(folder: d.folder, ids: d.ids)) }
    /// Cancel: what was typed goes, and the details are plain text again.
    func discard(_ d: EditableDetails) {
        let k = Self.key(folder: d.folder, ids: d.ids)
        drafts[k] = nil
        editing.remove(k)
        if problem?.key == k { problem = nil }
    }
    /// Another photo is shown: one left with nothing to save is no longer being edited.
    func left(_ folder: String, _ ids: [String]) {
        history = []
        let k = Self.key(folder: folder, ids: ids)
        guard drafts[k]?.hasEdits != true else { return }
        if drafts[k] != nil { drafts[k] = nil }
        if editing.contains(k) { editing.remove(k) }
    }

    /// Call with the draft as it is, before changing it.
    func remember(_ d: PropertyDraft) { if history.last?.draft != d { history.append((d, editing.contains(key(d)))) } }
    var canUndo: Bool { !history.isEmpty }
    func undo() {
        guard saving == nil, let (d, wasEditing) = history.popLast() else { return }
        if wasEditing { editing.insert(key(d)) }      // Cancel had ended it
        self[d.folder, d.ids] = d
    }

    func began(_ d: PropertyDraft) { saving = key(d); problem = nil; history = [] }
    func ended(_ d: PropertyDraft, problem why: String?) {
        saving = nil
        if let why { problem = (key(d), why) } else { written.insert(key(d)) }
    }
    /// The panel shows the files as they are now: a saved draft has done its work.
    func shown(folder: String, ids: [String]) {
        let k = Self.key(folder: folder, ids: ids)
        if written.remove(k) != nil { drafts[k] = nil; editing.remove(k) }
    }
}

/// Whether the keyboard is in a text field, where letters are text and not marks. Asked of the window itself, so no
/// state can go stale and let an "x" typed in a name mark a photo.
@MainActor
enum TextEditing {
    static var active: Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        return editor.isEditable
    }
    /// Something typed in the field can be taken back.
    static var canUndo: Bool { (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager?.canUndo ?? false }
    /// A menu command that means something else in a text field.
    static func send(_ action: String) { NSApp.sendAction(Selector((action)), to: nil, from: nil) }
}

/// What the panel shows for the selected photos.
struct EditableDetails: Equatable, Sendable {
    var folder = ""
    var ids: [String] = []
    var recorded = SharedProperties()
    /// No JPEG to write to: the values are shown, not edited.
    var editable = false

    /// Reads the tags of each photo's JPEG, or of a lone photo's RAW. Files that are only in the cloud are left out:
    /// nothing is downloaded for this.
    static func load(_ photos: [Photo], folder: String) -> EditableDetails {
        let all = photos.compactMap { p -> [PhotoProperty: PropertyValue]? in
            guard let url = p.jpeg ?? (photos.count == 1 ? p.raw : nil), FullImages.isLocal(url) else { return nil }
            return ExifTags.read(url)?.values
        }
        return EditableDetails(folder: folder, ids: photos.map(\.id), recorded: .of(all),
                               editable: !all.isEmpty && photos.contains { $0.jpeg != nil })
    }
}

/// The panel's rows: the label at the leading edge and the value at the trailing one, 7 pt apart. None of this depends on
/// whether the details are being edited, so nothing moves when that starts: a field is the same text, in the same place.
enum RowMetrics {
    static let spacing: CGFloat = 7
    /// Holds the label, and the delete button while editing.
    static let labelWidth: CGFloat = 86
    static let gap: CGFloat = 8
    /// How far the box behind a group reaches past its rows; the action rows reach as far.
    static let boxInset: CGFloat = 8
    static let boxOverhang: CGFloat = 5
}

/// One property: plain text, a field, or a value that Save will delete.
struct PropertyRow: View {
    enum Look { case text, field, removed }
    let property: PhotoProperty
    let look: Look
    @Binding var text: String
    /// The photos have different values.
    let several: Bool
    /// A row that is always listed and has nothing in it: it invites a click.
    let invites: Bool
    let invalid: Bool
    /// Names used before, to pick from.
    var names: [String] = []
    var field: FocusState<PhotoProperty?>.Binding
    /// nil: there is nothing to delete.
    var onRemove: (() -> Void)?
    var removeHelp = ""
    let onRestore: () -> Void
    let onPick: (String) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    private var focused: Bool { field.wrappedValue == property }
    private var complains: Bool { invalid && !focused }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: RowMetrics.gap) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(property.label).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if look == .removed {
                        RowButton(symbol: "arrow.uturn.backward", tint: .accentColor, help: "Keep \(property.title)", action: onRestore)
                    } else if let onRemove {
                        RowButton(symbol: "minus.circle", tint: nil, help: removeHelp, action: onRemove)
                            .accessibilityLabel("Delete \(property.title)")
                    }
                }
                .frame(width: RowMetrics.labelWidth)
                value.frame(maxWidth: .infinity, alignment: .trailing)
            }
            if complains {
                Text(property.hint).font(.caption).foregroundStyle(.red).multilineTextAlignment(.trailing)
            }
        }
        .font(.subheadline)
        .contentShape(Rectangle())
        .onTapGesture { if look == .field { field.wrappedValue = property } }
    }

    @ViewBuilder private var value: some View {
        switch look {
        case .text:
            Group { if several { Text("Multiple values").foregroundStyle(.secondary) } else { withUnit } }
                .multilineTextAlignment(.trailing).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .removed:
            Text(several ? "Multiple values" : property.unit.before + text + (property.unit.after.isEmpty ? "" : " " + property.unit.after))
                .strikethrough().foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("\(several ? "Multiple values" : text), will be deleted")
        case .field: input
        }
    }

    /// The unit is quieter than the number, as text and as a field alike.
    private var withUnit: Text {
        let u = property.unit
        return Text(u.before).foregroundStyle(.secondary) + Text(text) + Text(u.after.isEmpty ? "" : " " + u.after).foregroundStyle(.secondary)
    }

    /// Long names and descriptions wrap in the field as they do as text.
    private var wraps: Bool { [.lens, .artist, .copyright, .caption].contains(property) }

    private var input: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if !names.isEmpty { menu }
            // The placeholder is drawn here: the plain style gives its own the colour of a value.
            TextField(property.title, text: $text, prompt: Text(verbatim: ""), axis: wraps ? .vertical : .horizontal)
                .textFieldStyle(.plain).labelsHidden().lineLimit(wraps ? 1...5 : 1...1)
                .multilineTextAlignment(.trailing)
                .overlay(alignment: .trailing) { hint }
                .accessibilityValue(text.isEmpty ? (several ? "Multiple values" : "None") : text + " " + property.unit.after)
                .focused(field, equals: property)
                .onSubmit(onSubmit)
                .onKeyPress(.return) { onSubmit(); return .handled }
                .onKeyPress(.escape) { onCancel(); return .handled }
            if !property.unit.after.isEmpty, !several || !text.isEmpty {
                Text(" " + property.unit.after).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(complains ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        .background {
            if focused {
                let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                shape.fill(Color(nsColor: .textBackgroundColor))
                    // The system's focus ring, which a plain field doesn't draw.
                    .background(shape.inset(by: -3).fill(Color(nsColor: .keyboardFocusIndicatorColor)))
                    .padding(.horizontal, -5).padding(.vertical, -2.5)
            }
        }
    }

    /// The ƒ/ just before the number, or what an empty field says.
    @ViewBuilder private var hint: some View {
        let before = Text(property.unit.before).foregroundStyle(.secondary)
        if !text.isEmpty {
            if !property.unit.before.isEmpty {
                HStack(spacing: 0) { before; Text(text).hidden() }.lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
            }
        } else if several {
            Text("Multiple values").foregroundStyle(Color(nsColor: .placeholderTextColor)).lineLimit(1)
                .allowsHitTesting(false).accessibilityHidden(true)
        } else if invites && !focused {
            Text("Add").foregroundStyle(Color.accentColor).allowsHitTesting(false).accessibilityHidden(true)
        } else {
            HStack(spacing: 0) { before; Text(property.example).foregroundStyle(Color(nsColor: .placeholderTextColor)) }
                .lineLimit(1).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    /// Before the text and not after it: a value stays where it is when it becomes a field.
    private var menu: some View {
        Menu {
            ForEach(names, id: \.self) { n in Button(n) { onPick(n) } }
        } label: {
            Image(systemName: "chevron.up.chevron.down").imageScale(.small).fontWeight(.medium)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(.secondary)
        .help("Names used before")
        .accessibilityLabel("\(property.title) names used before")
    }
}

/// The small button at the end of a label. It takes no height of its own, so a row is as tall with it as without.
private struct RowButton: View {
    let symbol: String
    /// nil: quiet, and red under the pointer.
    let tint: Color?
    let help: String
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).fontWeight(.medium)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? (hover ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)))
                .frame(width: 14).contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hover = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A fact that can't be edited. Quieter while the rows around it can.
struct FactRow: View {
    let label: String
    let value: String
    let dim: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 0)
            // The value takes all the width the label leaves, and wraps rather than truncates.
            Text(value).foregroundStyle(dim ? .secondary : .primary).multilineTextAlignment(.trailing).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
        }
        .font(.subheadline)
    }
}

/// Where the photo was taken, drawn by Apple Maps. A picture and not a live map: it never catches a scroll through the
/// panel. Needs a connection; without one there is no map, and the coordinates above it say it all.
struct LocationMap: View {
    let latitude: Double
    let longitude: Double
    @Environment(\.colorScheme) private var scheme
    @State private var image: NSImage?
    @State private var failed = false
    @State private var width: CGFloat = 0
    private static let height: CGFloat = 120
    private static let cache = NSCache<NSString, NSImage>()

    private var center: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    private var key: String { String(format: "%.5f,%.5f,%.0f,%@", latitude, longitude, width, scheme == .dark ? "dark" : "light") }

    var body: some View {
        if !failed {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            Button(action: open) {
                Rectangle().fill(.quaternary.opacity(0.6))
                    .frame(maxWidth: .infinity).frame(height: Self.height)
                    .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
                    .overlay {
                        if image != nil {
                            Circle().fill(.red).overlay(Circle().strokeBorder(.white, lineWidth: 2))
                                .frame(width: 14, height: 14).shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        }
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 1))
                    .contentShape(shape)
            }
            .buttonStyle(.plain).focusable(false)
            .help("Open in Maps")
            .accessibilityLabel("Map of where the photo was taken. Opens Maps.")
            .background(GeometryReader { g in
                Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { _, w in width = w }
            })
            .task(id: key) { await draw() }
        }
    }

    private func draw() async {
        guard width > 0 else { return }
        if let known = Self.cache.object(forKey: key as NSString) { image = known; return }
        // A new place, a resize or arrow keys held down: only what stays is asked for.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let o = MKMapSnapshotter.Options()
        o.region = MKCoordinateRegion(center: center, latitudinalMeters: 1500, longitudinalMeters: 1500)
        o.size = CGSize(width: width, height: Self.height)
        o.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let wanted = key
        do {
            let drawn = try await MKMapSnapshotter(options: o).start().image
            Self.cache.setObject(drawn, forKey: wanted as NSString)
            if wanted == key { image = drawn }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }

    private func open() {
        var c = URLComponents(string: "https://maps.apple.com/")!
        let at = String(format: "%.6f,%.6f", latitude, longitude)
        c.queryItems = [URLQueryItem(name: "ll", value: at), URLQueryItem(name: "q", value: at)]
        if let url = c.url, let maps = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Maps") {
            NSWorkspace.shared.open([url], withApplicationAt: maps, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// The row under the properties: Edit Properties, and while editing Add Property in its place. Laid out as the action rows.
struct EditPropertiesRow: View {
    let editing: Bool
    let choices: [PhotoProperty]
    @Binding var open: Bool
    let onEdit: () -> Void
    let onAdd: (PhotoProperty) -> Void
    @State private var hover = false

    var body: some View {
        Button { if editing { open = true } else { onEdit() } } label: {
            HStack(spacing: 8) {
                Image(systemName: editing ? "plus" : "pencil").font(.system(size: 14)).frame(width: 20, height: 20)
                    .contentTransition(.symbolEffect(.replace))
                Text(editing ? "Add Property" : "Edit Properties")
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .padding(.horizontal, ActionRow.inset).padding(.vertical, 3)
            .frame(minHeight: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hover || open ? Color.primary.opacity(0.08) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hover = $0 }
        .padding(.horizontal, -ActionRow.inset)
        .disabled(editing && choices.isEmpty)
        .help(editing ? "Add a detail the photo doesn't have" : "Change, add or delete details")
        .popover(isPresented: $open, arrowEdge: .leading) {
            PropertyPicker(choices: choices) { p in open = false; onAdd(p) } onCancel: { open = false }
        }
    }
}

/// The searchable list of properties a photo doesn't have yet. ↑ ↓ move, Return adds, Esc closes.
struct PropertyPicker: View {
    let choices: [PhotoProperty]
    let onAdd: (PhotoProperty) -> Void
    let onCancel: () -> Void
    @State private var query = ""
    @State private var current: PhotoProperty?

    private var found: [PhotoProperty] { choices.filter { $0.found(by: query) } }

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $query, prompt: "Search", onMove: move, onSubmit: { if let p = current { onAdd(p) } }, onCancel: onCancel)
                .padding(10)
            if found.isEmpty {
                Text("No Matches").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 24)
            } else {
                list
            }
        }
        .frame(width: 230)
        .onAppear { current = found.first }
        .onChange(of: query) { _, _ in current = found.first }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(PhotoProperty.Group.allCases) { g in
                        let rows = found.filter { $0.group == g }
                        if !rows.isEmpty {
                            Text(g.rawValue).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 8).padding(.top, g == found.first?.group ? 0 : 8).padding(.bottom, 2)
                            ForEach(rows) { p in row(p).id(p) }
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 10)
            }
            .frame(height: height)
            .onChange(of: current) { _, p in if let p { proxy.scrollTo(p) } }
        }
    }

    /// As tall as what was found, up to a list that still fits beside a small window.
    private var height: CGFloat {
        let groups = Set(found.map(\.group)).count
        return min(440, CGFloat(found.count) * 24 + CGFloat(groups) * 16 + CGFloat(max(0, groups - 1)) * 8 + 10)
    }

    private func row(_ p: PhotoProperty) -> some View {
        let on = p == current
        return Button { onAdd(p) } label: {
            Text(p.title).font(.body).lineLimit(1)
                .foregroundStyle(on ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Color.accentColor : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { if $0 { current = p } }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func move(_ by: Int) {
        let all = found
        guard !all.isEmpty else { return }
        let i = current.flatMap { all.firstIndex(of: $0) } ?? 0
        current = all[max(0, min(all.count - 1, i + by))]
    }
}

/// A search field with the arrow keys handed to the list under it. The magnifier is the plain SF Symbol: NSSearchField
/// scales its own to whole pixels, which makes it wider than tall in a popover.
struct SearchField: View {
    @Binding var text: String
    let prompt: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").font(.system(size: 13)).foregroundStyle(.secondary)
                .fixedSize().accessibilityHidden(true)
            SearchText(text: $text, prompt: prompt, onMove: onMove, onSubmit: onSubmit, onCancel: onCancel)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.secondary).contentShape(Rectangle())
                }
                .buttonStyle(.plain).focusable(false).accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(Capsule().fill(.quaternary.opacity(0.6)))
        .overlay(Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 1))
    }
}

private struct SearchText: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: NSFont.systemFontSize)
        f.cell?.isScrollable = true
        f.placeholderString = prompt
        f.setAccessibilitySubrole(.searchField)
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }
    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchText
        init(_ parent: SearchText) { self.parent = parent }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSTextField { parent.text = f.stringValue }
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1)
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1)
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}

/// At the foot of the panel while details are edited: the two ways out, as wide as each other. Save says how much it writes.
struct SaveBar: View {
    let changes: Int
    let photos: Int
    var problem: String?
    let saving: Bool
    let canSave: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    private var title: String {
        saving ? "Saving…" : changes == 0 ? "Save" : changes == 1 ? "Save 1 Change" : "Save \(changes) Changes"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem {
                Text(problem).font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if photos > 1 {
                Text("Changes go to all \(photos.formatted()) photos.").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(spacing: 8) {
                Button(action: onCancel) { Text("Cancel").frame(maxWidth: .infinity) }
                    .disabled(saving).focusable(false)
                Button(action: onSave) { Text(title).monospacedDigit().lineLimit(1).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(saving || !canSave).focusable(false)
                    .help("Write the changes into the JPEG (⌘S). The picture isn't re-encoded, and ⌘Z undoes it.")
            }
            .controlSize(.large)
        }
        .panelBar()
    }
}

/// On a photo with no changes of its own, while others have some: where they are.
struct UnsavedElsewhereBar: View {
    let line: String
    let onShow: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            Spacer(minLength: 0)
            Button("Show", action: onShow).focusable(false)
        }
        .panelBar()
    }
}

private extension View {
    func panelBar() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .overlay(alignment: .top) { Divider().opacity(0.5) }
    }
}

/// The properties of the selected photos, by group. The rows that can't be edited (size, focus point) sit in the group
/// they belong to.
struct PropertyEditor: View {
    @EnvironmentObject var model: CullModel
    @ObservedObject var drafts: DetailDrafts
    let details: EditableDetails
    let readOnly: [DetailSection]
    @State private var picking = false
    @State private var beforeEdit = ""
    /// The draft when the field was entered: what ⌘Z goes back to once it is left.
    @State private var started: PropertyDraft?
    @State private var cameras: [String] = []
    @State private var lenses: [String] = []
    @FocusState private var field: PhotoProperty?

    private var draft: PropertyDraft { drafts[details.folder, details.ids] }
    private func edit(_ change: (inout PropertyDraft) -> Void) {
        var d = draft
        change(&d)
        drafts[details.folder, details.ids] = d
    }
    /// A change made in one go, which ⌘Z takes back in one go.
    private func step(_ change: (inout PropertyDraft) -> Void) {
        drafts.remember(draft)
        edit(change)
        model.draftUndo = true
    }

    private var editing: Bool { details.editable && drafts.isEditing(details) }
    /// Outside Edit, only the camera's names can be typed, and only where the photo has none.
    private func isField(_ p: PhotoProperty) -> Bool {
        editing || (details.editable && ((p.isDefault && details.recorded.values[p] == nil) || draft.texts[p] != nil || draft.added.contains(p)))
    }

    private func isListed(_ p: PhotoProperty) -> Bool {
        details.recorded.values[p] != nil || (details.editable && (p.isDefault || draft.added.contains(p) || draft.texts[p] != nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(PhotoProperty.Group.allCases) { g in
                let rows = PhotoProperty.allCases.filter { $0.group == g && isListed($0) }
                let fixed = readOnly.first { $0.title == g.rawValue }?.rows ?? []
                if !rows.isEmpty || !fixed.isEmpty {
                    section(g, rows, fixed)
                    Divider().opacity(0.5)
                }
            }
            if details.editable {
                EditPropertiesRow(editing: editing, choices: PhotoProperty.allCases.filter { !isListed($0) }, open: $picking,
                                  onEdit: { drafts.beginEditing(details) }, onAdd: add)
                    .padding(.vertical, -7)
                Divider().opacity(0.5)
            }
        }
        .animation(.smooth(duration: 0.2), value: editing)
        .onAppear(perform: loadNames)
        .onChange(of: field) { old, new in moved(from: old, to: new) }
        .onChange(of: picking) { _, _ in model.textEditing = field != nil || picking }
        .onChange(of: details.ids) { old, _ in field = nil; picking = false; started = nil; model.draftUndo = false; drafts.left(details.folder, old) }
        .onChange(of: drafts.saving) { _, now in if now == nil { loadNames() } }
        .onChange(of: model.endEditing) { _, _ in finish() }
        .onDisappear { model.textEditing = false; model.draftUndo = false; drafts.left(details.folder, details.ids) }
        .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.editor)) { n in snapshot(n.object as? String ?? "") }
    }

    private func section(_ g: PhotoProperty.Group, _ rows: [PhotoProperty], _ fixed: [DetailRow]) -> some View {
        VStack(alignment: .leading, spacing: RowMetrics.spacing) {
            Text(g.rawValue).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: RowMetrics.spacing) {
                ForEach(rows) { p in
                    row(p).overlay(alignment: .top) { separator(shown: p != rows.first) }
                    if p == .coordinates, let (lat, lon) = place {
                        LocationMap(latitude: lat, longitude: lon).id("\(lat),\(lon)")
                    }
                }
                ForEach(fixed) { r in
                    FactRow(label: r.label, value: r.value, dim: editing)
                        .overlay(alignment: .top) { separator(shown: !rows.isEmpty) }
                }
            }
            // A box behind a group with something to edit, as System Settings has. It reaches past the rows, so they stay
            // where they are.
            .background {
                if editing, !rows.isEmpty {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary.opacity(0.6))
                        .padding(.horizontal, -RowMetrics.boxInset).padding(.vertical, -RowMetrics.boxOverhang)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Between two rows, in the middle of the space that is there anyway.
    @ViewBuilder private func separator(shown: Bool) -> some View {
        if editing, shown { Divider().opacity(0.6).offset(y: -RowMetrics.spacing / 2 - 0.5).transition(.opacity) }
    }

    /// Where the map goes: the place recorded or typed, once the field is left.
    private var place: (Double, Double)? {
        guard !draft.removed.contains(.coordinates) else { return nil }
        var v: PropertyValue?
        if let t = draft.texts[.coordinates], field != .coordinates { v = PhotoProperty.coordinates.parse(t) }
        else if case .one(let r)? = details.recorded.values[.coordinates] { v = r }
        if case let .coordinates(lat, lon)? = v { return (lat, lon) }
        return nil
    }

    private func row(_ p: PhotoProperty) -> some View {
        let d = draft, recorded = details.recorded
        let removed = d.removed.contains(p)
        return PropertyRow(
            property: p,
            look: removed ? .removed : isField(p) ? .field : .text,
            text: Binding(get: { d.texts[p] ?? recorded.text(p) },
                          set: { t in if t != (draft.texts[p] ?? recorded.text(p)) { edit { $0.type(t, for: p, recorded: recorded) } } }),
            several: recorded.values[p] == .several && d.texts[p] == nil,
            invites: p.isDefault && recorded.values[p] == nil,
            invalid: d.isInvalid(p),
            names: p == .model ? cameras : p == .lens ? lenses : [],
            field: $field,
            onRemove: editing && (recorded.values[p] != nil || d.added.contains(p)) ? { if field == p { finish() }; step { $0.remove(p, recorded: recorded) } } : nil,
            removeHelp: d.added.contains(p) ? "Take this row away" : "Delete \(p.title) from the photo when you save",
            onRestore: { step { $0.revert(p) } },
            onPick: { pick($0, for: p) },
            onSubmit: finish,
            onCancel: { cancel(p) })
        .disabled(drafts.saving != nil)
    }

    private func loadNames() { cameras = CameraList.standard.load(); lenses = CameraList.lenses.load() }

    /// A camera is picked by its whole name ("Kodak Charmera"): it fills in both Make and Model.
    private func pick(_ name: String, for p: PhotoProperty) {
        let recorded = details.recorded
        step { d in
            if p == .model {
                let (make, model) = Orientation.split(camera: name)
                d.type(make, for: .make, recorded: recorded)
                d.type(model, for: .model, recorded: recorded)
            } else {
                d.type(name, for: p, recorded: recorded)
            }
        }
        finish()
    }

    private func add(_ p: PhotoProperty) {
        step { $0.add(p) }
        // Once the list has closed and the keyboard is back in this window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { field = p }
    }

    private func moved(from old: PhotoProperty?, to new: PhotoProperty?) {
        if let old {
            edit { $0.tidy(old, recorded: details.recorded) }
            if let s = started, s.folder == draft.folder, s.ids == draft.ids, s.added == draft.added,
               s.texts[old] != draft.texts[old] || s.removed != draft.removed, drafts.saving == nil {
                drafts.remember(s)
                model.draftUndo = true
            }
        }
        started = new == nil ? nil : draft
        if let new { beforeEdit = draft.texts[new] ?? details.recorded.text(new) }
        model.textEditing = new != nil || picking
    }

    /// Return, or a click elsewhere: the text stays, and the keys go back to the photos.
    private func finish() {
        guard field != nil else { return }
        field = nil
        model.focusPhotos &+= 1
    }

    /// Esc: this field as it was when it was entered.
    private func cancel(_ p: PhotoProperty) {
        edit { $0.type(beforeEdit, for: p, recorded: details.recorded) }
        finish()
    }

    /// For the self-snapshots (demo only): the editor in each of its states.
    private func snapshot(_ how: String) {
        guard model.isDemo else { return }
        let recorded = details.recorded
        if ["add", "focus", "invalid", "remove"].contains(how) { drafts.beginEditing(details) }
        if how == "remove" {
            step { $0.remove(.iso, recorded: recorded) }
            step { $0.add(.artist); $0.type("Ann", for: .artist, recorded: recorded) }
        } else if how != "add" {
            edit { d in
                d.type("Kodak", for: .make, recorded: recorded)
                d.type("Charmera", for: .model, recorded: recorded)
            }
        }
        switch how {
        case "add": picking = true
        case "focus": add(.focal); edit { $0.type("6", for: .focal, recorded: recorded) }
        case "invalid":
            edit { $0.add(.shutter); $0.type("1/", for: .shutter, recorded: recorded) }
        case "save": model.saveDetails(draft, recorded: recorded)
        default: break
        }
    }
}

/// While a property is being edited, a click anywhere outside the panel (a photo, the toolbar) ends the edit, as a
/// click elsewhere does in any window; the click itself goes on to where it was meant.
struct ClickOutside: NSViewRepresentable {
    let active: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ v: Watcher, context: Context) { v.action = action; v.watch(active) }
    static func dismantleNSView(_ v: Watcher, coordinator: ()) { v.watch(false) }

    final class Watcher: NSView {
        var action: () -> Void = {}
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        func watch(_ on: Bool) {
            if on, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                    if let self, e.window === self.window, !self.bounds.contains(self.convert(e.locationInWindow, from: nil)) { self.action() }
                    return e
                }
            } else if !on, let m = monitor {
                NSEvent.removeMonitor(m)
                monitor = nil
            }
        }
    }
}
