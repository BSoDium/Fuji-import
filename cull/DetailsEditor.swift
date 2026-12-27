// Editing a photo's properties in the Details panel: a field per property, a "+" to add more, and one Save that writes
// them all together. Each write makes the cloud drive upload the file again, so nothing is written while typing.
import AppKit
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
        return drafts.filter { $0.key != here && $0.value.folder == folder && !written.contains($0.key) && !$0.value.texts.isEmpty }
            .sorted { $0.key < $1.key }.map(\.value)
    }
    /// Photos and selections with changes that quitting would lose.
    var unsaved: Int { drafts.filter { !written.contains($0.key) && !$0.value.texts.isEmpty }.count }

    func began(_ d: PropertyDraft) { saving = key(d); problem = nil }
    func ended(_ d: PropertyDraft, problem why: String?) {
        saving = nil
        if let why { problem = (key(d), why) } else { written.insert(key(d)) }
    }
    /// The panel shows the files as they are now: a saved draft has done its work.
    func shown(folder: String, ids: [String]) {
        let k = Self.key(folder: folder, ids: ids)
        if written.remove(k) != nil { drafts[k] = nil }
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

enum FieldMetrics {
    static let labelWidth: CGFloat = 84
    static let gap: CGFloat = 8
    static let height: CGFloat = 24
    static let radius: CGFloat = 6
    static let inset: CGFloat = 7
}

/// A label and what is recorded, on the same two columns whether it can be edited or not.
struct DetailLine<Value: View>: View {
    let label: String
    @ViewBuilder let value: Value
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: FieldMetrics.gap) {
            Text(label).foregroundStyle(.secondary).lineLimit(1)
                .frame(width: FieldMetrics.labelWidth, alignment: .leading)
            value.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
    }
}

/// A value that can't be edited: plain text, set where a field's text is.
struct ReadOnlyLine: View {
    let label: String
    let value: String
    var body: some View {
        DetailLine(label: label) {
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, FieldMetrics.inset)
        }
        .frame(minHeight: FieldMetrics.height)
    }
}

/// One property as a field. A changed value has an arrow that takes just that change back.
struct PropertyRow: View {
    let property: PhotoProperty
    @Binding var text: String
    let placeholder: String
    /// The row differs from the file; what the arrow goes back to.
    let changed: Bool
    let revertHelp: String
    let invalid: Bool
    /// Names used before, to pick from.
    var names: [String] = []
    var field: FocusState<PhotoProperty?>.Binding
    let onPick: (String) -> Void
    let onRevert: () -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    private var focused: Bool { field.wrappedValue == property }
    private var complains: Bool { invalid && !focused }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            DetailLine(label: property.label) { box }
            if complains {
                Text(property.hint).font(.caption).foregroundStyle(.red)
                    .padding(.leading, FieldMetrics.labelWidth + FieldMetrics.gap + FieldMetrics.inset)
            }
        }
    }

    private var box: some View {
        let shape = RoundedRectangle(cornerRadius: FieldMetrics.radius, style: .continuous)
        return HStack(spacing: 6) {
            // The placeholder is drawn here: the plain style gives its own the colour of a value.
            TextField(property.title, text: $text, prompt: Text(verbatim: ""))
                .textFieldStyle(.plain).labelsHidden().lineLimit(1)
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(placeholder).foregroundStyle(Color(nsColor: .placeholderTextColor)).lineLimit(1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityValue(text.isEmpty ? placeholder : text)
                .focused(field, equals: property)
                .onSubmit(onSubmit)
                .onKeyPress(.escape) { onCancel(); return .handled }
                .help(text)
            if changed { revert }
            if !names.isEmpty { menu }
        }
        .padding(.horizontal, FieldMetrics.inset)
        .frame(height: FieldMetrics.height)
        .background(shape.fill(focused ? AnyShapeStyle(Color(nsColor: .textBackgroundColor)) : AnyShapeStyle(HierarchicalShapeStyle.quaternary.opacity(0.6))))
        .overlay { if complains { shape.strokeBorder(.red, lineWidth: 1) } }
        // The system's focus ring, which a plain field doesn't draw.
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: FieldMetrics.radius + 3, style: .continuous)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 3).padding(-3)
            }
        }
        .contentShape(shape)
        .onTapGesture { field.wrappedValue = property }
    }

    private var revert: some View {
        Button(action: onRevert) {
            Image(systemName: "arrow.uturn.backward").fontWeight(.medium).foregroundStyle(.tint)
                .frame(height: FieldMetrics.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(revertHelp)
        .accessibilityLabel("Undo change to \(property.title)")
    }

    private var menu: some View {
        Menu {
            ForEach(names, id: \.self) { n in Button(n) { onPick(n) } }
        } label: {
            Image(systemName: "chevron.up.chevron.down").fontWeight(.medium)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(.secondary)
        .help("Names used before")
        .accessibilityLabel("\(property.title) names used before")
    }
}

/// The "+" under the properties: laid out as the action rows are, and it opens the list of properties to add.
struct AddPropertyRow: View {
    let choices: [PhotoProperty]
    @Binding var open: Bool
    let onAdd: (PhotoProperty) -> Void
    @State private var hover = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 14)).frame(width: 20, height: 20)
                Text("Add Property")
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
        .disabled(choices.isEmpty)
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

/// The system's search field, with the arrow keys handed to the list under it.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let onMove: (Int) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = prompt
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        DispatchQueue.main.async { f.window?.makeFirstResponder(f) }
        return f
    }
    func updateNSView(_ f: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        init(_ parent: SearchField) { self.parent = parent }
        func controlTextDidChange(_ n: Notification) {
            if let f = n.object as? NSSearchField { parent.text = f.stringValue }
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

/// The bar at the foot of the panel while something isn't saved: how much, and the two things to do about it.
struct SaveBar: View {
    let line: String
    var problem: String?
    let saving: Bool
    let canSave: Bool
    let onRevert: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem {
                Text(problem).font(.subheadline).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Text(line).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if saving { ProgressView().controlSize(.small) }
                Button("Revert", action: onRevert).disabled(saving).focusable(false)
                Button("Save", action: onSave).buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(saving || !canSave).focusable(false)
                    .help("Write the changes into the JPEG (⌘S). The picture isn't re-encoded, and ⌘Z undoes it.")
            }
            .fixedSize(horizontal: false, vertical: true)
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
        padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.bar)
            .overlay(alignment: .top) { Divider() }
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
    @State private var cameras: [String] = []
    @State private var lenses: [String] = []
    @FocusState private var field: PhotoProperty?

    private var draft: PropertyDraft { drafts[details.folder, details.ids] }
    private func edit(_ change: (inout PropertyDraft) -> Void) {
        var d = draft
        change(&d)
        drafts[details.folder, details.ids] = d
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
                AddPropertyRow(choices: PhotoProperty.allCases.filter { !isListed($0) }, open: $picking, onAdd: add)
                    .padding(.vertical, -6)
                Divider().opacity(0.5)
            }
        }
        .onAppear(perform: loadNames)
        .onChange(of: field) { old, new in moved(from: old, to: new) }
        .onChange(of: picking) { _, _ in model.textEditing = field != nil || picking }
        .onChange(of: details.ids) { _, _ in field = nil; picking = false }
        .onChange(of: drafts.saving) { _, now in if now == nil { loadNames() } }
        .onChange(of: model.endEditing) { _, _ in finish() }
        .onDisappear { model.textEditing = false }
        .onReceive(NotificationCenter.default.publisher(for: SelfSnapshot.editor)) { n in snapshot(n.object as? String ?? "") }
    }

    private func section(_ g: PhotoProperty.Group, _ rows: [PhotoProperty], _ fixed: [DetailRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(g.rawValue).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .padding(.bottom, 1)
            ForEach(rows) { p in
                if details.editable { row(p) } else { ReadOnlyLine(label: p.label, value: details.recorded.text(p)) }
            }
            ForEach(fixed) { r in ReadOnlyLine(label: r.label, value: r.value) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ p: PhotoProperty) -> some View {
        let d = draft, recorded = details.recorded
        let was = recorded.values[p] == .several ? "the different values" : recorded.values[p] == nil ? "none" : "“\(recorded.text(p))”"
        return PropertyRow(
            property: p,
            text: Binding(get: { d.texts[p] ?? recorded.text(p) },
                          set: { t in if t != (draft.texts[p] ?? recorded.text(p)) { edit { $0.type(t, for: p, recorded: recorded) } } }),
            placeholder: recorded.values[p] == .several && d.texts[p] == nil ? "Multiple values" : "None",
            changed: d.texts[p] != nil || d.added.contains(p),
            revertHelp: d.added.contains(p) ? "Take this row away" : "Back to \(was)",
            invalid: d.isInvalid(p),
            names: p == .model ? cameras : p == .lens ? lenses : [],
            field: $field,
            onPick: { pick($0, for: p) },
            onRevert: { if field == p { finish() }; edit { $0.revert(p) } },
            onSubmit: finish,
            onCancel: { cancel(p) })
        .disabled(drafts.saving != nil)
    }

    private func loadNames() { cameras = CameraList.standard.load(); lenses = CameraList.lenses.load() }

    /// A camera is picked by its whole name ("Kodak Charmera"): it fills in both Make and Model.
    private func pick(_ name: String, for p: PhotoProperty) {
        let recorded = details.recorded
        edit { d in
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
        edit { $0.add(p) }
        // Once the list has closed and the keyboard is back in this window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { field = p }
    }

    private func moved(from old: PhotoProperty?, to new: PhotoProperty?) {
        if let old { edit { $0.tidy(old, recorded: details.recorded) } }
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
        if how != "add" {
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
