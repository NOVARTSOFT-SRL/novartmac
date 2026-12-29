import AppKit
import Combine
import SwiftUI

/// The menu bar icon. Click opens a standard menu; right-click turns Keep Awake on or off.
@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    private let model: Model
    private let awake: KeepAwake
    private let appearance: Appearance
    private let monitor: SystemMonitor
    private let claude: ClaudeMonitor
    private let shortcuts: Shortcuts
    private let power: PowerMonitor
    private let animator = StatusAnimator()
    private var changes: AnyCancellable?
    private(set) var isOpen = false
    /// What the open menu was built from; the menu is rebuilt only when this changes.
    private var builtFrom = ""

    init(model: Model, awake: KeepAwake, appearance: Appearance, monitor: SystemMonitor, claude: ClaudeMonitor, shortcuts: Shortcuts, power: PowerMonitor) {
        self.power = power
        self.shortcuts = shortcuts
        self.model = model
        self.awake = awake
        self.appearance = appearance
        self.monitor = monitor
        self.claude = claude
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        item.button?.imagePosition = .imageOnly
        animator.onFrame = { [weak self] in self?.item.button?.image = $0 }
        // objectWillChange arrives before the change, so read the state one step later.
        changes = model.objectWillChange.merge(with: awake.objectWillChange, appearance.objectWillChange, claude.objectWillChange).merge(with: power.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        refresh()
    }

    /// Visible activities, left to right.
    private var activities: [StatusActivity] {
        var list: [StatusActivity] = []
        if model.busy { list.append(.backup(progress: model.fraction)) } else if model.recentlyDone { list.append(.done) }
        if awake.active { list.append(.awake) }
        return list
    }

    private func refresh() {
        if item.isVisible != appearance.showsMenuBar { item.isVisible = appearance.showsMenuBar }
        // While hidden, the icon spends nothing on animation.
        guard appearance.showsMenuBar else {
            animator.show([], motion: .still, error: false)
            return
        }
        animator.show(activities, motion: model.busy ? .working : awake.active ? .breathing : .still, error: model.hasError && !model.busy)
        let help = (model.enabled ? model.statusTitle : "NovartMac") + (awake.active ? "\nKeep Awake: \(awake.statusText)" : "")
        if item.button?.toolTip != help {
            item.button?.toolTip = help
            item.button?.setAccessibilityLabel(model.enabled ? "NovartMac, " + help : help)
        }
        if isOpen, builtFrom != signature { build() }
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if appearance.settings.awake, event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true {
            awake.toggle()
        } else {
            open()
        }
    }

    func open() {
        // Attached only while open, so right-click stays free for Keep Awake.
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// Shows the shortcut next to the item, which also helps to remember it.
    private func show(_ action: ShortcutAction, on entry: NSMenuItem) {
        guard let shortcut = shortcuts[action], let key = shortcut.menuKey else { return }
        entry.keyEquivalent = key
        entry.keyEquivalentModifierMask = shortcut.flags
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) { if menu === self.menu, !isOpen { build() } }
    func menuWillOpen(_ menu: NSMenu) {
        isOpen = true
        monitor.set(.panel, visible: appearance.settings.stats)
        claude.set(.menu, visible: appearance.settings.claude)
    }
    func menuDidClose(_ menu: NSMenu) {
        isOpen = false
        monitor.set(.panel, visible: false)
        claude.set(.menu, visible: false)
    }

    private var signature: String {
        "\(claude.mainLimits.map(\.id))|\(claude.message ?? "")|\(model.busy)|\(model.canSync)|\(model.hasError)|\(awake.active)|\(awake.settings)|\(power.alert?.path ?? "")"
    }

    private func build() {
        builtFrom = signature
        menu.removeAllItems()
        // Used the most, so it comes first and turns on with one click.
        if appearance.settings.awake { buildAwake() }
        if model.enabled { buildBackup() }
        if let app = power.alert {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            add("\(app.name) Uses a Lot of Battery", "flame", #selector(openBattery))
        }
        if appearance.settings.stats {
            menu.addItem(.sectionHeader(title: "System"))
            menu.addItem(hosted(SystemStrip().padding(.horizontal, 14).padding(.vertical, 4).environmentObject(monitor)))
        }
        if appearance.settings.claude {
            menu.addItem(.sectionHeader(title: "Claude Usage"))
            menu.addItem(hosted(ClaudeStrip().padding(.horizontal, 14).padding(.vertical, 4).environmentObject(claude)))
        }
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        show(.settings, on: add("Settings…", "gearshape", #selector(openSettings), ","))
        add("About NovartMac", "info.circle", #selector(openAbout))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit NovartMac", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
    }

    private func buildAwake() {
        let keep = add(awake.active ? "Turn Off Keep Awake" : "Keep Awake", awake.active ? "cup.and.saucer.fill" : "cup.and.saucer", #selector(toggleAwake))
        if awake.active {
            if #available(macOS 14.4, *) { keep.subtitle = awake.statusText } else { keep.title = "Turn Off Keep Awake (\(awake.statusText))" }
        }
        show(.awake, on: keep)
        add("Keep Awake For", "timer", nil).submenu = awakeMenu()
    }

    private func buildBackup() {
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        menu.addItem(hosted(MenuStatus().environmentObject(model)))

        if model.busy {
            add("Stop Backup", "stop.circle", #selector(stopBackup), ".")
        } else {
            let now = add("Back Up Now", "arrow.triangle.2.circlepath", #selector(backUp))
            now.isEnabled = model.canSync
            show(.backup, on: now)
        }
    }

    private func awakeMenu() -> NSMenu {
        let sub = NSMenu()
        sub.autoenablesItems = false
        for hours in [1.0, 2, 4, 8] {
            let e = entry(hours == 1 ? "1 Hour" : "\(Int(hours)) Hours", nil, #selector(keepAwake(_:)))
            e.representedObject = hours
            sub.addItem(e)
        }
        sub.addItem(entry("Indefinitely", nil, #selector(keepAwake(_:))))
        sub.addItem(.separator())
        let lid = entry("Stay Awake with Lid Closed", nil, #selector(toggleLid))
        lid.state = awake.settings.lidClosed ? .on : .off
        sub.addItem(lid)
        let display = entry("Keep Display On", nil, #selector(toggleDisplay))
        display.state = awake.settings.displayOn ? .on : .off
        sub.addItem(display)
        return sub
    }

    private func entry(_ title: String, _ symbol: String?, _ action: Selector?, _ key: String = "") -> NSMenuItem {
        let e = NSMenuItem(title: title, action: action, keyEquivalent: key)
        e.target = self
        if let symbol { e.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return e
    }

    @discardableResult private func add(_ title: String, _ symbol: String?, _ action: Selector?, _ key: String = "") -> NSMenuItem {
        let e = entry(title, symbol, action, key)
        menu.addItem(e)
        return e
    }

    /// Live SwiftUI content inside a menu item.
    private func hosted<V: View>(_ view: V) -> NSMenuItem {
        let host = NSHostingView(rootView: view.frame(width: 290))
        host.frame.size = host.fittingSize
        host.autoresizingMask = .width
        let e = NSMenuItem()
        e.view = host
        return e
    }

    @objc private func backUp() { model.syncAll() }
    @objc private func stopBackup() { model.stop() }
    @objc private func openSettings() { model.openMain() }
    @objc private func openBattery() { model.pane = .battery; model.openMain() }
    @objc private func openAbout() { model.pane = .about; model.openMain() }
    @objc private func toggleAwake() { awake.toggle() }
    @objc private func toggleLid() { awake.settings.lidClosed.toggle() }
    @objc private func toggleDisplay() { awake.settings.displayOn.toggle() }
    @objc private func keepAwake(_ sender: NSMenuItem) { awake.start(hours: sender.representedObject as? Double) }
}

/// The backup row of the menu: what the backup is doing now.
private struct MenuStatus: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(model.statusTitle).font(.system(size: 13, weight: .semibold))
            Text(model.statusDetail).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            // Always takes its space, so the menu doesn't jump.
            ProgressView(value: model.fraction ?? 0).controlSize(.small).opacity(model.busy ? 1 : 0).frame(height: model.busy ? nil : 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 5)
    }
}
