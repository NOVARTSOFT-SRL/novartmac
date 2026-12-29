import SwiftUI
import SyncEngine

/// What decides the height of the notes in the island.
struct NoteShape: Equatable {
    var count = 0, lines = 1, pinned = 0

    static let row: CGFloat = 40, gap: CGFloat = 2, visible: CGFloat = 5.5
    static let empty: CGFloat = 74
    static func field(_ lines: Int) -> CGFloat { 20 + CGFloat(lines) * NoteField.lineHeight }
    /// The field, the line under it and the list. Half a row shows that there is more below.
    var height: CGFloat {
        10 + Self.field(lines) + 8 + 18 + 6 + (count == 0 ? Self.empty : min(CGFloat(count), Self.visible) * (Self.row + Self.gap)) + 10
    }
    static let tallest = NoteShape(count: .max, lines: NoteStore.maxLines).height

    /// Pinned notes on the home page: one takes the whole row, more stand two by two.
    static let tile: CGFloat = 40, tiles = 4
    static func home(_ pinned: Int) -> CGFloat { pinned == 0 ? 0 : CGFloat((min(pinned, tiles) + 1) / 2) * (tile + GaugeRow.gap) - GaugeRow.gap }
}

/// Today the hour, then the day.
private func noteTime(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
    return date.formatted(sameYear ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
}

private struct DoneButton: View {
    let note: Note
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: note.done ? "checkmark.circle.fill" : hovering ? "checkmark.circle" : "circle")
                .font(.system(size: 16)).foregroundStyle(note.done ? AnyShapeStyle(.green) : AnyShapeStyle(Color.yellow.opacity(hovering ? 1 : 0.85)))
                .contentTransition(.symbolEffect(.replace)).frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .help(note.done ? "Mark as not done" : "Mark as done").accessibilityLabel(note.done ? "Mark as not done" : "Mark as done")
    }
}

// MARK: - Island

/// The Notes tab: write at the top, the list below.
struct NoteTab: View {
    @EnvironmentObject var notes: NoteStore
    /// The keys that write a note from any app.
    let shortcut: String?
    let onFocus: () -> Void
    let onArrow: (NSEvent) -> Void
    let onReturn: () -> Void
    let onEscape: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            field.padding(.bottom, 8)
            line.frame(height: 18).padding(.bottom, 6)
            if notes.list.notes.isEmpty { empty } else { list }
        }
        .padding(.horizontal, 14).padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
    }

    private var field: some View {
        let editing = notes.editing != nil, shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(alignment: .top, spacing: 9) {
            Image(systemName: editing ? "pencil" : "square.and.pencil").font(.system(size: 13, weight: .medium)).foregroundStyle(.yellow).frame(width: 18, height: 16)
            ZStack(alignment: .topLeading) {
                if notes.text.isEmpty { Text("Write a note…").font(.system(size: 13)).foregroundStyle(.white.opacity(0.4)).allowsHitTesting(false).accessibilityHidden(true) }
                NoteField(notes: notes, color: .white, isIsland: true, onFocus: { on in
                    notes.focused = on
                    if on { onFocus() }
                }, onArrow: onArrow, onLines: { if notes.lines != $0 { notes.lines = $0 } }, onReturn: onReturn, onEscape: onEscape).padding(.horizontal, -NoteField.padding)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(height: NoteShape.field(notes.lines))
        .background(.white.opacity(notes.focused ? 0.13 : 0.09), in: shape)
        .overlay(shape.strokeBorder(.yellow.opacity(editing ? 0.8 : notes.focused ? 0.35 : 0), lineWidth: 1))
    }

    /// Says what the keys do while writing, otherwise what is in the list.
    private var line: some View {
        HStack(spacing: 10) {
            if let problem = notes.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(problem)
            } else if notes.editing != nil {
                Text("↩ to save the change, esc to leave it as it was")
            } else if notes.list.canUndo {
                Text(notes.list.removedCount == 1 ? "Note deleted" : "\(notes.list.removedCount) notes deleted")
            } else if notes.focused {
                Text(notes.text.isEmpty ? "esc to close" : "↩ to save, ⇧↩ for a new line, esc keeps it for later")
            } else if !notes.list.notes.isEmpty {
                Text("Click a note to copy it")
            }
            Spacer(minLength: 0)
            if notes.list.canUndo { Button("Undo") { notes.undo() }.foregroundStyle(.yellow) }
            else if notes.list.hasDone { Button("Clear Done") { notes.clearDone() }.foregroundStyle(.white.opacity(0.7)) }
        }
        .buttonStyle(.plain).lineLimit(1).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5)).padding(.horizontal, 8)
    }

    private var empty: some View {
        VStack(spacing: 3) {
            Text("No Notes Yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            Text(shortcut.map { "Press \($0) in any app to write one. Notes stay on this Mac." } ?? "Notes stay on this Mac.").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
        }
        .frame(maxWidth: .infinity).frame(height: NoteShape.empty)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: NoteShape.gap) {
                ForEach(notes.list.ordered) { NoteRow(note: $0).transition(.opacity) }
            }
            .padding(.bottom, 10)
        }
        .scrollIndicators(.never)
        // Rows fade out at the bottom edge instead of being cut.
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
    }
}

private struct NoteRow: View {
    @EnvironmentObject var notes: NoteStore
    @EnvironmentObject var clipboard: ClipboardMonitor
    let note: Note
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            DoneButton(note: note) { notes.toggleDone(note) }
            NoteText(note: note)
            Spacer(minLength: 4)
            if notes.copied == note.id { CopiedLabel() }
            else if hovering {
                HStack(spacing: 0) {
                    button(note.pinned ? "pin.slash" : "pin", note.pinned ? "Remove from Home" : "Pin to Home") { notes.togglePin(note) }
                    button("pencil", "Edit") { notes.edit(note) }
                    button("trash", "Delete") { notes.remove(note) }
                }
            } else {
                if note.pinned { Image(systemName: "pin.fill").font(.system(size: 9.5)).foregroundStyle(.yellow.opacity(note.done ? 0.4 : 0.9)).accessibilityLabel("Pinned") }
                Text(noteTime(note.created)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.white.opacity(0.45)).padding(.trailing, 6)
            }
        }
        .padding(.horizontal, 4).frame(height: NoteShape.row)
        .background(.white.opacity(notes.editing == note.id ? 0.16 : hovering ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { copy() }
        .help(String(note.text.prefix(600)))
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Copy") { copy() }
    }

    private func copy() {
        clipboard.copy(note.text)
        notes.markCopied(note)
    }
    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 28, height: 30).contentShape(Rectangle()) }
            .buttonStyle(.plain).foregroundStyle(.white.opacity(0.75)).help(title).accessibilityLabel(title)
    }
}

private struct NoteText: View {
    let note: Note
    var body: some View {
        // Two lines at most; there is no need to lay out a whole page for them.
        Text(note.text.prefix(400)).font(.system(size: 12, weight: .medium)).lineLimit(2).strikethrough(note.done, color: .white.opacity(0.4))
            .foregroundStyle(.white.opacity(note.done ? 0.45 : 1)).multilineTextAlignment(.leading)
    }
}

private struct CopiedLabel: View {
    var body: some View {
        Label("Copied", systemImage: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.green).padding(.trailing, 6).transition(.opacity)
    }
}

/// Pinned notes on the home page. A click copies one, the circle marks it as done.
struct NoteTiles: View {
    @EnvironmentObject var notes: NoteStore
    @EnvironmentObject var clipboard: ClipboardMonitor
    let open: () -> Void

    var body: some View {
        let pinned = notes.list.pinned, more = pinned.count > NoteShape.tiles, shown = pinned.prefix(more ? NoteShape.tiles - 1 : NoteShape.tiles)
        let column = GridItem(.flexible(), spacing: GaugeRow.gap)
        LazyVGrid(columns: pinned.count == 1 ? [column] : [column, column], spacing: GaugeRow.gap) {
            ForEach(shown) { note in tile(note).transition(.opacity) }
            if more {
                Button(action: open) { Text("\(pinned.count - shown.count) more pinned").font(.system(size: 12, weight: .medium)).foregroundStyle(.white.opacity(0.75)).frame(maxWidth: .infinity, maxHeight: .infinity) }
                    .buttonStyle(TileStyle(tint: nil, radius: 13)).frame(height: NoteShape.tile)
            }
        }
    }

    private func tile(_ note: Note) -> some View {
        Button {
            clipboard.copy(note.text)
            notes.markCopied(note)
        } label: {
            HStack(spacing: 6) {
                Color.clear.frame(width: 30)
                NoteText(note: note)
                Spacer(minLength: 0)
                if notes.copied == note.id { CopiedLabel() }
            }
            .padding(.leading, 5).padding(.trailing, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(TileStyle(tint: .yellow, radius: 13))
        .overlay(alignment: .leading) { DoneButton(note: note) { notes.toggleDone(note) }.padding(.leading, 5) }
        .frame(height: NoteShape.tile)
        .help(String(note.text.prefix(600))).accessibilityHint("Copies the note")
    }
}

// MARK: - Settings

struct NotesPane: View {
    @EnvironmentObject var notes: NoteStore
    @EnvironmentObject var shortcuts: Shortcuts
    @EnvironmentObject var appearance: Appearance
    @State private var lines = 1

    var body: some View {
        let keys = shortcuts[.note]?.symbols.joined(separator: " ")
        Form {
            Section {
                HStack(alignment: lines == 1 ? .center : .bottom, spacing: 10) {
                    ZStack(alignment: .topLeading) {
                        if notes.text.isEmpty { Text("Write a note…").foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true) }
                        NoteField(notes: notes, onLines: { lines = $0 }, onReturn: { notes.submit() }, onEscape: { notes.stopEditing() }).padding(.horizontal, -NoteField.padding)
                    }
                    .frame(height: CGFloat(lines) * NoteField.lineHeight)
                    if notes.editing != nil { Button("Cancel") { notes.stopEditing() } }
                    Button(notes.editing == nil ? "Add" : "Save") { notes.submit() }.disabled(notes.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } footer: {
                if let problem = notes.problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
                else { Footnote(LocalizedStringKey("Press **↩** to save and **⇧ ↩** for a new line." + (keys.map { appearance.showsIsland ? " In any other app, **\($0)** opens the same field under the notch." : " **\($0)** opens this page from any app." } ?? ""))) }
            }
            Section {
                if notes.list.notes.isEmpty { Text("No notes yet.").foregroundStyle(.secondary) }
                ForEach(notes.list.ordered) { row($0) }
            } header: {
                HStack {
                    Text("Notes")
                    Spacer()
                    if notes.list.canUndo { Button("Undo Delete") { notes.undo() } }
                    else if notes.list.hasDone { Button("Clear Done") { notes.clearDone() } }
                }
                .controlSize(.small)
            } footer: {
                Footnote("Pinned notes also show on the first page of the Dynamic Island. Notes stay in a file on this Mac and are not sent anywhere.")
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ note: Note) -> some View {
        HStack(spacing: 8) {
            Toggle("Done", isOn: Binding { note.done } set: { _ in notes.toggleDone(note) }).toggleStyle(.checkbox).labelsHidden()
            Text(note.text).strikethrough(note.done).foregroundStyle(note.done ? .secondary : .primary).lineLimit(6).textSelection(.enabled)
            Spacer(minLength: 8)
            Text(noteTime(note.created)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            Button { notes.togglePin(note) } label: { Image(systemName: note.pinned ? "pin.fill" : "pin") }
                .foregroundStyle(note.pinned ? .yellow : .secondary).help(note.pinned ? "Remove from Home" : "Pin to Home").accessibilityLabel(note.pinned ? "Remove from Home" : "Pin to Home")
            Button { notes.edit(note) } label: { Image(systemName: "pencil") }.foregroundStyle(.secondary).help("Edit").accessibilityLabel("Edit")
            Button { notes.remove(note) } label: { Image(systemName: "trash") }.foregroundStyle(.secondary).help("Delete").accessibilityLabel("Delete")
        }
        .buttonStyle(.borderless)
    }
}
