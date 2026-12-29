import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    let appearance: Appearance
    let model: Model
    let awake = KeepAwake()
    let monitor = SystemMonitor()
    let claude = ClaudeMonitor()
    let clipboard = ClipboardMonitor()
    let shortcuts = Shortcuts()
    let power = PowerMonitor()
    let dev = DevMonitor()
    let load = LoadMonitor()
    let storage = StorageMonitor()
    let audio = AudioRouter()
    let notes = NoteStore()
    let meetings = MeetingMonitor()
    let memory = MemoryMonitor()
    let modifiers = ModifierWatch()
    private lazy var helpPanel = HelpPanel(shortcuts)
    let notifier: Notifier
    private(set) var status: StatusController?
    private(set) var island: IslandController?
    private(set) var window: NSWindow?

    private var changes: AnyCancellable?
    private var applied: Appearance.Settings?

    override init() {
        appearance = Appearance()
        notifier = Notifier(appearance: appearance)
        // Known before the first scheduled check, so a backup that is off never starts.
        model = Model(enabled: appearance.settings.backup)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        shortcuts.isOn = { [appearance] in $0.isOn(appearance.settings) }
        connectNotices()
        applySettings()
        // objectWillChange arrives before the change, so read the settings one step later.
        changes = appearance.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in MainActor.assumeIsolated { self?.applySettings() } }
        model.openMain = { [weak self] in self?.openMain() }
        model.paneChanged = { [weak self] in self?.updateMonitor() }
        status = StatusController(model: model, awake: awake, appearance: appearance, monitor: monitor, claude: claude, shortcuts: shortcuts, power: power)
        island = IslandController(model: model, awake: awake, appearance: appearance, monitor: monitor, claude: claude, clipboard: clipboard, power: power, dev: dev, audio: audio, notes: notes, meetings: meetings, memory: memory, shortcuts: shortcuts, notifier: notifier)
        shortcuts.perform = { [weak self] in
            self?.modifiers.use()
            self?.perform($0)
        }
        memory.closeDocker = { [dev] app in
            guard dev.hasDesktop, app.path == "/Applications/Docker.app" else { return nil }
            return { await dev.quitDesktop() }
        }
        modifiers.onHold = { [weak self] in self?.help($0) }
        // On first launch there are no folders, so go straight to the settings window.
        if model.enabled && model.config.folders.isEmpty || Paths.env["B2I_OPEN"] != nil { openMain() }
    }

    /// Starts and stops features to match their switches.
    private func applySettings() {
        let new = appearance.settings, old = applied
        guard new != old else { return }
        applied = new
        if model.enabled != new.backup { model.enabled = new.backup }
        if !new.awake, awake.active { awake.stop() }
        power.configure(enabled: new.power, alerts: new.energyAlert, threshold: new.energyLimit)
        dev.quitDocker = new.quitDocker
        if monitor.wantsTemperature != new.temperature { monitor.wantsTemperature = new.temperature }
        load.configure(cpu: new.wants(.heat) && new.stats, temperature: new.wants(.heat) && new.temperature)
        storage.configure(new.wants(.storage))
        audio.configure(routing: new.audio, watching: new.wants(.sound))
        modifiers.configure(new.shortcutHelp)
        meetings.configure(enabled: new.calendar, hidden: new.calendarsHidden, lead: new.meetingLead)
        claude.configureWatch(new.wants(.claude))
        dev.configureWatch(new.wants(.docker))
        notifier.clean()
        if dev.homeHidden != new.homeHidden { dev.homeHidden = new.homeHidden }
        if !model.pane.isOn(new) { model.pane = .features }
        if old == nil || Feature.allCases.contains(where: { old![keyPath: $0.key] != new[keyPath: $0.key] }) {
            shortcuts.register()
            NSApp.mainMenu = makeMenu()
        }
    }

    /// Opening the app again from the Finder while it is running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openMain()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        dev.stopListening()
        audio.quit()
        notes.rest()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Shortcuts

    /// The list of shortcuts, while their keys are held.
    private func help(_ on: Bool) {
        guard on else {
            island?.help(false)
            return helpPanel.show(false)
        }
        guard !shortcuts.isPaused, !shortcuts.listed.isEmpty, status?.isOpen != true else { return }
        if appearance.showsIsland { island?.help(true) } else { helpPanel.show(true) }
    }

    private func perform(_ action: ShortcutAction) {
        // An open menu handles the same keys itself.
        guard status?.isOpen != true else { return }
        switch action {
        case .awake:
            awake.toggle()
            notifier.post(.note("Keep Awake", awake.message ?? (awake.active ? "On until you turn it off" : "Off"), awake.active ? "cup.and.saucer.fill" : "moon.zzz.fill", awake.active ? .orange : .gray))
        case .note: if appearance.showsIsland { island?.write() } else { model.pane = .notes; openMain() }
        case .meeting:
            if let meeting = meetings.joinable {
                meetings.join(meeting)
                notifier.post(.note("Joining", meeting.title, "video.fill", .green))
            } else if appearance.showsIsland { island?.toggle(.calendar) } else { model.pane = .calendar; openMain() }
        case .clipboard: if appearance.settings.clipboard { island?.toggle(.clipboard) }
        case .backup:
            if model.canSync {
                model.syncAll()
                notifier.post(.note("Backup", "Started", "icloud.and.arrow.up.fill", .accentColor))
            } else if appearance.showsIsland { island?.toggle(.backup) } else { model.pane = .folders; openMain() }
        case .services: if appearance.showsIsland { island?.toggle(.services) } else { model.pane = .services; openMain() }
        case .battery: if appearance.showsIsland { island?.toggle(.battery) } else { model.pane = .battery; openMain() }
        case .audio: if appearance.showsIsland { island?.toggle(.audio) } else { model.pane = .audio; openMain() }
        case .notch: if appearance.showsIsland { island?.toggle(.home) } else { status?.open() }
        case .settings: openMain()
        }
    }

    // MARK: Window

    @objc func openMain() {
        if window == nil {
            let root = MainView().environmentObject(model).environmentObject(awake).environmentObject(appearance).environmentObject(monitor).environmentObject(claude).environmentObject(shortcuts).environmentObject(power).environmentObject(dev).environmentObject(audio).environmentObject(notes).environmentObject(meetings).environmentObject(memory).environmentObject(notifier)
            let host = NSHostingController(rootView: root)
            host.sceneBridgingOptions = .all
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            w.title = model.pane.rawValue
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setContentSize(NSSize(width: 780, height: 680))
            w.center()
            w.setFrameAutosaveName("settings")
            window = w
        }
        // With a window open the app behaves like any other: Dock icon and its own menus.
        // Reopened from the Finder, the app is already active without a menu bar, and macOS doesn't hand it over
        // until another app has been active. The Dock is that app for a moment.
        let needsHandover = NSApp.isActive && NSApp.activationPolicy() == .accessory
        NSApp.setActivationPolicy(.regular)
        guard needsHandover else { return bringForward() }
        window?.orderFront(nil)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.bringForward() }
    }

    private func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        monitor.set(.window, visible: false)
        claude.set(.window, visible: false)
        power.set(.window, visible: false)
        dev.set(.window, visible: false)
        memory.set(.window, visible: false)
        NSApp.setActivationPolicy(.accessory)
    }

    /// Usage is read for the window only when its pane is selected and really visible.
    func windowDidChangeOcclusionState(_ notification: Notification) { updateMonitor() }
    private func updateMonitor() {
        let visible = window?.isVisible == true && window?.occlusionState.contains(.visible) == true
        monitor.set(.window, visible: visible && model.pane == .system)
        claude.set(.window, visible: visible && model.pane == .claude)
        power.set(.window, visible: visible && model.pane == .battery)
        // The list of what uses the memory says how many containers stop with Docker.
        dev.set(.window, visible: visible && (model.pane == .services || model.pane == .system && appearance.settings.services))
        memory.set(.window, visible: visible && model.pane == .system)
    }

    // MARK: Main menu

    private func makeMenu() -> NSMenu {
        let main = NSMenu()
        @discardableResult func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title), holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = modifiers
            return i
        }
        let services = item("Services", nil)
        services.submenu = NSMenu(title: "Services")
        NSApp.servicesMenu = services.submenu
        add("NovartMac", [
            item("About NovartMac", #selector(showAbout)), .separator(),
            item("Settings…", #selector(openMain), ","), .separator(), services, .separator(),
            item("Hide NovartMac", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(),
            item("Quit NovartMac", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let settings = appearance.settings
        add("File", (settings.backup ? [item("Add Folder…", #selector(addFolder), "n"), .separator()] : []) + [
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"), item("Delete", #selector(NSText.delete(_:))),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        let visible = Pane.allCases.filter { $0.isOn(settings) }
        func panes(_ list: [Pane]) -> [NSMenuItem] {
            list.filter(visible.contains).map { pane in
                let number = visible.firstIndex(of: pane)! + 1
                let i = item(pane.rawValue, #selector(showPane(_:)), number < 10 ? "\(number)" : "")
                i.representedObject = pane.rawValue
                return i
            }
        }
        if settings.backup { add("Backup", [
            item("Back Up Now", #selector(backUpNow), "r"), item("Stop Backup", #selector(stopBackup), "."), .separator(),
        ] + panes(Pane.backup)) }
        add("View", panes(Pane.tools + Pane.app) + (settings.awake ? [.separator(), item("Keep This Mac Awake", #selector(toggleAwake), "k")] : []))
        NSApp.windowsMenu = add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        NSApp.helpMenu = add("Help", [item("NOVARTSOFT Website", #selector(openWebsite))])
        return main
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(backUpNow): return model.canSync
        case #selector(stopBackup): return model.busy
        case #selector(toggleAwake): item.state = awake.active ? .on : .off
        case #selector(showPane(_:)): item.state = item.representedObject as? String == model.pane.rawValue ? .on : .off
        default: break
        }
        return true
    }

    @objc private func showAbout() { model.pane = .about; openMain() }
    @objc private func addFolder() { model.pane = .folders; openMain(); model.addFolder() }
    @objc private func backUpNow() { model.syncAll() }
    @objc private func stopBackup() { model.stop() }
    @objc private func toggleAwake() { awake.toggle() }
    @objc private func openWebsite() { NSWorkspace.shared.open(Credits.url) }
    @objc private func showPane(_ sender: NSMenuItem) {
        guard let pane = Pane(rawValue: sender.representedObject as? String ?? "") else { return }
        model.pane = pane
        openMain()
    }
}
