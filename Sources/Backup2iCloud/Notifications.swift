import AppKit
import SwiftUI
import SyncEngine

/// What the notch can tell about, each with its own switch. The names are saved in the settings.
enum NoticeKind: String, CaseIterable, Identifiable {
    case clipboard, meeting, docker, backup, claude, awake, battery, heat, audio, sound, storage
    var id: Self { self }

    var title: String {
        switch self {
        case .clipboard: return "Copied"
        case .meeting: return "Meetings"
        case .docker: return "Docker"
        case .backup: return "Backup"
        case .claude: return "Claude Limits"
        case .awake: return "Keep Awake"
        case .battery: return "Battery"
        case .heat: return "Heat and Load"
        case .audio: return "Audio Router"
        case .sound: return "Sound Output"
        case .storage: return "Storage"
        }
    }
    var detail: String {
        switch self {
        case .clipboard: return "What you just copied, with a button to open it"
        case .meeting: return "Shortly before a meeting and when it starts, with a button to join"
        case .docker: return "A container stopped on its own or isn’t healthy"
        case .backup: return "A backup finished or failed"
        case .claude: return "At 80% and 95% of a limit, and when it resets"
        case .awake: return "Five minutes before it ends, or when it turns itself off"
        case .battery: return "Charger connected or removed, 20%, 10% and fully charged"
        case .heat: return "Above \(degrees(95)) or fully busy for three minutes, with the app that causes it"
        case .audio: return "A rule changed the microphone, or Bluetooth went to call quality"
        case .sound: return "When the sound moves to other headphones or speakers"
        case .storage: return "Once, when less than 10% is free"
        }
    }
    var symbol: String {
        switch self {
        case .clipboard: return Feature.clipboard.symbol
        case .meeting: return Feature.calendar.symbol
        case .docker: return Feature.services.symbol
        case .backup: return Feature.backup.symbol
        case .claude: return Feature.claude.symbol
        case .awake: return Feature.awake.symbol
        case .battery: return Feature.battery.symbol
        case .heat: return Feature.temperature.symbol
        case .audio: return Feature.audio.symbol
        case .sound: return "speaker.wave.2.fill"
        case .storage: return "internaldrive.fill"
        }
    }
    var color: Color {
        switch self {
        case .clipboard: return Feature.clipboard.color
        case .meeting: return Feature.calendar.color
        case .docker: return Feature.services.color
        case .backup: return Feature.backup.color
        case .claude: return Feature.claude.color
        case .awake: return Feature.awake.color
        case .battery: return Feature.battery.color
        case .heat: return Feature.temperature.color
        case .audio: return Feature.audio.color
        case .sound: return .pink
        case .storage: return .gray
        }
    }
    /// The feature it belongs to is on.
    func isAvailable(_ settings: Appearance.Settings) -> Bool {
        switch self {
        case .clipboard: return settings.clipboard
        case .meeting: return settings.calendar
        case .docker: return settings.services
        case .backup: return settings.backup
        case .claude: return settings.claude
        case .awake: return settings.awake
        case .battery: return settings.power
        case .heat: return settings.temperature || settings.stats
        case .audio: return settings.audio
        case .sound, .storage: return true
        }
    }
}

extension Appearance.Settings {
    func isOn(_ kind: NoticeKind) -> Bool { kind == .clipboard ? clipboardMessage : !noticesOff.contains(kind.rawValue) }
    func wants(_ kind: NoticeKind) -> Bool { island && kind.isAvailable(self) && isOn(kind) }
}

/// Shown under the notch.
struct IslandMessage: Notice {
    enum Icon {
        case symbol(String, Color)
        case clip(ClipItem)
        case battery(Int, BatteryReading.Verdict)
        case ring(String, Double, RingIcon.Paint)
        case app(String)
    }
    struct Action: Identifiable {
        let title: String
        var run: @MainActor () -> Void
        var id: String { title }
    }

    var id = UUID()
    var date = Date()
    /// Nil for answers to something the user just did, which have no switch.
    var kind: NoticeKind?
    var key = UUID().uuidString
    let caption: String
    let title: String
    let icon: Icon
    /// The complete text, when the title is too short for it.
    var more: String?
    /// Where a click on the message leads.
    var tab: IslandState.Tab?
    var actions: [Action] = []
    var stays = false
    var quiet = false
    var seconds = 4.0

    static let picture: CGFloat = 120, text: CGFloat = 44, buttons: CGFloat = 28, gap: CGFloat = 10
    /// The height that pointing to the message adds.
    var extra: CGFloat { (hasPicture ? Self.picture + Self.gap : 0) + (more != nil ? Self.text + Self.gap : 0) + (actions.isEmpty ? 0 : Self.buttons + Self.gap) }
    var hasPicture: Bool { clip?.kind == .image }
    var clip: ClipItem? { if case .clip(let item) = icon { return item } else { return nil } }
    var color: Color {
        switch icon {
        case .symbol(_, let color): return color
        case .battery(let percent, let verdict): return verdict == .onBattery ? (percent <= 20 ? .red : .gray) : verdict.batteryColor
        case .ring(_, _, .fill(let color, _)): return color
        case .ring: return .orange
        case .clip, .app: return .gray
        }
    }
}

// MARK: - Showing

/// Keeps the messages: which one is under the notch, which ones wait on the home page.
@MainActor
final class Notifier: ObservableObject {
    @Published private(set) var queue = NoticeQueue<IslandMessage>()
    /// The island is closed and on screen.
    var canShow: () -> Bool = { false }
    /// Seconds since the last key, click or movement.
    var idle: () -> Double = { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) }
    var fullScreen: () -> Bool = { NSApp.currentSystemPresentationOptions.contains(.fullScreen) }
    var example: (NoticeKind) -> IslandMessage? = { _ in nil }
    private let appearance: Appearance
    private var timer: DispatchWorkItem?
    private var seconds = 0.0
    private var holding = false

    init(appearance: Appearance) { self.appearance = appearance }

    func post(_ message: IslandMessage) {
        guard message.kind.map(appearance.settings.wants) ?? true else { return }
        // In full screen only problems show, and what the user asked for.
        queue.post(message, visible: canShow() && (message.quiet || !fullScreen()), seen: seen)
        if queue.passing?.id == message.id { wait(message.seconds) } else if queue.passing == nil { timer?.cancel() }
        if message.clip == nil { AccessibilityNotification.Announcement("\(message.caption): \(message.title)").post() }
    }

    /// Someone used the Mac while the message was there.
    private var seen: Bool { idle() < seconds }

    private func wait(_ seconds: Double) {
        self.seconds = seconds
        timer?.cancel()
        guard !holding else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.queue.passing != nil else { return }
            self.queue.end(seen: self.seen)
        }
        timer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// The pointer is on the message.
    func hold(_ on: Bool) {
        holding = on
        if on { timer?.cancel() } else if queue.passing != nil { wait(1.2) }
    }

    /// The user opened the island, so the short message has done its job.
    func end() {
        timer?.cancel()
        if queue.passing != nil { queue.end(seen: true) }
    }
    func close(_ message: IslandMessage) { queue.close(message.id) }
    func resolve(_ key: String) { if queue.passing?.key == key || queue.waiting.contains(where: { $0.key == key }) { queue.resolve(key) } }
    func clearMissed() { if !queue.missed.isEmpty { queue.clearMissed() } }
    func perform(_ action: IslandMessage.Action, of message: IslandMessage) {
        queue.close(message.id)
        action.run()
    }
    /// After a switch was turned off.
    func clean() {
        let wants = appearance.settings.wants
        if queue.waiting.contains(where: { $0.kind.map { !wants($0) } ?? false }) { queue.remove { $0.kind.map { !wants($0) } ?? false } }
    }
    /// Shows what a message looks like; its buttons only close it.
    func tryOut(_ kind: NoticeKind) {
        guard var message = example(kind) else { return }
        message.kind = nil
        message.key = "example"
        message.quiet = true
        message.stays = false
        message.seconds = 6
        message.actions = message.actions.map { .init(title: $0.title) {} }
        post(message)
    }
}

// MARK: - Messages

@MainActor
extension IslandMessage {
    /// The answer to a shortcut or a button.
    static func note(_ caption: String, _ title: String, _ symbol: String, _ color: Color) -> Self {
        .init(caption: caption, title: title, icon: .symbol(symbol, color), quiet: true, seconds: 2)
    }

    static func charging(_ r: BatteryReading, _ verdict: BatteryReading.Verdict) -> Self {
        .init(kind: .battery, key: "battery", caption: verdict.title, title: [r.headline(verdict), r.adapterWatts.map { "\($0) W adapter" }].compactMap { $0 }.joined(separator: " · "),
              icon: .battery(r.percent, verdict), tab: .battery)
    }
    static func battery(_ event: BatteryWatch.Event, _ r: BatteryReading) -> Self? {
        func make(_ caption: String, _ title: String, _ verdict: BatteryReading.Verdict = .onBattery) -> Self {
            .init(kind: .battery, key: "battery", caption: caption, title: title, icon: .battery(r.percent, verdict), tab: .battery)
        }
        let saving = ProcessInfo.processInfo.isLowPowerModeEnabled
        let saver = saving ? [] : [Action(title: "Low Power Mode…") { NSWorkspace.shared.open(PowerMonitor.settings) }]
        switch event {
        case .plugged: return nil
        case .unplugged: return make("On Battery", "Charger disconnected")
        case .full: return make("Fully Charged", "You can disconnect the charger", .full)
        case .low:
            var message = make("Low Battery", r.timeText.map { "About \($0) left" } ?? "Connect the charger soon")
            message.actions = saver
            message.seconds = 6
            return message
        case .veryLow:
            var message = make("Very Low Battery", r.timeText.map { "Only \($0) left" } ?? "Connect the charger now")
            message.actions = saver
            message.stays = true
            return message
        }
    }
    static func energy(_ app: PowerMonitor.AppUse) -> Self {
        // Has its own switch in the Battery settings.
        .init(key: "energy", caption: "Using a lot of battery", title: "\(app.name) · \(watts(app.watts))", icon: .symbol("flame.fill", .orange), tab: .battery, seconds: 6)
    }
    static func load(_ event: LoadWatch.Event, _ value: Double, _ app: String?) -> Self {
        let hot = event == .hot, number = hot ? degrees(value) : percent(value)
        return .init(kind: .heat, key: "load", caption: hot ? "Your Mac Is Hot" : "The Processor Is Fully Busy", title: [number, app].compactMap { $0 }.joined(separator: " · "),
                     icon: hot ? .ring("thermometer.high", value / SystemReadings.hottest, .scale(SystemReadings.heatScale)) : .ring("cpu.fill", value, .fill(.orange, .red)),
                     tab: .home, actions: [.init(title: "Activity Monitor") {
                         if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") { NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                     }], seconds: 6)
    }
    static func routed(_ rule: AudioRule, _ summary: String, undo: @escaping @MainActor () -> Void) -> Self {
        .init(kind: .audio, key: "audio", caption: rule.name, title: summary, icon: .app(rule.id), tab: .audio, actions: [.init(title: "Undo", run: undo)])
    }
    static func missing(_ rule: AudioRule, _ names: [String]) -> Self {
        .init(kind: .audio, key: "audio", caption: rule.name, title: names.joined(separator: ", ") + (names.count == 1 ? " isn’t connected" : " aren’t connected"), icon: .app(rule.id), tab: .audio)
    }
    static func callQuality(_ headset: AudioDevice, better: AudioDevice?, use: @escaping @MainActor (AudioDevice) -> Void) -> Self {
        .init(kind: .audio, key: "quality", caption: headset.name, title: "Now in call quality", icon: .symbol(headset.symbol, .orange),
              more: "An app uses their microphone, and Bluetooth has no room for good sound at the same time.", tab: .audio,
              actions: better.map { device in [.init(title: "Use \(device.name)") { use(device) }] } ?? [], seconds: 8)
    }
    /// `better`: the output became the microphone too, and this one would keep the good sound.
    static func sound(_ output: AudioDevice, better: AudioDevice? = nil, use: @escaping @MainActor (AudioDevice) -> Void = { _ in }) -> Self {
        .init(kind: .sound, key: "sound", caption: better == nil ? "Sound Output" : "Sound Output and Microphone", title: output.name, icon: .symbol(output.symbol, .pink), tab: .audio,
              actions: [better.map { device in .init(title: "Use \(device.name)") { use(device) } } ?? .init(title: "Sound Settings") { openSettings("com.apple.Sound-Settings.extension") }],
              seconds: better == nil ? 3 : 5)
    }
    static func storage(_ free: Int64, _ used: Double) -> Self {
        .init(kind: .storage, key: "storage", caption: "Storage Almost Full", title: "\(bytes(free)) available", icon: .ring("internaldrive.fill", used, .fill(.red, .orange)), tab: .home,
              actions: [.init(title: "Storage Settings") { openSettings("com.apple.settings.Storage") }], seconds: 6)
    }
    static func container(_ service: DevService, _ trouble: DevMonitor.Trouble, _ reason: String, restart: @escaping @MainActor () -> Void, logs: @escaping @MainActor () -> Void) -> Self {
        let what = trouble == .stopped ? "stopped" : trouble == .restarting ? "keeps restarting" : "isn’t healthy"
        return .init(kind: .docker, key: "docker/" + service.id, caption: [service.project ?? "Docker", reason].joined(separator: " · "), title: "\(service.name) \(what)",
                     icon: .symbol("shippingbox.fill", .red), tab: .services, actions: [.init(title: "Restart", run: restart), .init(title: "Logs", run: logs)], stays: true)
    }
    static func containers(_ services: [DevService]) -> Self {
        .init(kind: .docker, key: "docker", caption: "Docker", title: "\(services.count) containers stopped", icon: .symbol("shippingbox.fill", .red),
              more: services.map(\.name).joined(separator: ", "), tab: .services, stays: true)
    }
    static func limit(_ event: LimitWatch.Event) -> Self {
        func make(_ limit: ClaudeLimit, _ title: String, _ a: Color, _ b: Color) -> Self {
            let session = limit.id == "session"
            return .init(kind: .claude, key: "claude/" + limit.id, caption: session ? "Claude session" : limit.title.replacingOccurrences(of: "This Week", with: "Claude week"), title: title,
                         icon: .ring(session ? "sparkle" : "calendar", limit.used, .fill(a, b)), tab: .home, seconds: 5)
        }
        switch event {
        case .reached(let limit):
            let high = limit.used >= 0.95
            return make(limit, "\(percent(limit.used)) used" + (limit.resets == nil ? "" : ", " + claudeResetText(limit).lowercased()), high ? .red : .orange, high ? .orange : .yellow)
        case .reset(let limit): return make(limit, "Started again, \(percent(1 - limit.used)) available", .green, .mint)
        }
    }
    /// `join` and `show` get the first one; meetings at the same time come together.
    static func meeting(_ moment: MeetingWatch.Moment, _ meetings: [Meeting], now: Date = Date(), join: @escaping @MainActor (Meeting) -> Void, show: @escaping @MainActor (Meeting) -> Void) -> Self? {
        guard let first = meetings.first(where: { $0.link != nil }) ?? meetings.first else { return nil }
        let minutes = first.minutes(now), others = meetings.filter { $0.id != first.id }
        return .init(kind: .meeting, key: "meeting", caption: (moment == .start ? "Starting Now" : "In \(minutes) \(minutes == 1 ? "Minute" : "Minutes")") + " · " + (first.place ?? first.calendarName),
                     title: first.title + (others.isEmpty ? "" : " and \(others.count) more"), icon: .symbol(first.symbol, first.tint), more: others.isEmpty ? nil : "At the same time: " + others.map(\.title).joined(separator: ", "), tab: .calendar,
                     actions: (first.link.map { link in [.init(title: "Join \(link.service)") { join(first) }] } ?? []) + [.init(title: "Open in Calendar") { show(first) }], seconds: 10)
    }
    static func backup(_ result: Model.Finished, show: @escaping @MainActor () -> Void, retry: @escaping @MainActor () -> Void) -> Self {
        if let error = result.error {
            return .init(kind: .backup, key: "backup", caption: "Backup Failed", title: error, icon: .symbol("exclamationmark.icloud.fill", .red), more: error.count > 40 ? error : nil, tab: .backup,
                         actions: [.init(title: "Retry", run: retry)], stays: true)
        }
        let title = result.copied > 0 ? "\(result.copied.formatted()) \(result.copied == 1 ? "file" : "files") copied, \(bytes(result.bytes))"
            : result.deleted > 0 ? "\(result.deleted.formatted()) \(result.deleted == 1 ? "file" : "files") removed" : "Everything was already up to date"
        return .init(kind: .backup, key: "backup", caption: "Backup Finished", title: title, icon: .symbol("checkmark.icloud.fill", .green), tab: .backup, actions: [.init(title: "Show in Finder", run: show)])
    }
    static func awakeEnding(extend: @escaping @MainActor () -> Void, keep: @escaping @MainActor () -> Void) -> Self {
        .init(kind: .awake, key: "awake", caption: "Keep Awake", title: "Ends in 5 minutes", icon: .symbol("cup.and.saucer.fill", .orange), tab: .home,
              actions: [.init(title: "+1 Hour", run: extend), .init(title: "Until I Turn It Off", run: keep)], seconds: 10)
    }
    static func awakeStopped(_ why: String) -> Self {
        .init(kind: .awake, key: "awake", caption: "Keep Awake", title: why, icon: .symbol("moon.zzz.fill", .gray), tab: .home)
    }
    /// `answer`: chosen from the list with the keyboard, so it has no switch.
    static func copied(_ item: ClipItem, answer: Bool, convert: @escaping @MainActor (String) -> Void) -> Self {
        var message = Self(kind: answer ? nil : .clipboard, key: "copied", caption: "Copied", title: item.title, icon: .clip(item), tab: .clipboard, quiet: true, seconds: 2.2)
        if let link = item.link { message.actions = [.init(title: "Open") { NSWorkspace.shared.open(link) }] }
        else if let color = item.color {
            let other = item.title.hasPrefix("#") ? color.rgb : color.hex
            message.actions = [.init(title: "Copy \(other)") { convert(other) }]
        } else if !item.files.isEmpty { message.actions = [.init(title: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(item.files) }] }
        else if item.kind == .text, item.title.count > 40 { message.more = item.title }
        return message
    }

    private static func openSettings(_ pane: String) { if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) } }
}

extension AppDelegate {
    /// Turns what happens on the Mac into messages.
    func connectNotices() {
        let notifier = notifier
        clipboard.onCopy = { [weak self] item, answer in notifier.post(.copied(item, answer: answer) { self?.clipboard.copy($0) }) }
        power.onPlug = { notifier.post(.charging($0, $1)) }
        power.onAlert = { notifier.post(.energy($0)) }
        power.onProblem = { notifier.post(.note("Low Power Mode", "It couldn’t be changed", "leaf.fill", .gray)) }
        power.onMoment = { event, reading in
            // Connecting the charger solves a low battery at once; the message about it comes with the first real numbers.
            if event == .plugged { notifier.resolve("battery") } else if let message = IslandMessage.battery(event, reading) { notifier.post(message) }
        }
        load.onLoad = { notifier.post(.load($0, $1, $2)) }
        storage.onLow = { notifier.post(.storage($0, $1)) }
        audio.onOutput = { [weak self] output in
            guard let self else { return }
            let shared = self.appearance.settings.audio && self.audio.state.sharedHeadset != nil
            notifier.post(.sound(output, better: shared ? self.audio.state.betterMicrophone : nil) { self.audio.use(input: $0.id) })
        }
        audio.onApplied = { [weak self] rule in if let audio = self?.audio { notifier.post(.routed(rule, audio.applied(rule)) { audio.undo(rule) }) } }
        audio.onMissing = { notifier.post(.missing($0, $1)) }
        audio.onCallQuality = { [weak self] headset in
            guard let audio = self?.audio, let headset else { return notifier.resolve("quality") }
            notifier.post(.callQuality(headset, better: audio.state.betterMicrophone) { audio.use(input: $0.id) })
        }
        meetings.onMoment = { [weak self] moment, list in
            guard let meetings = self?.meetings, let message = IslandMessage.meeting(moment, list, join: { meetings.join($0) }, show: { meetings.show($0) }) else { return }
            notifier.post(message)
        }
        meetings.onQuiet = { notifier.resolve("meeting") }
        claude.onLimit = { notifier.post(.limit($0)) }
        dev.onTrouble = { [weak self] in self?.tell($0, $1, $2) }
        dev.onManyStopped = { notifier.post(.containers($0)) }
        dev.onSolved = { notifier.resolve("docker/" + $0) }
        model.onStart = { notifier.resolve("backup") }
        model.onFinish = { [weak self] result in
            notifier.post(.backup(result, show: { if let first = result.folders.first { self?.model.showInFinder(first) } }, retry: { self?.model.syncAll() }))
        }
        awake.onStop = { [weak self] in if let why = self?.awake.message { notifier.post(.awakeStopped(why)) } }
        awake.onEnding = { [weak self] in
            guard let awake = self?.awake else { return }
            @MainActor func answer(_ change: () -> Void) { change(); notifier.post(.note("Keep Awake", awake.statusText, "cup.and.saucer.fill", .orange)) }
            notifier.post(.awakeEnding(extend: { answer { awake.extend(hours: 1) } }, keep: { answer { awake.start(hours: nil) } }))
        }
        notifier.example = { [weak self] in self?.example($0) }
    }

    private func tell(_ service: DevService, _ trouble: DevMonitor.Trouble, _ reason: String) {
        notifier.post(.container(service, trouble, reason, restart: { [weak self] in
            guard let self else { return }
            self.notifier.post(.note("Docker", "Restarting \(service.name)…", "arrow.clockwise", .cyan))
            self.dev.restart(service) { good in
                if good { self.notifier.post(.note("Docker", "\(service.name) is running", "checkmark.circle.fill", .green)) }
                else { self.tell(service, .stopped, "it didn’t start") }
            }
        }, logs: { [weak self] in self?.dev.openLogs(service) }))
    }

    private func example(_ kind: NoticeKind) -> IslandMessage? {
        var reading = power.reading ?? BatteryReading()
        switch kind {
        case .clipboard: return clipboard.history.items.first.map { .copied($0, answer: false) { _ in } } ?? .note("Copied", "What you copy appears here", "doc.on.clipboard.fill", .purple)
        case .meeting:
            let start = Date().addingTimeInterval(Double(appearance.settings.meetingLead) * 60)
            return .meeting(.soon, [Meeting(event: "example", title: "Weekly Review", start: start, end: start.addingTimeInterval(1800), calendarName: "Work", link: URL(string: "https://zoom.us/j/1").map { JoinLink(service: "Zoom", url: $0) })], join: { _ in }, show: { _ in })
        case .docker: return .container(DevService(kind: .container, id: "example", name: "redis", detail: "", running: false), .stopped, "exit code 1", restart: {}, logs: {})
        case .backup: return .backup(.init(copied: 128, bytes: 38_000_000), show: {}, retry: {})
        case .claude: return .limit(.reached(ClaudeLimit(id: "session", title: "", used: 0.8, resets: Date().addingTimeInterval(4300))))
        case .awake: return .awakeEnding(extend: {}, keep: {})
        case .battery:
            reading.percent = 20
            return .battery(.low, reading)
        case .heat: return .load(.hot, 97, "Xcode")
        case .audio: return .callQuality(AudioDevice(id: "example", name: "AirPods Pro", kind: .bluetooth, output: true), better: audio.state.betterMicrophone) { _ in }
        case .sound: return .sound(audio.state.device(audio.state.output) ?? AudioDevice(id: "example", name: "AirPods Pro", kind: .bluetooth, output: true))
        case .storage: return .storage(38_000_000_000, 0.92)
        }
    }
}

// MARK: - Views

private struct MessageIcon: View {
    let icon: IslandMessage.Icon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .symbol(let name, let color): IconTile(symbol: name, color: color, size: size)
        case .clip(let item): ClipIcon(item: item, size: size)
        case .battery(let percent, let verdict): BatteryGlyph(percent: percent, verdict: verdict, height: size * 0.55, saving: ProcessInfo.processInfo.isLowPowerModeEnabled).frame(minWidth: size)
        case .ring(let symbol, let fraction, let paint): RingIcon(symbol: symbol, fraction: fraction, paint: paint, size: size + 2)
        case .app(let id): AppIcon(id: id, size: size)
        }
    }
}

private struct CloseButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.white.opacity(0.75))
                .frame(width: 20, height: 20).background(.white.opacity(0.16), in: Circle())
                // Easy to hit: a click beside it would open the message instead.
                .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(-8).help("Close").accessibilityLabel("Close")
    }
}

/// Under the notch: what happened. Pointing to it keeps it there and shows what can be done.
struct MessageView: View {
    @EnvironmentObject var state: IslandState
    @EnvironmentObject var notifier: Notifier
    let item: IslandMessage

    var body: some View {
        let others = item.stays ? notifier.queue.problems.count - 1 : 0
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MessageIcon(icon: item.icon, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.caption + (others > 0 ? " · \(others) more" : "")).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.55))
                    Text(item.title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if case .battery(let percent, _) = item.icon {
                    Text("\(percent)%").font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(item.color == .gray ? .white : item.color)
                }
                if item.stays || state.held { CloseButton { notifier.close(item) } }
                else if item.clip != nil { Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(.green) }
            }
            .frame(height: IslandState.messageHeight - 8)
            if state.held, item.extra > 0 {
                VStack(spacing: IslandMessage.gap) {
                    if let clip = item.clip, item.hasPicture { ClipPicture(item: clip) }
                    if let more = item.more {
                        Text(more).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(3)
                            .frame(maxWidth: .infinity, minHeight: IslandMessage.text, maxHeight: IslandMessage.text, alignment: .topLeading)
                    }
                    if !item.actions.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(Array(item.actions.enumerated()), id: \.element.id) { i, action in
                                Button(action.title) { notifier.perform(action, of: item) }.buttonStyle(MessageButton(primary: i == 0))
                            }
                        }
                        .frame(height: IslandMessage.buttons)
                    }
                }
                .transition(IslandMotion.contents)
            }
        }
        .padding(.horizontal, 18)
        .frame(maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { state.choose(item) }
        .accessibilityElement(children: .contain)
    }
}

private struct MessageButton: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.85)
            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background((primary ? Color.accentColor : .white.opacity(0.18)).opacity(configuration.isPressed ? 0.7 : 1), in: Capsule())
            .contentShape(Capsule())
    }
}

/// A larger look at a copied picture, made only when the user points to it.
private struct ClipPicture: View {
    let item: ClipItem
    @State private var image: NSImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ZStack {
            shape.fill(.white.opacity(0.08))
            if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous)).padding(4).transition(.opacity) }
        }
        .frame(height: IslandMessage.picture)
        .accessibilityLabel("Picture, \(item.detail)")
        .task {
            guard let data = item.imageData, let small = await Task.detached(operation: { ClipItem.smaller(data, pixels: 640) }).value else { return }
            withAnimation(.easeOut(duration: 0.15)) { image = NSImage(cgImage: small, size: .zero) }
        }
    }
}

/// The home page: problems, and what appeared while the user was away.
struct NoticeList: View {
    @EnvironmentObject var notifier: Notifier

    var body: some View {
        ScrollView {
            VStack(spacing: IslandState.noticeGap) {
                ForEach(notifier.queue.waiting) { NoticeRow(item: $0).frame(height: IslandState.noticeRow).transition(.opacity) }
            }
        }
        .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
    }
}

private struct NoticeRow: View {
    @EnvironmentObject var notifier: Notifier
    @EnvironmentObject var state: IslandState
    let item: IslandMessage

    var body: some View {
        HStack(spacing: 10) {
            MessageIcon(icon: item.icon, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                Text(item.caption + " · " + item.date.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1).help(item.more ?? item.title)
            Spacer(minLength: 0)
            ForEach(item.actions) { action in
                Button(action.title) { notifier.perform(action, of: item) }.buttonStyle(IslandButton()).scaleEffect(0.86)
            }
            CloseButton { withAnimation(IslandMotion.tab) { notifier.close(item) } }
        }
        .padding(.horizontal, 10).frame(maxHeight: .infinity)
        .background(item.stays ? item.color.opacity(0.22) : .white.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { if let tab = item.tab, tab != .home { withAnimation(IslandMotion.tab) { state.tab = tab } } }
    }
}

// MARK: - Settings

struct NoticesPane: View {
    @EnvironmentObject var appearance: Appearance
    @EnvironmentObject var notifier: Notifier

    var body: some View {
        Form {
            if !appearance.showsIsland {
                Section {
                    Label(appearance.settings.island ? "Notifications appear around the notch, and none of your displays has one now." : "Notifications appear around the notch. Turn on the Dynamic Island in Appearance to see them.",
                          systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange)
                }
            }
            Section {
                ForEach(NoticeKind.allCases.filter { $0.isAvailable(appearance.settings) }) { kind in
                    HStack(spacing: 10) {
                        SettingsIcon(symbol: kind.symbol, color: kind.color, size: 26)
                        RowLabel(kind.title, kind.detail)
                        Spacer()
                        Button("Preview") { notifier.tryOut(kind) }.controlSize(.small).disabled(!appearance.showsIsland)
                            .help("Shows an example under the notch").accessibilityLabel("Preview \(kind.title)")
                        Toggle(kind.title, isOn: binding(kind)).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                    }
                }
            } footer: {
                Footnote("Point to a message to keep it and to see its buttons; click it to open its tab. Problems stay until you close them or they are solved. What appears while you’re away waits on the Home tab. In full screen only problems appear.")
            }
        }
        .formStyle(.grouped)
    }

    private func binding(_ kind: NoticeKind) -> Binding<Bool> {
        guard kind != .clipboard else { return appearance.binding(\.clipboardMessage) }
        return Binding { appearance.settings.isOn(kind) } set: { on in
            appearance.change { if on { $0.noticesOff.remove(kind.rawValue) } else { $0.noticesOff.insert(kind.rawValue) } }
        }
    }
}
