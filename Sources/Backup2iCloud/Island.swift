import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI
import SyncEngine

/// Size and state of the island, shared by the window and the drawing.
@MainActor
final class IslandState: ObservableObject {
    /// In the order of the row under the notch: first what is used, then what is only checked.
    enum Tab: CaseIterable { case home, clipboard, notes, calendar, audio, services, battery, backup }
    /// Signs beside the notch, only while something happens.
    enum Badge: String, Identifiable {
        case awake, backup, done, error, meeting, alert, missed
        var id: String { rawValue }
        /// To the left what the app is doing, to the right what needs you.
        var isLeft: Bool { [.awake, .backup, .done, .error].contains(self) }
    }
    enum Mode { case hidden, small, message, open }

    @Published var mode = Mode.hidden
    @Published var tab = Tab.home {
        didSet {
            guard tab != oldValue else { return }
            memory = false
            tabChanged()
        }
    }
    /// What uses the memory, in place of the home page.
    @Published var memory = false { didSet { if memory != oldValue { tabChanged() } } }
    var showsMemory: Bool { memory && stats && visibleTab == .home }
    var tabChanged: () -> Void = {}
    /// Sends the keyboard to the island.
    var type: () -> Void = {}
    /// The field for notes: it has the cursor, Return, Escape, and an arrow while it is empty.
    var writing: () -> Void = {}
    var save: () -> Void = {}
    var leave: () -> Void = {}
    var arrow: (NSEvent) -> Void = { _ in }
    @Published var tabs: [Tab] = []
    @Published var badges: [Badge] = []
    /// The watts to the left of the notch.
    @Published var watts = false
    /// The highest usage and the temperature to the right of the notch.
    @Published var usage = false
    @Published var temperature = false
    @Published var awake = true
    /// Kept while the message fades out.
    @Published var message: IslandMessage?
    /// The pointer is on the message, so it stays and shows what can be done.
    @Published var held = false
    /// A click on the message itself.
    var choose: (IslandMessage) -> Void = { _ in }
    /// Problems and missed messages, listed on the home page.
    @Published var notices = 0
    /// Opened with a shortcut: arrows and Return work.
    @Published var keyboard = false
    @Published var notch = CGSize(width: 200, height: 32)
    @Published var stats = true
    @Published var claude = true
    /// Something is on the clipboard.
    @Published var clip = false
    @Published var notes = NoteShape()
    @Published var meetings = MeetingShape()
    /// The list of shortcuts covers the tabs while its keys are held; it has this many.
    @Published var help = false
    /// The list was called over an open tab.
    var covered = false
    @Published var shortcuts = 0
    @Published var folders = 0
    @Published var services = 0
    @Published var audio = AudioShape()
    /// Running containers, listed on the home page.
    @Published var containers = 0

    /// Opens the island at a tab, when a sign is clicked while closed.
    var request: (Tab) -> Void = { _ in }
    /// A click on the black shape, beside the signs.
    var click: () -> Void = {}

    static let wing: CGFloat = 40, widestWing: CGFloat = 180
    /// Room for one sign, and at both ends of a side.
    static let sign: CGFloat = 26, edge: CGFloat = 5

    // Beside the notch is only what is happening now, the same closed and open, so nothing there moves. The tabs have a row of their own under it.
    /// Counted from the notch outward. Signs come and go, so they are farther out than the numbers.
    var leftSigns: [Badge] { badges.filter(\.isLeft) }
    var rightSigns: [Badge] { badges.filter { !$0.isLeft } }
    private func width(_ numbers: CGFloat, _ signs: Int) -> CGFloat {
        let width = numbers + Self.sign * CGFloat(signs)
        return width > 0 ? width + 2 * Self.edge : 0
    }
    var left: CGFloat { width(watts ? PowerBadge.width : 0, leftSigns.count) }
    var right: CGFloat { width((usage ? UsageBadge.usageWidth : 0) + (temperature ? UsageBadge.temperatureWidth : 0), rightSigns.count) }
    var openWidth: CGFloat { max(668, notch.width + 2 * max(left, right)) }
    /// The open island beside the notch.
    var side: CGFloat { (openWidth - notch.width) / 2 }
    /// The row of tabs. One tab alone needs no choice.
    var tabBar: CGFloat { tabs.count > 1 ? 54 : 0 }
    static let margin: CGFloat = 28 // room for the shadow and the rounded top corners

    /// The part below the notch.
    func body(_ mode: Mode, _ tab: Tab) -> CGSize {
        switch mode {
        case .hidden, .small: return .zero
        case .message: return CGSize(width: max(notch.width + 2 * Self.wing, 460), height: Self.messageHeight + (held ? message?.extra ?? 0 : 0))
        case .open:
            return CGSize(width: openWidth, height: help ? ShortcutHelp.height(shortcuts) : tabBar + content(tab).height)
        }
    }
    /// The part below the row of tabs.
    func content(_ tab: Tab) -> CGSize {
        let height: CGFloat
        switch tab {
        // Never lower than the home page, so the pointer that opened the list stays inside.
        case .home: height = max(homeHeight, showsMemory ? MemoryPage.height : 0)
        case .backup: height = 98 + CGFloat(min(4, max(1, folders))) * Self.folderRow
        case .clipboard: height = 296
        case .notes: height = notes.height
        case .calendar: height = meetings.height
        case .battery: height = 254
        case .audio: height = audio.height
        // Half a row shows that there is more below.
        case .services: height = 120 + (services > 6 ? 6.5 : CGFloat(max(1, services))) * Self.serviceRow
        }
        return CGSize(width: openWidth, height: height)
    }
    /// The buttons on the first line of the home page.
    var hasTiles: Bool { awake || tabs.contains(.backup) }
    /// The heights of the groups of readings on the home page: battery, system and network, Claude.
    var gauges: [CGFloat] { [tabs.contains(.battery) ? BarCell.height : 0, stats ? SystemReadings.height : 0, claude ? BarCell.height : 0].filter { $0 > 0 } }
    var homeHeight: CGFloat { home(meeting: meetings.home, clip: clip, pinned: notes.pinned, notices: notices, containers: containers) }
    private func home(meeting: Bool, clip: Bool, pinned: Int, notices: Int, containers: Int) -> CGFloat {
        let edges: CGFloat = 28, line: CGFloat = 21
        var height = edges + (hasTiles ? 61 : 0)
        if meeting { height += ClipTile.height + (height > edges ? 10 : 0) }
        if clip { height += ClipTile.height + (height > edges ? 10 : 0) }
        if pinned > 0 { height += NoteShape.home(pinned) + (height > edges ? 10 : 0) }
        if notices > 0 { height += Self.noticeList(notices) + (height > edges ? 10 : 0) }
        for group in gauges { height += group + (height > edges ? line : 0) }
        if containers > 0 { height += Self.containerList(containers) + (height > edges ? line : 0) }
        return height
    }
    static let messageHeight: CGFloat = 52
    static let noticeRow: CGFloat = 44, noticeGap: CGFloat = 8, noticeRows = 3
    static func noticeList(_ count: Int) -> CGFloat { CGFloat(min(count, noticeRows)) * (noticeRow + noticeGap) - noticeGap }
    static let containerTile: CGFloat = 40, containerGap = GaugeRow.gap, containerColumns = GaugeRow.columns, containerRows = 3
    /// The title and the rows of tiles. Half a row shows that there is more below.
    static func containerList(_ count: Int) -> CGFloat {
        let rows = (count + containerColumns - 1) / containerColumns
        return 14 + CGFloat(min(rows, containerRows)) * (containerTile + containerGap) + (rows > containerRows ? containerGap + containerTile / 2 : 0)
    }
    var containerList: CGFloat { Self.containerList(containers) }
    var visibleTab: Tab { tabs.contains(tab) ? tab : tabs.first ?? .home }
    static let folderRow: CGFloat = 46, serviceRow: CGFloat = 40

    /// Window size with room for every tab, so changing tabs never resizes it.
    func window(_ mode: Mode) -> CGSize {
        let small = notch.width + 2 * Self.widestWing
        guard mode == .open || mode == .message else { return CGSize(width: small + 16, height: notch.height) }
        let height = mode == .open ? tabBar + max(tabs.map { content($0).height }.max() ?? 0, ShortcutHelp.height(ShortcutAction.allCases.count),
                                               // Meetings, the clipboard, notes, containers and messages come and go while the island is open; the window already has room for them.
                                               stats ? MemoryPage.height : 0, tabs.contains(.notes) ? NoteShape.tallest : 0, tabs.contains(.calendar) ? MeetingShape.tallest : 0,
                                               home(meeting: tabs.contains(.calendar), clip: tabs.contains(.clipboard), pinned: tabs.contains(.notes) ? NoteShape.tiles : 0, notices: Self.noticeRows, containers: tabs.contains(.services) ? .max / 2 : 0)) : Self.messageHeight + (message?.extra ?? 0)
        return CGSize(width: max(small, body(mode, .home).width) + 2 * Self.margin, height: notch.height + height + Self.margin)
    }
}

/// The window around the notch, only as large as needed so it never blocks the menu bar.
@MainActor
final class IslandController {
    private(set) var panel: NSPanel?
    let state = IslandState()
    private let model: Model
    private let awake: KeepAwake
    private let appearance: Appearance
    private let monitor: SystemMonitor
    private let claude: ClaudeMonitor
    private let clipboard: ClipboardMonitor
    private let power: PowerMonitor
    private let dev: DevMonitor
    private let audio: AudioRouter
    private let notes: NoteStore
    private let meetings: MeetingMonitor
    private let memory: MemoryMonitor
    private let shortcuts: Shortcuts
    private let notifier: Notifier
    private var changes: AnyCancellable?
    private var hover: DispatchWorkItem?
    private var fit: DispatchWorkItem?
    private var hovered = false
    private var closed = Date.distantPast
    /// Opened with a shortcut; stays open without the pointer.
    private var pinned = false
    /// The keys of the shortcuts are held.
    private var helping = false
    /// The pointer is on the message.
    private var holding = false
    private var showHeld: DispatchWorkItem?
    /// The message appeared under a resting pointer, for example while copying from an address bar; it waits until the pointer leaves.
    private var ignoring = false
    private var sawNotices = false
    private lazy var keys = makeKeys()
    var mouse: () -> NSPoint = { NSEvent.mouseLocation }
    var pressed: () -> Bool = { NSEvent.pressedMouseButtons & 1 != 0 }
    private var menuOpen = false, menus: [Any] = []
    /// The cursor is in the field for notes.
    private var typing: Bool { panel?.isKeyWindow == true && panel?.firstResponder is NoteTextView }
    /// Opened with the shortcut to write one note, so saving it closes the island.
    private var quick = false
    /// A note was saved and no other one was started.
    private var saved = false
    /// A slider follows the pointer anywhere, and a menu reaches farther than the island. Neither may close it, and neither may moving the pointer away while writing.
    private var isHeld: Bool { typing && !(saved && notes.text.isEmpty) || hovered && (menuOpen || pressed()) }
    /// Where the island is or is heading to; `state.mode` follows one step later.
    private(set) var mode = IslandState.Mode.hidden

    init(model: Model, awake: KeepAwake, appearance: Appearance, monitor: SystemMonitor, claude: ClaudeMonitor, clipboard: ClipboardMonitor, power: PowerMonitor, dev: DevMonitor, audio: AudioRouter, notes: NoteStore, meetings: MeetingMonitor, memory: MemoryMonitor, shortcuts: Shortcuts, notifier: Notifier) {
        self.memory = memory
        self.notes = notes
        self.meetings = meetings
        self.shortcuts = shortcuts
        self.notifier = notifier
        self.audio = audio
        self.power = power
        self.dev = dev
        self.monitor = monitor
        self.claude = claude
        self.clipboard = clipboard
        self.model = model
        self.awake = awake
        self.appearance = appearance
        changes = model.objectWillChange.merge(with: awake.objectWillChange, appearance.objectWillChange, clipboard.objectWillChange)
            .merge(with: power.objectWillChange, dev.objectWillChange, notifier.objectWillChange, audio.objectWillChange, notes.objectWillChange)
            .merge(with: meetings.objectWillChange)
            // The readings change all the time; the island only needs to know whether there is a temperature at all.
            .merge(with: monitor.$temperature.map { $0 != nil }.removeDuplicates().map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        state.tabChanged = { [weak self] in
            self?.readUsage()
            self?.leaveField()
        }
        state.type = { [weak self] in self?.takeKeyboard() }
        state.writing = { [weak self] in self?.wrote() }
        state.save = { [weak self] in self?.save() }
        state.leave = { [weak self] in self?.leave() }
        state.arrow = { [weak self] in self?.pressed($0) }
        state.request = { [weak self] in self?.open($0) }
        state.click = { [weak self] in self?.clicked() }
        state.choose = { [weak self] in self?.open($0.tab ?? .home) }
        menus = [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)].map { name, open in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menuOpen = open
                    // Time to come back from the menu.
                    if !open { DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { self?.mouseChanged() } }
                }
            }
        }
        notifier.canShow = { [weak self] in self.map { $0.appearance.showsIsland && $0.mode != .open } ?? false }
        refresh()
    }

    private func refresh() {
        let settings = appearance.settings
        clipboard.configure(enabled: appearance.showsIsland && settings.clipboard, limit: settings.clipboardLimit)
        guard appearance.showsIsland, let screen = Appearance.notchScreen,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else {
            fit?.cancel()
            panel?.orderOut(nil)
            hovered = false
            holding = false
            state.held = false
            unpin()
            mode = .hidden
            state.mode = .hidden
            return readUsage()
        }
        let notch = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        let tabs = IslandState.Tab.allCases.filter {
            switch $0 {
            case .home: return settings.awake || settings.stats || settings.claude || settings.power && power.reading != nil
            case .backup: return settings.backup
            case .clipboard: return settings.clipboard
            case .notes: return settings.notes
            case .calendar: return settings.calendar
            case .battery: return settings.power && power.reading != nil
            case .services: return settings.services
            case .audio: return settings.audio
            }
        }
        let widthBefore = state.openWidth
        let containers = settings.services ? dev.runningContainers.count : 0
        let clip = settings.clipboard && clipboard.hasContents
        let written = NoteShape(count: notes.list.notes.count, lines: notes.lines, pinned: settings.notes ? min(notes.list.pinned.count, NoteShape.tiles) : 0)
        let agenda = settings.calendar ? MeetingShape(days: meetings.days, count: meetings.upcoming.count, access: meetings.access, home: meetings.home != nil, near: meetings.near != nil) : MeetingShape()
        let signs = badges(settings)
        if state.badges != signs { state.badges = signs }
        let plugged = power.reading?.plugged
        let watts = plugged != nil && (settings.powerInNotch == .always || settings.powerInNotch == .plugged && (plugged == true || power.saving))
        if state.watts != watts { state.watts = watts }
        let usage = settings.stats && settings.usageInNotch
        if state.usage != usage { state.usage = usage }
        let temperature = settings.temperature && settings.temperatureInNotch && monitor.temperature != nil
        if state.temperature != temperature { state.temperature = temperature }
        let resized = state.notch != notch || state.stats != settings.stats || state.claude != settings.claude || state.awake != settings.awake || state.clip != clip || state.notes != written || state.meetings != agenda
            || state.tabs != tabs || state.folders != model.config.folders.count || state.services != dev.rows.count || state.containers != containers || state.notices != notifier.queue.waiting.count || state.audio != audio.shape
        if resized {
            state.notch = notch
            state.stats = settings.stats
            state.claude = settings.claude
            state.awake = settings.awake
            state.tabs = tabs
            state.folders = model.config.folders.count
            withAnimation(mode == .open && !IslandMotion.reduced ? IslandMotion.tab : nil) {
                state.clip = clip
                state.notes = written
                state.meetings = agenda
                state.services = dev.rows.count
                state.containers = containers
                state.notices = notifier.queue.waiting.count
                state.audio = audio.shape
            }
        }
        update(resized: resized || state.openWidth != widthBefore)
        readNotch()
    }

    /// The numbers beside the notch.
    private func readNotch() {
        let settings = appearance.settings
        monitor.set(.notch, visible: mode != .hidden && (state.usage || settings.temperature && settings.temperatureInNotch))
    }

    private func badges(_ settings: Appearance.Settings) -> [IslandState.Badge] {
        var list: [IslandState.Badge] = []
        if awake.active { list.append(.awake) }
        if model.busy { list.append(.backup) } else if model.recentlyDone { list.append(.done) } else if model.hasError { list.append(.error) }
        if settings.calendar, meetings.near != nil { list.append(.meeting) }
        if power.alert != nil { list.append(.alert) }
        if !notifier.queue.missed.isEmpty { list.append(.missed) }
        return list
    }

    private func update(resized: Bool = false) {
        let message = notifier.queue.current
        let active = appearance.settings.islandAlways || model.busy || model.recentlyDone || model.hasError || awake.active || state.watts || state.meetings.near || power.alert != nil
        // While it closes the list still shows; the tabs return with the next opening.
        if hovered || pinned, !helping, state.help { withAnimation(mode == .open && !IslandMotion.reduced ? IslandMotion.tab : nil) { state.help = false } }
        let next: IslandState.Mode = (hovered || pinned) && !state.tabs.isEmpty || helping ? .open : message != nil ? .message : active ? .small : .hidden
        let changed = message != nil && state.message?.id != message?.id
        if changed {
            if state.mode == .message { withAnimation(.snappy(duration: 0.25)) { state.message = message } } else { state.message = message }
        }
        guard next != mode || resized || changed && next == .message else { return }
        let previous = mode
        mode = next
        if next != .hidden { makePanel() }
        guard let panel else { return }
        if next == .message, previous != .message { ignoring = messageArea(held: false).contains(mouse()) }
        if next != .message { hold(false) }
        // The messages on the home page count as seen once it has been open for a moment.
        if previous == .open, next != .open, sawNotices { notifier.clearMissed() }
        if next != .open { sawNotices = false }
        // The window grows first, without animation, and only then the drawing moves. Doing both at once made the island jump sideways.
        let a = state.window(previous), b = state.window(next)
        place(CGSize(width: max(a.width, b.width), height: max(a.height, b.height)))
        if next != .hidden, !panel.isVisible { panel.orderFrontRegardless() }
        panel.contentView?.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [self] in
            guard state.mode != mode else { return }
            withAnimation(IslandMotion.animation(to: mode)) { state.mode = mode }
        }
        readUsage()
        // The window shrinks after the animation has finished.
        fit?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.place(self.state.window(self.mode))
            if self.mode == .hidden { self.panel?.orderOut(nil) }
        }
        fit = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    private func readUsage() {
        readNotch()
        // Behind the list of shortcuts nothing is read, and no message counts as seen.
        let mode = helping ? .small : self.mode
        monitor.set(.island, visible: mode == .open && state.stats)
        claude.set(.island, visible: mode == .open && state.claude)
        memory.set(.island, visible: mode == .open && state.showsMemory)
        if mode == .open, state.visibleTab == .home, state.tabs.contains(.battery) { power.glance() }
        power.set(.island, visible: mode == .open && state.visibleTab == .battery)
        dev.set(.home, visible: mode == .open && state.visibleTab == .home && state.tabs.contains(.services))
        dev.set(.island, visible: mode == .open && state.visibleTab == .services)
        if mode == .open {
            clipboard.refreshAccess()
            meetings.refreshAccess()
        }
        if mode == .open, state.visibleTab == .home, !state.showsMemory {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                if let self, self.mode == .open, !self.helping, self.state.visibleTab == .home, !self.state.showsMemory { self.sawNotices = true }
            }
        }
    }

    private func makePanel() {
        guard panel == nil else { return }
        let p = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        p.isMovable = false
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        let view = IslandHost(rootView: AnyView(IslandView().environmentObject(state).environmentObject(model)
            .environmentObject(awake).environmentObject(monitor).environmentObject(claude).environmentObject(clipboard).environmentObject(power).environmentObject(dev).environmentObject(audio).environmentObject(notes).environmentObject(meetings).environmentObject(memory).environmentObject(shortcuts).environmentObject(notifier)))
        view.sizingOptions = []
        view.onMouse = { [weak self] in self?.mouseChanged() }
        view.onRightClick = { [weak self] in if self?.appearance.settings.awake == true { self?.awake.toggle() } }
        // Only the field for notes needs the keyboard in this window.
        p.takesKeyboard = { [weak self] in self.map { ($0.pinned || $0.hovered) && $0.mode == .open && $0.state.visibleTab == .notes } ?? false }
        p.onResign = { [weak self] in self?.lostKeyboard() }
        p.onRelease = { [weak self] in self?.mouseChanged() }
        p.contentView = view
        panel = p
    }

    private func place(_ size: CGSize) {
        guard let panel, let screen = Appearance.notchScreen, let left = screen.auxiliaryTopLeftArea else { return }
        let center = left.maxX + state.notch.width / 2
        let frame = NSRect(x: center - size.width / 2, y: screen.frame.maxY - size.height, width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// The visible area that reacts to the pointer, in screen coordinates.
    private var hotArea: NSRect {
        guard let panel, mode != .hidden else { return .zero }
        if mode == .message { return messageArea(held: state.held) }
        let body = state.body(mode, state.visibleTab)
        let height = state.notch.height + body.height
        // Closed, the two sides of the notch have different widths.
        if mode == .small {
            return NSRect(x: panel.frame.midX - state.notch.width / 2 - state.left, y: panel.frame.maxY - height, width: state.left + state.notch.width + state.right, height: height + 1)
        }
        let width = max(body.width, state.notch.width + 2 * max(state.left, state.right))
        // +1 at the top: at the screen edge the pointer sits exactly on the limit.
        return NSRect(x: panel.frame.midX - width / 2, y: panel.frame.maxY - height, width: width, height: height + 1)
    }

    private func messageArea(held: Bool) -> NSRect {
        guard let panel else { return .zero }
        let width = max(state.body(.message, .home).width, state.notch.width + 2 * max(state.left, state.right))
        let height = state.notch.height + IslandState.messageHeight + (held ? state.message?.extra ?? 0 : 0)
        return NSRect(x: panel.frame.midX - width / 2, y: panel.frame.maxY - height, width: width, height: height + 1)
    }

    /// Pointing to a message keeps it and shows its buttons. Only the notch itself opens everything, after a moment:
    /// at the edge of the screen the pointer may only have gone too far.
    private func pointedAtMessage() {
        let point = mouse(), inside = hotArea.contains(point)
        if !inside { ignoring = false }
        guard !ignoring, let panel else { return }
        hold(inside)
        guard !onClick else { return }
        func onNotch(_ point: NSPoint) -> Bool { point.y >= panel.frame.maxY - state.notch.height && hotArea.contains(point) }
        guard onNotch(point) else {
            hover?.cancel()
            hover = nil
            return
        }
        guard hover == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hover = nil
            if self.mode == .message, onNotch(self.mouse()) { self.setExpanded(true) }
        }
        hover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func hold(_ on: Bool) {
        guard on != holding else { return }
        holding = on
        notifier.hold(on)
        showHeld?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.holding == on, self.state.held != on else { return }
            withAnimation(IslandMotion.reduced ? nil : .spring(response: 0.34, dampingFraction: 0.82)) { self.state.held = on }
        }
        showHeld = work
        // A pointer that only passes by changes nothing.
        DispatchQueue.main.asyncAfter(deadline: .now() + (on ? 0.1 : 0.2), execute: work)
    }

    /// Decides by the real pointer position only, so resizing the window cannot cause a loop.
    func mouseChanged() {
        if mode == .message { return pointedAtMessage() }
        // Opened with a click it still follows the pointer: leaving closes it.
        guard !helping, !isHeld, mode == .open || !onClick, hotArea.contains(mouse()) != hovered else {
            hover?.cancel()
            hover = nil
            return
        }
        guard hover == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hover = nil
            guard !self.helping, !self.isHeld else { return }
            let inside = self.hotArea.contains(self.mouse())
            if inside != self.hovered, self.mode == .open || !self.onClick { self.setExpanded(inside) }
        }
        hover = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (hovered ? 0.25 : 0.1), execute: work)
    }

    /// Shows the shortcuts for as long as their keys are held, over whatever is open.
    func help(_ on: Bool) {
        guard on != helping, !on || appearance.showsIsland else { return }
        helping = on
        if on {
            hover?.cancel()
            hover = nil
            state.shortcuts = shortcuts.listed.count
            state.covered = mode == .open
            withAnimation(mode == .open && !IslandMotion.reduced ? IslandMotion.tab : nil) { state.help = true }
        }
        update(resized: mode == .open)
        readUsage()
    }

    private var onClick: Bool { appearance.settings.islandOnClick }

    /// Opens a closed island. When clicks are chosen in the settings, a click on the notch also closes it.
    private func clicked() {
        guard mode == .open else {
            hover?.cancel()
            hover = nil
            return setExpanded(true)
        }
        if onClick, let panel, mouse().y >= panel.frame.maxY - state.notch.height { close() }
    }

    /// A click on an icon while the island is closed.
    private func open(_ tab: IslandState.Tab) {
        hover?.cancel()
        hover = nil
        notifier.end()
        state.memory = false
        state.tab = tab
        hovered = true
        update()
    }

    func setExpanded(_ expanded: Bool) {
        guard mode != .hidden, expanded != hovered else { return }
        // From a message it continues to the tab the message is about.
        // Otherwise it starts from the first tab, unless it was closed a moment ago.
        if expanded, mode != .open {
            let tab = mode == .message ? state.message?.tab : nil
            if tab != nil || Date().timeIntervalSince(closed) > 10 {
                state.memory = false
                state.tab = tab ?? .home
            }
        }
        hovered = expanded
        if !expanded {
            closed = Date()
            unpin()
        }
        if expanded { notifier.end() }
        update()
    }
}

// MARK: - Shortcuts

extension IslandController {
    /// Opens a tab with a shortcut, or closes it when it is already open.
    func toggle(_ tab: IslandState.Tab) {
        guard appearance.showsIsland else { return }
        if mode == .open, state.visibleTab == tab { return close() }
        notifier.end()
        clipboard.select(tab == .clipboard ? .first : .none)
        if mode != .open { state.memory = false }
        if mode == .open { withAnimation(IslandMotion.tab) { state.tab = tab } } else { state.tab = tab }
        takeKeyboard()
    }

    /// Opens the notes with the cursor in the field. Pressed again it closes; what was typed stays there.
    func write() {
        guard appearance.showsIsland, appearance.settings.notes else { return }
        if typing { return close() }
        notifier.end()
        clipboard.select(.none)
        notes.settle()
        if mode == .open { withAnimation(IslandMotion.tab) { state.tab = .notes } } else { state.tab = .notes }
        quick = true
        takeKeyboard()
        notes.focus()
    }

    /// Return in the field.
    private func save() {
        let changing = notes.editing != nil
        guard let note = notes.submit() else {
            if quick, !changing { close() }
            return
        }
        saved = true
        // Opened with the pointer it stays open for the next one, until the pointer leaves.
        guard !changing, quick || !hotArea.contains(mouse()) else { return }
        close()
        var message = IslandMessage.note("Note Saved", note.text, "note.text", .yellow)
        message.tab = .notes
        notifier.post(message)
    }

    private func leave() {
        if notes.editing != nil { notes.stopEditing() } else { close() }
    }

    /// The cursor is in the field, so the island stays open until the note is written.
    private func wrote() {
        saved = false
        guard mode == .open, !pinned else { return }
        pinned = true
        state.keyboard = true
    }

    /// The field is gone with its tab; the invisible window gets the keys again.
    private func leaveField() {
        quick = false
        guard state.visibleTab != .notes else { return }
        if notes.focused { notes.rest() }
        if pinned, panel?.isKeyWindow == true { keys.makeKeyAndOrderFront(nil) }
    }

    /// Clicking in another window closes the island. Its own two windows pass the keyboard to each other.
    private func lostKeyboard() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pinned, !self.keys.isKeyWindow, self.panel?.isKeyWindow != true else { return }
            self.close()
        }
    }

    private func takeKeyboard() {
        pinned = true
        state.keyboard = true
        update()
        if let panel { keys.setFrameOrigin(NSPoint(x: panel.frame.midX, y: panel.frame.maxY - 2)) }
        keys.makeKeyAndOrderFront(nil)
    }

    private func close() {
        hovered = false
        closed = Date()
        unpin()
        update()
    }

    private func unpin() {
        // Only when the island really closes; the settings window searches with the same text.
        if mode == .open, !dev.filter.isEmpty { dev.filter = "" }
        quick = false
        saved = false
        // Only what was written here; the settings window has a field of its own.
        if mode == .open, state.visibleTab == .notes { notes.rest() }
        let hadKeyboard = panel?.isKeyWindow == true
        guard pinned || hadKeyboard else { return }
        if pinned {
            pinned = false
            state.keyboard = false
            clipboard.select(.none)
        }
        // Hiding this window gives the keyboard back to the app the user was in. The island stays on screen, so it can't do that itself.
        if hadKeyboard { keys.makeKeyAndOrderFront(nil) }
        keys.orderOut(nil)
    }

    /// An invisible window that takes the keyboard while the island is open, so the island itself never has to.
    private func makeKeys() -> KeyPanel {
        let k = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        k.isOpaque = false
        k.backgroundColor = .clear
        k.hasShadow = false
        k.hidesOnDeactivate = false
        k.level = .mainMenu
        k.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        k.onKey = { [weak self] in self?.pressed($0) }
        k.onResign = { [weak self] in self?.lostKeyboard() }
        return k
    }

    private func pressed(_ event: NSEvent) {
        let key = Int(event.keyCode), services = state.visibleTab == .services, writing = state.visibleTab == .notes
        switch key {
        case kVK_Escape where services && !dev.filter.isEmpty: dev.filter = ""
        case kVK_Escape where state.showsMemory: withAnimation(IslandMotion.reduced ? nil : IslandMotion.tab) { state.memory = false }
        case kVK_Escape: close()
        case kVK_LeftArrow, kVK_RightArrow:
            let tabs = state.tabs
            guard let i = tabs.firstIndex(of: state.visibleTab) else { return }
            let next = tabs[(i + (key == kVK_RightArrow ? 1 : tabs.count - 1)) % tabs.count]
            clipboard.select(next == .clipboard ? .first : .none)
            withAnimation(IslandMotion.tab) { state.tab = next }
        case kVK_UpArrow where state.visibleTab == .clipboard: clipboard.select(.previous)
        case kVK_DownArrow where state.visibleTab == .clipboard: clipboard.select(.next)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if services { return dev.openFirst() }
            if writing { return notes.focus() }
            guard state.visibleTab == .clipboard, let item = clipboard.selectedItem else { return }
            close()
            clipboard.copy(item, confirm: true)
        case kVK_Delete where services: dev.filter = event.modifierFlags.contains(.command) ? "" : String(dev.filter.dropLast())
        case kVK_ANSI_V where services && event.modifierFlags.contains(.command):
            dev.filter += (NSPasteboard.general.string(forType: .string) ?? "").prefix(60).replacingOccurrences(of: "\n", with: " ")
        case kVK_ANSI_V where writing && event.modifierFlags.contains(.command):
            notes.text += NSPasteboard.general.string(forType: .string) ?? ""
            notes.focus()
        default:
            // Typing searches or writes at once. Arrows and other special keys use a private range of characters.
            guard services || writing, event.modifierFlags.isDisjoint(with: [.command, .control]), let text = event.characters,
                  text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }) else { return }
            guard writing else { return dev.filter += text }
            notes.text += text
            notes.focus()
        }
    }
}

private final class KeyPanel: NSPanel {
    var onKey: (NSEvent) -> Void = { _ in }
    var onResign: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override func keyDown(with event: NSEvent) { onKey(event) }
    override func resignKey() { super.resignKey(); onResign() }
}

private final class IslandPanel: NSPanel {
    /// The button was released, maybe outside after dragging a slider.
    var onRelease: () -> Void = {}
    var takesKeyboard: () -> Bool = { false }
    var onResign: () -> Void = {}
    override var canBecomeKey: Bool { takesKeyboard() }
    override func resignKey() { super.resignKey(); onResign() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let field = firstResponder as? NoteTextView, field.command(event) { return true }
        return super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
        if event.type == .leftMouseUp { onRelease() }
    }
    // Without this macOS would push the window below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class IslandHost: NSHostingView<AnyView> {
    var onMouse: () -> Void = {}
    var onRightClick: () -> Void = {}
    private var area: NSTrackingArea?

    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseUp(with event: NSEvent) { onRightClick() }
    override func rightMouseDown(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let new = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways], owner: self)
        addTrackingArea(new)
        area = new
    }
    override func mouseEntered(with event: NSEvent) { super.mouseEntered(with: event); onMouse() }
    override func mouseMoved(with event: NSEvent) { super.mouseMoved(with: event); onMouse() }
    override func mouseExited(with event: NSEvent) { super.mouseExited(with: event); onMouse() }
}

// MARK: - Drawing

enum IslandMotion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// A light bounce while growing, none while shrinking, so the island never gets smaller than the notch.
    static func animation(to mode: IslandState.Mode) -> Animation {
        if reduced { return .easeOut(duration: 0.15) }
        return mode == .open || mode == .message ? .spring(response: 0.42, dampingFraction: 0.76) : .spring(response: 0.36, dampingFraction: 0.98)
    }
    static let tab = Animation.spring(response: 0.36, dampingFraction: 0.84)
    /// Contents come into focus just after the shape starts to open, and leave before it closes.
    static var contents: AnyTransition {
        if reduced { return .opacity }
        return .asymmetric(insertion: .modifier(active: Blurred(amount: 1), identity: Blurred(amount: 0)).animation(.spring(response: 0.42, dampingFraction: 0.86).delay(0.06)),
                           removal: .modifier(active: Blurred(amount: 1), identity: Blurred(amount: 0)).animation(.easeOut(duration: 0.14)))
    }
}

private struct Blurred: ViewModifier {
    let amount: Double
    func body(content: Content) -> some View {
        content.blur(radius: 10 * amount).opacity(1 - amount).scaleEffect(1 - 0.1 * amount, anchor: .top)
    }
}

/// The notch outline: the top corners curve outward into the screen edge, the bottom ones are round.
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(top, bottom) }
        set { top = max(0, newValue.first); bottom = max(0, newValue.second) }
    }

    func path(in r: CGRect) -> Path {
        let b = min(bottom, max(0, r.height - top)), left = r.minX + top, right = r.maxX - top
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: left, y: r.minY + top), control: CGPoint(x: left, y: r.minY))
        p.addLine(to: CGPoint(x: left, y: r.maxY - b))
        p.addQuadCurve(to: CGPoint(x: left + b, y: r.maxY), control: CGPoint(x: left, y: r.maxY))
        p.addLine(to: CGPoint(x: right - b, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: right, y: r.maxY - b), control: CGPoint(x: right, y: r.maxY))
        p.addLine(to: CGPoint(x: right, y: r.minY + top))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: right, y: r.minY))
        p.closeSubpath()
        return p
    }
}

struct IslandView: View {
    @EnvironmentObject var state: IslandState
    @EnvironmentObject var model: Model
    @EnvironmentObject var awake: KeepAwake
    @EnvironmentObject var clipboard: ClipboardMonitor
    @EnvironmentObject var audio: AudioRouter
    @EnvironmentObject var power: PowerMonitor
    @EnvironmentObject var shortcuts: Shortcuts
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double? { model.busy ? model.fraction : nil }

    var body: some View {
        let mode = state.mode, open = mode == .open, small = mode == .small
        let inner = state.body(mode, state.visibleTab)
        let left = state.left, right = state.right
        let wings = mode == .hidden ? 0 : small ? left + right : 2 * max(left, right)
        let width = max(inner.width, state.notch.width + wings), height = state.notch.height + inner.height
        let top: CGFloat = open ? 14 : mode == .message ? 10 : small ? 6 : 0
        let shape = NotchShape(top: top, bottom: open ? 34 : mode == .message ? 24 : 12)

        ZStack(alignment: .top) {
            shape.fill(.black).shadow(color: .black.opacity(open ? 0.5 : mode == .message ? 0.35 : 0), radius: 14, y: 6)
                .contentShape(shape).onTapGesture { state.click() }
            VStack(spacing: 0) {
                Color.clear.frame(height: state.notch.height)
                ZStack(alignment: .top) {
                    if open { opened.transition(IslandMotion.contents) }
                    if mode == .message, let item = state.message {
                        MessageView(item: item).id(item.id).frame(width: inner.width, height: inner.height, alignment: .top).transition(IslandMotion.contents)
                    }
                }
            }
            .frame(width: width, height: height, alignment: .top)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: shape.bottom, bottomTrailingRadius: shape.bottom, style: .continuous))
        }
        .frame(width: width + 2 * top, height: height)
        // The sides have different widths; the notch itself must stay in place.
        .offset(x: small ? (right - left) / 2 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .top) {
            header
                // Never outside the black shape while it grows.
                .mask { Rectangle().frame(width: width, height: state.notch.height).offset(x: small ? (right - left) / 2 : 0) }
                .opacity(mode == .hidden ? 0 : 1)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: state.badges)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: state.watts)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: state.right)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: state.left)
        .environment(\.colorScheme, .dark)
    }

    /// Hangs from the notch, not from the moving edges, so nothing in it moves while the island opens or closes.
    private var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                ForEach(state.leftSigns.reversed()) { sign($0) }
                if state.watts { PowerBadge().frame(width: PowerBadge.width).contentShape(Rectangle()).onTapGesture { go(.battery) }.transition(Self.appear) }
            }
            .padding(.trailing, IslandState.edge).frame(width: state.side)
            Color.clear.frame(width: state.notch.width)
            HStack(spacing: 0) {
                if state.usage || state.temperature {
                    UsageBadge(usage: state.usage, temperature: state.temperature) { showMemory() }.contentShape(Rectangle()).onTapGesture { go(.home) }.transition(Self.appear)
                }
                ForEach(state.rightSigns) { sign($0) }
                Spacer(minLength: 0)
            }
            .padding(.leading, IslandState.edge).frame(width: state.side)
        }
        .frame(height: state.notch.height)
    }

    private static let appear = AnyTransition.scale(scale: 0.6).combined(with: .opacity)

    private func sign(_ item: IslandState.Badge) -> some View {
        badge(item).frame(width: IslandState.sign, height: 26).contentShape(Rectangle()).onTapGesture { go(item.tab) }
            .help(item.title).accessibilityLabel(item.title).accessibilityAddTraits(.isButton).transition(Self.appear)
    }

    private func go(_ tab: IslandState.Tab) {
        guard state.tabs.contains(tab) else { return }
        guard state.mode == .open else { return state.request(tab) }
        withAnimation(IslandMotion.reduced ? nil : IslandMotion.tab) {
            state.memory = false
            state.tab = tab
        }
    }

    private func showMemory() {
        if state.mode != .open { state.request(.home) }
        withAnimation(IslandMotion.reduced ? nil : IslandMotion.tab) {
            state.tab = .home
            state.memory = true
        }
    }

    @ViewBuilder private func badge(_ badge: IslandState.Badge) -> some View {
        switch badge {
        case .backup:
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: 2.5)
                Circle().trim(from: 0, to: fraction ?? 0.08).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.3), value: fraction)
                Image(systemName: "arrow.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .symbolEffect(.pulse, isActive: fraction == nil && !reduceMotion)
            }
            .frame(width: 19, height: 19)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(.green)
        case .error: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 15)).foregroundStyle(.red)
        case .awake: Image(systemName: "cup.and.saucer.fill").font(.system(size: 14)).foregroundStyle(.orange)
        case .meeting: MeetingIcon()
        case .alert: Image(systemName: "flame.fill").font(.system(size: 14)).foregroundStyle(.orange)
        case .missed: Image(systemName: "bell.badge.fill").font(.system(size: 13)).symbolRenderingMode(.palette).foregroundStyle(.red, .white.opacity(0.85))
        }
    }

    @ViewBuilder private var opened: some View {
        let size = state.body(.open, state.visibleTab)
        ZStack(alignment: .top) {
            if state.help { ShortcutHelp().frame(width: size.width, height: size.height).transition(IslandMotion.contents) }
            // A tab that was open stays there unseen, so a note that is being written keeps its cursor.
            if !state.help || state.covered {
                VStack(spacing: 0) {
                    if state.tabBar > 0 { TabBar(go: go).frame(height: state.tabBar) }
                    tab(state.content(state.visibleTab))
                }
                .opacity(state.help ? 0 : 1).allowsHitTesting(!state.help).accessibilityHidden(state.help)
            }
        }
    }

    private func tab(_ size: CGSize) -> some View {
        ZStack(alignment: .top) {
            switch state.visibleTab {
            case .home:
                if state.showsMemory { MemoryPage { go(.home) }.frame(width: size.width, height: size.height).transition(IslandMotion.contents) }
                else { details.transition(IslandMotion.contents) }
            case .backup: backup.frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .clipboard:
                ClipboardList().buttonStyle(IslandButton()).padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 12)
                    .frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .notes:
                NoteTab(shortcut: shortcuts[.note]?.symbols.joined(), onFocus: state.writing, onArrow: state.arrow, onReturn: state.save, onEscape: state.leave)
                    .frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .calendar: MeetingTab().buttonStyle(IslandButton()).frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .battery: PowerTab().frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .services: DevTab().frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            case .audio:
                AudioTab { app in
                    audio.opened = app
                    model.pane = .audio
                    model.openMain()
                }
                .frame(width: size.width, height: size.height).transition(IslandMotion.contents)
            }
        }
    }

    private var line: some View { Divider().overlay(.white.opacity(0.12)) }

    private var details: some View {
        VStack(spacing: 10) {
            if state.hasTiles { tiles }
            if state.meetings.home { MeetingTile { go(.calendar) }.transition(.opacity) }
            if state.clip { ClipTile { go(.clipboard) }.transition(.opacity) }
            if state.notes.pinned > 0 { NoteTiles { go(.notes) }.frame(height: NoteShape.home(state.notes.pinned)).transition(.opacity) }
            if state.notices > 0 { NoticeList().frame(height: IslandState.noticeList(state.notices)).transition(.opacity) }
            let above = state.hasTiles || state.meetings.home || state.clip || state.notes.pinned > 0 || state.notices > 0
            if state.tabs.contains(.battery) {
                if above { line }
                PowerReadings().frame(height: BarCell.height).contentShape(Rectangle()).onTapGesture { go(.battery) }
            }
            if state.stats {
                if above || state.tabs.contains(.battery) { line }
                SystemReadings(showMemory: showMemory).frame(height: SystemReadings.height)
            }
            if state.claude {
                if above || !state.gauges.dropLast().isEmpty { line }
                ClaudeReadings().frame(height: BarCell.height)
            }
            if state.containers > 0 {
                if above || !state.gauges.isEmpty { line }
                ContainerStrip { go(.services) }.frame(height: state.containerList).transition(.opacity)
            }
        }
        .buttonStyle(IslandButton())
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 18)
        .frame(width: state.openWidth, height: state.homeHeight)
    }

    /// Buttons that do one thing at once, with their state under the name. A new one goes here.
    private var tiles: some View {
        HStack(spacing: GaugeRow.gap) {
            if state.tabs.contains(.backup) {
                Tile(title: "Backup", status: backupStatus, symbol: model.busy ? "arrow.up" : model.recentlyDone ? "checkmark" : model.hasError ? "exclamationmark" : "icloud.and.arrow.up.fill",
                     color: model.busy ? .accentColor : model.recentlyDone ? .green : model.hasError ? .red : .accentColor,
                     on: model.busy || model.recentlyDone || model.hasError, progress: model.busy ? fraction ?? 0 : nil) {
                    // Running or not ready yet: the tab shows the progress, Stop and what is missing.
                    if model.canSync { model.syncAll() } else { go(.backup) }
                }
                // Two columns wide, so its edge lines up with the readings below. The others share the rest.
                .frame(width: state.awake ? GaugeRow.column(state.openWidth - 44) * 2 + GaugeRow.gap : nil)
            }
            if state.tabs.contains(.battery) {
                Button { power.toggleSaving() } label: {
                    TileIcon(symbol: power.isRefused ? "exclamationmark" : "leaf.fill", color: power.isRefused ? .red : .yellow, on: power.saving || power.isRefused, ink: power.isRefused ? .white : .black).opacity(power.isChanging ? 0.4 : 1).frame(width: 56).frame(maxHeight: .infinity)
                }
                .buttonStyle(TileStyle(tint: power.isRefused ? .red : power.saving ? .yellow : nil)).disabled(power.isChanging)
                .help(power.isRefused ? "Low Power Mode couldn’t be changed" : power.saving ? "Turn off Low Power Mode" : "Turn on Low Power Mode").accessibilityLabel("Low Power Mode").accessibilityAddTraits(.isToggle).accessibilityValue(power.saving ? "On" : "Off")
            }
            if state.awake {
                Tile(title: "Keep Awake", status: awake.message ?? awake.statusText, symbol: awake.active ? "cup.and.saucer.fill" : "moon.zzz.fill",
                     color: .orange, on: awake.active) { awake.toggle() }
                    .accessibilityAddTraits(.isToggle).accessibilityValue(awake.active ? "On" : "Off")
            }
            Button { model.openMain() } label: {
                TileIcon(symbol: "gearshape.fill", color: .gray, on: false).frame(width: 56).frame(maxHeight: .infinity)
            }
            .buttonStyle(TileStyle(tint: nil)).help("Settings").accessibilityLabel("Settings")
        }
        .frame(maxHeight: .infinity)
    }

    private var backupStatus: String {
        if model.busy { return fraction.map { "Backing up \(percent($0))" } ?? "Checking files…" }
        if model.recentlyDone { return "Done" }
        if model.hasError { return "Needs attention, press to try again" }
        if model.config.folders.isEmpty { return "Add a folder first" }
        guard model.canSync else { return "Review your folders first" }
        return model.lastSuccess.map { "Last: " + $0.formatted(.relative(presentation: .named)) } ?? "Not backed up yet"
    }

    /// The Backup tab: state, progress and the folders.
    private var backup: some View {
        VStack(spacing: 8) {
            row(symbol: model.busy ? "icloud.and.arrow.up.fill" : model.hasError ? "exclamationmark.icloud.fill" : "icloud.fill",
                color: model.hasError && !model.busy ? .red : .accentColor, title: backupTitle, detail: backupDetail) {
                if model.busy { Button("Stop") { model.stop() } }
                else if model.canSync { Button("Back Up Now") { model.syncAll() } }
                Button { model.pane = .folders; model.openMain() } label: { Image(systemName: "gearshape.fill") }.accessibilityLabel("Settings")
            }
            .frame(height: 48)
            // The line above the folders turns into the progress bar.
            Capsule().fill(.white.opacity(0.12)).frame(height: model.busy ? 4 : 1)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(Color.accentColor).frame(width: g.size.width * (fraction ?? 0)).animation(.linear(duration: 0.3), value: fraction)
                    }
                }
                .frame(height: 4)
            if model.config.folders.isEmpty {
                Button("Add Folder…") { model.pane = .folders; model.openMain(); model.addFolder() }.frame(maxHeight: .infinity)
            } else {
                ScrollView { VStack(spacing: 0) { ForEach(model.config.folders) { folderRow($0) } } }.scrollIndicators(.never)
            }
        }
        .buttonStyle(IslandButton())
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
    }

    private func folderRow(_ folder: Folder) -> some View {
        let waiting = folder.enabled && !folder.approved
        return HStack(spacing: 11) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.source)).resizable().frame(width: 30, height: 30).frame(width: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text((folder.source as NSString).lastPathComponent).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                Text(folder.lastError ?? (!folder.enabled ? "Paused" : waiting ? "Review before the first backup" : folder.lastSummary ?? "Ready"))
                    .font(.system(size: 11)).foregroundStyle(folder.lastError != nil ? AnyShapeStyle(.red) : AnyShapeStyle(.white.opacity(0.55)))
            }
            .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if waiting {
                Button("Preview…") { model.pane = .folders; model.openMain(); model.makePreview(folder) }.disabled(model.busy)
            } else if model.destinationExists(folder) {
                Button { model.showInFinder(folder) } label: { Image(systemName: "magnifyingglass") }
                    .help("Show in Finder").accessibilityLabel("Show in Finder")
            }
        }
        .frame(height: IslandState.folderRow)
    }

    private var backupTitle: String { fraction.map { "Backing Up \(percent($0))" } ?? model.statusTitle }
    private var backupDetail: String {
        guard !model.busy, let date = model.lastSuccess else { return model.statusDetail }
        return "Last backup: " + date.formatted(.relative(presentation: .named))
    }

    private func row<B: View>(symbol: String, color: Color, title: String, detail: String, @ViewBuilder buttons: @escaping () -> B) -> some View {
        IslandRow(symbol: symbol, color: color, title: title, detail: detail, buttons: buttons)
    }
}

extension IslandState.Tab {
    var title: String {
        switch self {
        case .home: return "Home"
        case .backup: return "Backup"
        case .clipboard: return "Clipboard"
        case .notes: return "Notes"
        case .calendar: return "Calendar"
        case .battery: return "Battery"
        case .services: return "Dev Services"
        case .audio: return "Audio"
        }
    }
    // The same sign and color as in Settings, in the list of shortcuts and in the messages.
    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .backup: return "icloud.and.arrow.up.fill"
        case .clipboard: return Feature.clipboard.symbol
        case .notes: return Pane.notes.symbol
        case .calendar: return Pane.calendar.symbol
        case .battery: return Pane.battery.symbol
        case .services: return Pane.services.symbol
        case .audio: return Pane.audio.symbol
        }
    }
    var color: Color {
        switch self {
        case .home: return .white
        case .backup: return .blue
        case .clipboard: return Feature.clipboard.color
        case .notes: return Pane.notes.color
        case .calendar: return Pane.calendar.color
        case .battery: return Pane.battery.color
        case .services: return Pane.services.color
        case .audio: return Pane.audio.color
        }
    }
    /// The shortcut that opens it. The ones for Backup and Calendar do something at once.
    var shortcut: ShortcutAction? {
        switch self {
        case .home: return .notch
        case .clipboard: return .clipboard
        case .notes: return .note
        case .battery: return .battery
        case .services: return .services
        case .audio: return .audio
        case .backup, .calendar: return nil
        }
    }
}

extension IslandState.Badge {
    var title: String {
        switch self {
        case .awake: return "Keep Awake is on"
        case .backup: return "Backing up"
        case .done: return "Backup finished"
        case .error: return "The backup needs attention"
        case .meeting: return "Next meeting"
        case .alert: return "Using a lot of battery"
        case .missed: return "Missed messages"
        }
    }
    var tab: IslandState.Tab {
        switch self {
        case .awake, .missed: return .home
        case .backup, .done, .error: return .backup
        case .meeting: return .calendar
        case .alert: return .battery
        }
    }
}

/// The tabs, with their names, under the notch. Two of eight are as wide as one column of the home page.
private struct TabBar: View {
    @EnvironmentObject var state: IslandState
    @EnvironmentObject var shortcuts: Shortcuts
    let go: (IslandState.Tab) -> Void
    @Namespace private var space

    var body: some View {
        HStack(spacing: GaugeRow.gap) {
            ForEach(state.tabs, id: \.self) { tab in
                let selected = state.visibleTab == tab
                Button { go(tab) } label: { Text(tab.title) }
                    .buttonStyle(TabStyle(tab: tab, selected: selected, space: space))
                    .help(tab.shortcut.flatMap { shortcuts[$0] }.map { "\(tab.title)  \($0.symbols.joined())" } ?? tab.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 22).padding(.top, 6)
    }
}

private struct TabStyle: ButtonStyle {
    let tab: IslandState.Tab, selected: Bool, space: Namespace.ID
    func makeBody(configuration: Configuration) -> some View { Item(configuration: configuration, tab: tab, selected: selected, space: space) }

    private struct Item: View {
        let configuration: Configuration, tab: IslandState.Tab, selected: Bool, space: Namespace.ID
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous), lit = hovering && !selected
            VStack(spacing: 3) {
                Image(systemName: tab.symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(tab.color.opacity(selected || lit ? 1 : 0.88))
                    .frame(height: 20).scaleEffect(lit && !IslandMotion.reduced ? 1.12 : 1).accessibilityHidden(true)
                configuration.label.font(.system(size: 10, weight: selected ? .semibold : .medium)).foregroundStyle(.white.opacity(selected ? 1 : lit ? 0.85 : 0.6))
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                // Slides from the last tab to the new one.
                if selected { shape.fill(tab.color.opacity(0.2)).matchedGeometryEffect(id: "selected", in: space) }
                else { shape.fill(.white.opacity(lit ? 0.07 : 0)) }
            }
            .contentShape(shape)
            .scaleEffect(configuration.isPressed && !IslandMotion.reduced ? 0.95 : 1)
            .animation(.easeOut(duration: 0.14), value: hovering)
            .onHover { hovering = $0 }
        }
    }
}

/// The first row of a tab: state on the left, buttons on the right.
struct IslandRow<B: View>: View {
    let symbol: String, color: Color, title: String, detail: String
    @ViewBuilder var buttons: () -> B

    var body: some View {
        HStack(spacing: 11) {
            IconTile(symbol: symbol, color: color, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).monospacedDigit()
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            buttons()
        }
        .frame(maxHeight: .infinity)
    }
}

/// A button of the home page, like the ones in Control Center: the icon lights up while it is on.
private struct Tile: View {
    let title: String, status: String, symbol: String, color: Color, on: Bool
    var progress: Double?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                TileIcon(symbol: symbol, color: color, on: on && progress == nil)
                    .overlay {
                        if let progress {
                            Circle().inset(by: 1.25).trim(from: 0, to: max(0.04, progress)).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90)).animation(.linear(duration: 0.3), value: progress)
                        }
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(status).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).monospacedDigit().minimumScaleFactor(0.85)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(TileStyle(tint: on ? color : nil)).help(status)
        .animation(IslandMotion.reduced ? nil : .snappy(duration: 0.25), value: on)
    }
}

private struct TileIcon: View {
    let symbol: String, color: Color, on: Bool
    /// Over a light color white can't be read.
    var ink = Color.white
    var body: some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(on ? ink : .white.opacity(0.75))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 32, height: 32)
            .background(on ? color : .white.opacity(0.14), in: Circle())
    }
}

struct TileStyle: ButtonStyle {
    let tint: Color?
    var radius: CGFloat = 16
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration, tint: tint, radius: radius) }

    private struct Tile: View {
        let configuration: Configuration, tint: Color?, radius: CGFloat
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous), light = configuration.isPressed ? 0.09 : hovering ? 0.05 : 0
            configuration.label
                .background(tint.map { $0.opacity(0.22 + light) } ?? .white.opacity(0.09 + light), in: shape)
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !IslandMotion.reduced ? 0.97 : 1)
                .animation(.easeOut(duration: 0.12), value: light)
                .onHover { hovering = $0 }
        }
    }
}

struct IslandButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
            .padding(.horizontal, 12).frame(height: 28)
            .background(.white.opacity(configuration.isPressed ? 0.3 : 0.16), in: Capsule())
            .contentShape(Capsule())
    }
}
