import AppKit
import Carbon.HIToolbox
import SwiftUI
import SyncEngine

enum ShortcutAction: String, CaseIterable, Identifiable {
    case awake, note, clipboard, meeting, backup, services, battery, audio, notch, settings
    var id: Self { self }

    var title: String {
        switch self {
        case .awake: return "Keep Awake"
        case .note: return "Write a note"
        case .meeting: return "Join the meeting"
        case .clipboard: return "Clipboard history"
        case .backup: return "Back up now"
        case .services: return "Dev services"
        case .audio: return "Audio router"
        case .battery: return "Battery"
        case .notch: return "Open the notch"
        case .settings: return "Settings"
        }
    }
    var detail: String {
        switch self {
        case .awake: return "Turns it on or off"
        case .note: return "Type it and press Return to save"
        case .meeting: return "Opens the call that is about to start, or the list of meetings"
        case .clipboard: return "Choose with ↑ ↓ and press Return to copy"
        case .backup: return "Starts a backup of your folders"
        case .services: return "Opens the switches for Docker and other services"
        case .audio: return "Shows where the sound goes and which apps use it"
        case .battery: return "Shows the charging watts and what uses energy"
        case .notch: return "Use ← → to change tabs and esc to close"
        case .settings: return "Opens this window"
        }
    }
    var symbol: String {
        switch self {
        case .awake: return "cup.and.saucer.fill"
        case .note: return Pane.notes.symbol
        case .meeting: return "video.fill"
        case .clipboard: return "doc.on.clipboard.fill"
        case .backup: return "icloud.and.arrow.up.fill"
        case .services: return Pane.services.symbol
        case .audio: return Pane.audio.symbol
        case .battery: return Pane.battery.symbol
        case .notch: return "macbook"
        case .settings: return "gearshape.fill"
        }
    }
    var color: Color {
        switch self {
        case .awake: return .orange
        case .note: return Pane.notes.color
        case .meeting: return Pane.calendar.color
        case .clipboard: return .purple
        case .backup: return .blue
        case .services: return Pane.services.color
        case .audio: return Pane.audio.color
        case .battery: return Pane.battery.color
        case .notch: return .black
        case .settings: return .gray
        }
    }
    /// One rule to remember: ⌃⌥⌘ and one letter, or the space bar for what has to be fastest.
    var standard: Shortcut {
        let key: Int
        switch self {
        case .awake: key = kVK_ANSI_K
        case .note: key = kVK_Space
        case .meeting: key = kVK_ANSI_J
        case .clipboard: key = kVK_ANSI_V
        case .backup: key = kVK_ANSI_B
        case .services: key = kVK_ANSI_D
        case .audio: key = kVK_ANSI_A
        case .battery: key = kVK_ANSI_P
        case .notch: key = kVK_ANSI_N
        case .settings: key = kVK_ANSI_Comma
        }
        return Shortcut(key: key, [.control, .option, .command])
    }
}

/// System-wide shortcuts. Uses hot keys registered with macOS, so it needs no permission and never sees other typing.
@MainActor
final class Shortcuts: ObservableObject {
    /// A missing action uses its standard shortcut; nil means the user removed it.
    @Published private var saved: [String: Shortcut?]
    @Published private(set) var failed: Set<ShortcutAction> = []
    var perform: (ShortcutAction) -> Void = { _ in }
    /// Shortcuts of features that are off stay free for other apps.
    var isOn: (ShortcutAction) -> Bool = { _ in true }
    private var registered: [EventHotKeyRef] = []
    private let path = Paths.state + "/shortcuts.json"
    private static let signature: OSType = 0x4E4D_4143 // "NMAC"

    init() {
        saved = FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode([String: Shortcut?].self, from: $0) } ?? [:]
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            guard let event, let context, GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                                            MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                let me = Unmanaged<Shortcuts>.fromOpaque(context).takeUnretainedValue()
                if id.signature == Shortcuts.signature, ShortcutAction.allCases.indices.contains(Int(id.id)) { me.perform(ShortcutAction.allCases[Int(id.id)]) }
            }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        register()
    }

    subscript(_ action: ShortcutAction) -> Shortcut? { saved[action.rawValue] ?? action.standard }
    var isStandard: Bool { saved.isEmpty }

    func owner(of shortcut: Shortcut) -> ShortcutAction? { ShortcutAction.allCases.first { self[$0] == shortcut } }

    func set(_ shortcut: Shortcut?, for action: ShortcutAction) {
        if shortcut == action.standard { saved.removeValue(forKey: action.rawValue) } else { saved.updateValue(shortcut, forKey: action.rawValue) }
        save()
    }
    func reset() {
        saved = [:]
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: URL(fileURLWithPath: path), options: .atomic)
        register()
    }

    /// The ones that work now, in the order of the settings.
    var listed: [ShortcutAction] { ShortcutAction.allCases.filter { isOn($0) && self[$0] != nil && !failed.contains($0) } }
    /// The keys to press while ⌃ ⌥ ⌘ are already held; all of them for a shortcut with other keys.
    func caps(_ action: ShortcutAction) -> [String] {
        guard let shortcut = self[action] else { return [] }
        return shortcut.flags == ModifierWatch.keys ? Array(shortcut.symbols.suffix(1)) : shortcut.symbols
    }
    /// A new shortcut is being typed.
    var isPaused: Bool { registered.isEmpty }

    /// Paused while a new shortcut is being typed, so the old ones don't run.
    func pause() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
    }
    func register() {
        pause()
        var failures: Set<ShortcutAction> = []
        for (index, action) in ShortcutAction.allCases.enumerated() {
            guard isOn(action), let shortcut = self[action] else { continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(shortcut.key), shortcut.carbonModifiers, EventHotKeyID(signature: Self.signature, id: UInt32(index)),
                                             GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { registered.append(ref) } else { failures.insert(action) }
        }
        if failures != failed { failed = failures }
    }
}

// MARK: - Settings

struct ShortcutsPane: View {
    @EnvironmentObject var shortcuts: Shortcuts
    @EnvironmentObject var appearance: Appearance
    @State private var recording: ShortcutAction?
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases.filter { $0.isOn(appearance.settings) }) { action in
                    LabeledContent {
                        ShortcutField(action: action, recording: $recording, problem: $problem)
                    } label: {
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: action.symbol, color: action.color, size: 26)
                            RowLabel(action.title, note(action))
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.red) }
                    Footnote("These work in every app. Hold **⌃ ⌥ ⌘** and press **Space** to write a note, **K** for Keep Awake, **V** as in paste, **J** to Join a meeting, **B** for Backup, **D** for Dev services, **P** for Power, **N** for NovartMac. Click a shortcut to change it, then type the new one. Press **⌫** to remove it or **esc** to cancel.")
                }
            }
            Section {
                Toggle(isOn: appearance.binding(\.shortcutHelp)) {
                    RowLabel("Show this list while you hold ⌃ ⌥ ⌘", appearance.showsIsland ? "Under the notch, until you let go of the keys" : "In the middle of the screen, until you let go of the keys")
                }
            }
            Section {} footer: {
                HStack {
                    Spacer()
                    Button("Restore Defaults") { recording = nil; problem = nil; shortcuts.reset() }.disabled(shortcuts.isStandard)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func note(_ action: ShortcutAction) -> String {
        if shortcuts.failed.contains(action) { return "macOS refused this shortcut. Choose another one" }
        if action == .clipboard, !appearance.showsIsland { return "Needs the Dynamic Island" }
        return action.detail
    }
}

private struct ShortcutField: View {
    @EnvironmentObject var shortcuts: Shortcuts
    let action: ShortcutAction
    @Binding var recording: ShortcutAction?
    @Binding var problem: String?
    @State private var monitor: Any?

    var body: some View {
        let active = recording == action
        Button { recording = active ? nil : action } label: {
            HStack(spacing: 3) {
                if active {
                    Text("Type shortcut…").foregroundStyle(.secondary).padding(.horizontal, 6)
                } else if let shortcut = shortcuts[action] {
                    ForEach(Array(shortcut.symbols.enumerated()), id: \.offset) { _, key in
                        Text(key).font(.system(size: 12, weight: .medium)).frame(minWidth: 12).padding(.horizontal, 5).frame(height: 22)
                            .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                } else { Text("Add…").foregroundStyle(.secondary).padding(.horizontal, 6) }
            }
            .frame(minHeight: 22).padding(3)
            .background { if active { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(action.title) shortcut").accessibilityValue(shortcuts[action]?.symbols.joined(separator: " ") ?? "None")
        .onChange(of: active) { _, now in now ? begin() : end() }
        .onDisappear { if active { recording = nil }; end() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in if active { recording = nil } }
    }

    private func begin() {
        problem = nil
        shortcuts.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { typed(event) }
            return nil
        }
    }

    private func end() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        shortcuts.register()
    }

    private func typed(_ event: NSEvent) {
        let shortcut = Shortcut(key: Int(event.keyCode), event.modifierFlags)
        if shortcut.flags.isEmpty, event.keyCode == kVK_Escape { recording = nil; return }
        if shortcut.flags.isEmpty, event.keyCode == kVK_Delete || event.keyCode == kVK_ForwardDelete {
            shortcuts.set(nil, for: action)
        } else if !shortcut.isUsable {
            problem = "Add ⌘, ⌥ or ⌃ to the key."
            return
        } else if let owner = shortcuts.owner(of: shortcut), owner != action {
            problem = "\(shortcut.symbols.joined()) is already used for \(owner.title)."
            return
        } else { shortcuts.set(shortcut, for: action) }
        problem = nil
        recording = nil
    }
}
