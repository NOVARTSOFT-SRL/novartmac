import AppKit
import SwiftUI
import SyncEngine

/// Notices when ⌃ ⌥ ⌘ are held for a moment without another key.
/// macOS tells other apps about keys only with the Input Monitoring permission, which would show everything that is typed.
/// Whether these keys are down can be read without it, so that is looked at a few times a second.
@MainActor
final class ModifierWatch {
    var onHold: (Bool) -> Void = { _ in }
    var flags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    static let keys: NSEvent.ModifierFlags = [.control, .option, .command]
    /// Long enough that a shortcut pressed quickly never shows the list.
    static let delay = 0.35

    private var on = false, observers: [Any] = []
    private var timer: Timer?, waiting: DispatchWorkItem?, release: Timer?
    private(set) var holding = false
    /// A shortcut was used; the list returns only after the keys were let go.
    private var used = false

    func configure(_ on: Bool) {
        guard on != self.on else { return }
        self.on = on
        let center = NSWorkspace.shared.notificationCenter
        observers.forEach(center.removeObserver)
        // With the screen off nobody can read a list.
        observers = !on ? [] : [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.screensDidWakeNotification, true)].map { name, awake in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.run(awake) } }
        }
        run(on)
    }

    private func run(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        end()
        guard on else { return }
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 0.08
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private var held: Bool { flags().intersection([.control, .option, .command, .shift]) == Self.keys }

    func look() {
        guard held else {
            used = false
            return end()
        }
        guard !holding, !used, waiting == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.waiting = nil
            guard self.held, !self.used else { return }
            self.holding = true
            self.onHold(true)
            // The list disappears as soon as they are let go.
            let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            RunLoop.main.add(t, forMode: .common)
            self.release = t
        }
        waiting = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay, execute: work)
    }

    /// One of the shortcuts was pressed.
    func use() {
        used = true
        end()
    }

    private func end() {
        waiting?.cancel()
        waiting = nil
        release?.invalidate()
        release = nil
        guard holding else { return }
        holding = false
        onHold(false)
    }
}

extension ShortcutAction {
    /// What it does, in a few words.
    var brief: String {
        switch self {
        case .awake: return "Turns it on or off"
        case .note: return "Type it, Return saves it"
        case .clipboard: return "The last things you copied"
        case .meeting: return "Or see the next ones"
        case .backup: return "Copies your folders to iCloud"
        case .services: return "Docker and Homebrew switches"
        case .battery: return "Charging and energy use"
        case .audio: return "Output and volume of each app"
        case .notch: return "Then ← → to change tabs"
        case .settings: return "Everything you can change"
        }
    }
}

/// All shortcuts and what they do, while their keys are held.
struct ShortcutHelp: View {
    @EnvironmentObject var shortcuts: Shortcuts

    static let row: CGFloat = 42, columns = 2
    static func height(_ count: Int) -> CGFloat { 10 + 20 + 8 + CGFloat((count + columns - 1) / columns) * row + 14 }

    var body: some View {
        let actions = shortcuts.listed, column = GridItem(.flexible(), spacing: 18)
        VStack(spacing: 8) {
            HStack(spacing: 5) {
                Text("Keep holding")
                ForEach(["⌃", "⌥", "⌘"], id: \.self) { KeyCap($0, small: true) }
                Text("and press")
                Spacer()
                Text("Turn this off in Settings, Shortcuts").foregroundStyle(.white.opacity(0.35))
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.6)).frame(height: 20)
            // Down the first column, then the second one.
            LazyVGrid(columns: [column, column], spacing: 0) {
                let rows = (actions.count + 1) / 2
                ForEach(0..<rows * 2, id: \.self) { i in
                    let place = i % 2 == 0 ? i / 2 : rows + i / 2
                    if actions.indices.contains(place) { line(actions[place]) } else { Color.clear.frame(height: Self.row) }
                }
            }
        }
        .padding(.horizontal, 22).padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
    }

    private func line(_ action: ShortcutAction) -> some View {
        HStack(spacing: 10) {
            SettingsIcon(symbol: action.symbol, color: action == .notch ? .gray : action.color, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(action.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Text(action.brief).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            ForEach(Array(shortcuts.caps(action).enumerated()), id: \.offset) { KeyCap($1) }
        }
        .frame(height: Self.row).accessibilityElement(children: .combine)
    }
}

private struct KeyCap: View {
    let key: String
    let small: Bool
    init(_ key: String, small: Bool = false) { self.key = key; self.small = small }

    var body: some View {
        Text(key).font(.system(size: small ? 11 : 13, weight: .semibold, design: .rounded)).foregroundStyle(.white)
            .padding(.horizontal, small ? 5 : 8).frame(minWidth: small ? 20 : 28, minHeight: small ? 18 : 26)
            .background(.white.opacity(0.17), in: RoundedRectangle(cornerRadius: small ? 5 : 7, style: .continuous))
    }
}

/// The same list in the middle of the screen, when there is no notch to show it under.
@MainActor
final class HelpPanel {
    private var panel: NSPanel?
    private let shortcuts: Shortcuts
    init(_ shortcuts: Shortcuts) { self.shortcuts = shortcuts }

    func show(_ on: Bool) {
        guard on else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        guard panel == nil, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let size = CGSize(width: 600, height: ShortcutHelp.height(shortcuts.listed.count) + 8)
        let p = NSPanel(contentRect: NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = NSHostingView(rootView: ShortcutHelp().padding(.top, 6).background(.black.opacity(0.92), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .environment(\.colorScheme, .dark).environmentObject(shortcuts))
        p.orderFrontRegardless()
        panel = p
    }
}
