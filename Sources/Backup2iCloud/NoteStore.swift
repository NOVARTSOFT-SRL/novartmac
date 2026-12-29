import AppKit
import Carbon.HIToolbox
import SwiftUI
import SyncEngine

/// Quick notes. They are kept in one file on this Mac and go nowhere else.
@MainActor
final class NoteStore: ObservableObject {
    @Published private(set) var list = NoteList()
    /// What is in the field: the draft, or the note that is being changed.
    @Published var text = "" { didSet { if text != oldValue { typed() } } }
    @Published private(set) var editing: UUID?
    /// Shows a check mark for a moment.
    @Published private(set) var copied: UUID?
    @Published private(set) var problem: String?
    /// Lines of text in the field, as far as it grows.
    @Published var lines = 1
    /// The cursor is in the field.
    @Published var focused = false
    nonisolated static let maxLines = 4

    /// The field in the island, once it is on screen.
    private weak var field: NoteTextView?
    private var wantsFocus = false
    private let path = Paths.state + "/notes.json"
    private var saving: DispatchWorkItem?, forgetting: DispatchWorkItem?, unmarking: DispatchWorkItem?
    /// The earlier file could not be read nor moved, so nothing may be written over it.
    private var locked = false
    private var failed = false

    init() {
        do {
            switch try NoteFile.load(path) {
            case .notes(let saved): list = saved
            case .damaged(let kept): problem = "Your earlier notes can’t be read. The file was kept as \((kept as NSString).lastPathComponent)"
            }
        } catch {
            locked = true
            problem = "The notes file can’t be opened, so new notes are not saved"
        }
        text = list.draft
    }

    // MARK: Changes

    private func typed() {
        guard editing == nil else { return }
        list.draft = text
        save(after: 0.6)
    }

    /// Saves what is in the field. Nil when there is nothing to save.
    @discardableResult func submit() -> Note? {
        if let id = editing {
            let new = text
            stopEditing()
            change { $0.edit(id, new) }
            return list[id]
        }
        guard let note = list.add(text) else { return nil }
        text = ""
        save()
        return note
    }
    func edit(_ note: Note) {
        editing = note.id
        text = note.text
        focus()
    }
    /// Back to the draft that was there before.
    func stopEditing() {
        guard editing != nil else { return }
        editing = nil
        text = list.draft
    }
    func toggleDone(_ note: Note) { change { $0.toggleDone(note.id) } }
    func togglePin(_ note: Note) { change { $0.togglePin(note.id) } }
    func remove(_ note: Note) {
        if editing == note.id { stopEditing() }
        change { $0.remove(note.id) }
    }
    func clearDone() {
        if list[editing]?.done == true { stopEditing() }
        change { $0.clearDone() }
    }
    func undo() { change { $0.undo() } }
    func markCopied(_ note: Note) {
        withAnimation(.snappy(duration: 0.2)) { copied = note.id }
        unmarking?.cancel()
        let work = DispatchWorkItem { [weak self] in withAnimation(.snappy(duration: 0.3)) { self?.copied = nil } }
        unmarking = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    private func change(_ edit: (inout NoteList) -> Void) {
        withAnimation(IslandMotion.reduced ? nil : .snappy(duration: 0.3)) { edit(&list) }
        save()
        // Undo is offered for a while, then the text is really gone.
        forgetting?.cancel()
        guard list.canUndo else { return }
        let work = DispatchWorkItem { [weak self] in withAnimation { self?.list.forgetRemoved() } }
        forgetting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    private func save(after seconds: Double) {
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
    /// Writes a draft that is still waiting.
    func finish() { if saving != nil { save() } }
    private func save() {
        saving?.cancel()
        saving = nil
        guard !locked else { return }
        do {
            try NoteFile.save(list, to: path)
            if failed { problem = nil; failed = false }
        } catch {
            failed = true
            problem = "The notes can’t be saved: \(error.localizedDescription)"
        }
    }

    // MARK: Keyboard

    /// Puts the cursor in the field of the island, as soon as it is there.
    func focus() {
        wantsFocus = true
        takeFocus()
    }
    func attach(_ view: NoteTextView) {
        field = view
        takeFocus()
    }
    private func takeFocus() {
        guard wantsFocus, let field, let window = field.window else { return }
        wantsFocus = false
        window.makeKey()
        window.makeFirstResponder(field)
        field.moveToEndOfDocument(nil)
    }
    /// The island closes. A change that was started is kept; only Escape leaves the note as it was.
    func rest() {
        wantsFocus = false
        focused = false
        settle()
        finish()
    }
    /// The field is free for a new note.
    func settle() {
        guard editing != nil else { return }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text == list[editing]?.text { stopEditing() } else { submit() }
    }
}

// MARK: - Field

/// A text field that keeps what is typed as it is: no curly quotes, no corrections.
final class NoteTextView: NSTextView {
    var onReturn: () -> Void = {}
    var onEscape: () -> Void = {}
    var onFocus: (Bool) -> Void = { _ in }
    /// ← and → while there is no text.
    var onArrow: (NSEvent) -> Void = { _ in }
    var onWindow: () -> Void = {}
    var onLayout: () -> Void = {}
    private let undo = UndoManager()

    override var undoManager: UndoManager? { undo }
    /// The first click already puts the cursor here; without this it would only bring the keyboard to the island.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func keyDown(with event: NSEvent) {
        // While a character is being composed, Return and Escape belong to the input method.
        guard !hasMarkedText() else { return super.keyDown(with: event) }
        let plain = event.modifierFlags.isDisjoint(with: [.shift, .option, .control, .command])
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if event.modifierFlags.isDisjoint(with: [.shift, .option]) { onReturn() } else { insertNewlineIgnoringFieldEditor(nil) }
        case kVK_Escape: onEscape()
        case kVK_Tab: break
        case kVK_LeftArrow where plain && string.isEmpty, kVK_RightArrow where plain && string.isEmpty: onArrow(event)
        default: super.keyDown(with: event)
        }
    }

    /// The island is not the active app, so its menu can't be counted on. The rest stay without effect: ⌘Q while writing would quit NovartMac, not the app behind it.
    func command(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased(), key.count == 1, let c = key.unicodeScalars.first,
              c.value > 32, c.value < 127 || c.properties.isAlphabetic else { return false }
        switch (key, flags) {
        case ("a", [.command]): selectAll(nil)
        case ("c", [.command]): copy(nil)
        case ("x", [.command]): cut(nil)
        case ("v", [.command]), ("v", [.command, .shift]), ("v", [.command, .shift, .option]): pasteAsPlainText(nil)
        case ("z", [.command]): if undo.canUndo { undo.undo() }
        case ("z", [.command, .shift]): if undo.canRedo { undo.redo() }
        case ("w", [.command]): onEscape()
        default: break
        }
        return true
    }

    func show(_ text: String) {
        string = text
        undo.removeAllActions()
        moveToEndOfDocument(nil)
        onLayout()
    }
    var usedLines: Int {
        guard let layoutManager, let textContainer, let font else { return 1 }
        layoutManager.ensureLayout(for: textContainer)
        let height = max(layoutManager.usedRect(for: textContainer).maxY, layoutManager.extraLineFragmentRect.maxY)
        return max(1, Int((height / layoutManager.defaultLineHeight(for: font)).rounded()))
    }

    override func becomeFirstResponder() -> Bool {
        let good = super.becomeFirstResponder()
        if good { onFocus(true) }
        return good
    }
    override func resignFirstResponder() -> Bool {
        let good = super.resignFirstResponder()
        if good { onFocus(false) }
        return good
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window != nil { onWindow() } }
    override func setFrameSize(_ size: NSSize) {
        let old = frame.width
        super.setFrameSize(size)
        if size.width != old { onLayout() }
    }
}

/// The field for a new note, or for changing one. Return saves, Shift Return starts a new line.
struct NoteField: NSViewRepresentable {
    @ObservedObject var notes: NoteStore
    var color = NSColor.labelColor
    /// Only the island: it takes the keyboard when it opens, and knows how to close.
    var isIsland = false
    var onFocus: (Bool) -> Void = { _ in }
    var onArrow: (NSEvent) -> Void = { _ in }
    let onLines: (Int) -> Void
    let onReturn: () -> Void
    let onEscape: () -> Void

    static let font = NSFont.systemFont(ofSize: 13)
    static let lineHeight: CGFloat = 16
    /// Room beside the text, so the first letter and the cursor are never cut.
    static let padding: CGFloat = 3

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.widthTracksTextView = true
        container.lineFragmentPadding = NoteField.padding
        let view = NoteTextView(frame: NSRect(x: 0, y: 0, width: 100, height: Self.lineHeight), textContainer: container)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFontPanel = false
        view.usesFindBar = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.inlinePredictionType = .no
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.font = Self.font
        view.textColor = color
        view.insertionPointColor = isIsland ? .systemYellow : .controlAccentColor
        view.typingAttributes = [.font: Self.font, .foregroundColor: color]
        view.minSize = NSSize(width: 0, height: Self.lineHeight)
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.setAccessibilityLabel("New note")
        view.string = notes.text
        view.delegate = context.coordinator
        context.coordinator.connect(view)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NoteTextView, view.string != notes.text, !view.hasMarkedText() else { return }
        view.show(notes.text)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteField
        init(_ parent: NoteField) { self.parent = parent }

        func connect(_ view: NoteTextView) {
            view.onReturn = { [weak self] in self?.parent.onReturn() }
            view.onEscape = { [weak self] in self?.parent.onEscape() }
            view.onArrow = { [weak self] in self?.parent.onArrow($0) }
            // These can happen while SwiftUI is drawing, when nothing may change yet.
            view.onFocus = { [weak self] on in DispatchQueue.main.async { self?.parent.onFocus(on) } }
            view.onWindow = { [weak self, weak view] in
                DispatchQueue.main.async { if let self, let view, self.parent.isIsland { self.parent.notes.attach(view) } }
            }
            view.onLayout = { [weak self, weak view] in DispatchQueue.main.async { if let view { self?.count(view) } } }
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView else { return }
            parent.notes.text = view.string
            count(view)
        }
        private func count(_ view: NoteTextView) {
            guard view.window != nil else { return }
            parent.onLines(min(view.usedLines, NoteStore.maxLines))
        }
    }
}
