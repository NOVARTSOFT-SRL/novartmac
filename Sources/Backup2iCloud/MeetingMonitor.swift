import AppKit
import EventKit
import SwiftUI
import SyncEngine

/// Where the meetings come from. Trials use their own, so they never read the user's calendar.
@MainActor
protocol CalendarSource: AnyObject {
    var access: MeetingMonitor.Access { get }
    /// Something changed in any calendar.
    var onChange: () -> Void { get set }
    func ask() async
    func read(from: Date, to: Date) async -> ([MeetingCalendar], [Meeting])
}

/// The Mac's own calendars, with every account added in System Settings: iCloud, Google, Exchange and others. Only reads.
@MainActor
final class SystemCalendar: CalendarSource {
    var onChange: () -> Void = {}
    private var reader = Reader()
    private var observer: Any?

    init() {
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.onChange() } }
    }

    var access: MeetingMonitor.Access {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .allowed
        case .notDetermined: return .notAsked
        default: return .needsSettings
        }
    }
    func ask() async {
        await reader.ask()
        // One made before the permission may stay empty.
        reader = Reader()
    }
    func read(from: Date, to: Date) async -> ([MeetingCalendar], [Meeting]) { await reader.read(from: from, to: to) }

    /// Reading can take a while with many calendars, so it doesn't happen on the main thread.
    private actor Reader {
        private let store = EKEventStore()

        func ask() async { _ = try? await store.requestFullAccessToEvents() }

        func read(from: Date, to: Date) -> ([MeetingCalendar], [Meeting]) {
            let calendars = store.calendars(for: .event)
            guard !calendars.isEmpty else { return ([], []) }
            let list = calendars.map { MeetingCalendar(id: $0.calendarIdentifier, name: $0.title, account: $0.source?.title ?? "Other", color: Self.color($0)) }
            let events = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: calendars))
            return (list, events.compactMap(Self.meeting))
        }

        private static func meeting(_ e: EKEvent) -> Meeting? {
            guard !e.isAllDay, e.status != .canceled, let start = e.startDate, let end = e.endDate, let calendar = e.calendar,
                  e.attendees?.first(where: \.isCurrentUser)?.participantStatus != .declined else { return nil }
            let title = e.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", place = e.location?.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces)
            return Meeting(event: e.calendarItemIdentifier, title: title.isEmpty ? "No title" : title, start: start, end: end, calendar: calendar.calendarIdentifier, calendarName: calendar.title, color: color(calendar),
                           // An address of a web page is not a place.
                           place: place.flatMap { $0.isEmpty || $0.contains("://") ? nil : $0 }, link: JoinLink.find(in: [e.url?.absoluteString, e.location, e.notes]))
        }
        private static func color(_ calendar: EKCalendar) -> Meeting.Color {
            guard let c = calendar.color?.usingColorSpace(.sRGB) else { return .init(red: 0.3, green: 0.6, blue: 1) }
            return .init(red: c.redComponent, green: c.greenComponent, blue: c.blueComponent)
        }
    }
}

/// Knows the meetings of the next days. Reads them when a calendar changes and wakes up only when there is something to say.
@MainActor
final class MeetingMonitor: ObservableObject {
    enum Access { case allowed, notAsked, needsSettings }

    @Published private(set) var access = Access.notAsked
    @Published private(set) var calendars: [MeetingCalendar] = []
    /// The next seven days, without the calendars that are turned off.
    @Published private(set) var upcoming: [Meeting] = []
    @Published private(set) var featured: Meeting?
    /// Starts within 15 minutes or has just started, so it shows beside the closed notch.
    @Published private(set) var near: Meeting?
    @Published private(set) var minutes = 0
    @Published private(set) var loaded = false
    /// Headings in the list, which decide its height.
    private(set) var days = 0
    var onMoment: (MeetingWatch.Moment, [Meeting]) -> Void = { _, _ in }
    /// Nobody has to join anything now.
    var onQuiet: () -> Void = {}
    var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    private let source: CalendarSource
    private var all: [Meeting] = [], hidden: Set<String> = [], lead: TimeInterval = 300
    private(set) var enabled = false
    private var watch = MeetingWatch()
    private var timer: Timer?, reading: Task<Void, Never>?, observers: [(NotificationCenter, Any)] = []

    init(source: CalendarSource? = nil) { self.source = source ?? SystemCalendar() }

    func configure(enabled: Bool, hidden: Set<String>, lead: Int) {
        let changed = hidden != self.hidden || TimeInterval(lead * 60) != self.lead
        self.hidden = hidden
        self.lead = TimeInterval(lead * 60)
        guard enabled != self.enabled else {
            if changed, enabled { look() }
            return
        }
        self.enabled = enabled
        if enabled { start() } else { stop() }
    }

    private func start() {
        source.onChange = { [weak self] in self?.refresh(after: 1) }
        // The timer doesn't run while the Mac sleeps, and the list always reaches seven days ahead.
        let work = NSWorkspace.shared.notificationCenter, center = NotificationCenter.default
        observers = [(work, NSWorkspace.didWakeNotification), (center, .NSCalendarDayChanged), (center, .NSSystemClockDidChange), (center, .NSSystemTimeZoneDidChange)].map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.look()
                    self?.refresh(after: 1)
                }
            })
        }
        refreshAccess()
        refresh()
    }

    private func stop() {
        source.onChange = {}
        observers.forEach { $0.removeObserver($1) }
        observers = []
        reading?.cancel()
        timer?.invalidate()
        timer = nil
        all = []
        calendars = []
        loaded = false
        look()
    }

    /// The permission can change in System Settings at any time.
    func refreshAccess() {
        guard enabled, source.access != access else { return }
        access = source.access
        if access == .allowed { refresh() } else {
            all = []
            loaded = false
            look()
        }
    }
    func requestAccess() {
        Task {
            await source.ask()
            refreshAccess()
            // Refused in the question of macOS; from now on only System Settings can change it.
            if access == .notAsked { access = .needsSettings }
        }
    }
    func openSettings() { _ = open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars")!) }

    /// Changes often come in groups, for example while an account is being updated.
    private func refresh(after seconds: Double = 0) {
        guard enabled, source.access == .allowed else { return }
        reading?.cancel()
        reading = Task {
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled else { return }
            let now = Date(), end = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: now)) ?? now.addingTimeInterval(604_800)
            let (calendars, meetings) = await source.read(from: now, to: end)
            guard !Task.isCancelled, enabled else { return }
            if self.calendars != calendars { self.calendars = calendars }
            all = meetings
            if !loaded { loaded = true }
            look()
        }
    }

    /// Works out what to show now and when to look again.
    private func look() {
        let now = Date(), list = enabled ? Agenda.upcoming(all, hidden: hidden, now: now) : []
        // Set first: the island measures the list when the published values change.
        days = MeetingDays(list, now: now).days.count
        if upcoming != list { upcoming = list }
        let featured = Agenda.featured(list, now: now), near = Agenda.near(list, now: now), minutes = near?.minutes(now) ?? 0
        if self.featured != featured { self.featured = featured }
        if self.near != near { self.near = near }
        if self.minutes != minutes { self.minutes = minutes }
        if let (moment, meetings) = watch.check(list, lead: lead, now: now) { onMoment(moment, meetings) } else if near == nil { onQuiet() }

        timer?.invalidate()
        timer = nil
        guard let next = Agenda.nextChange(list, lead: lead, now: now) else { return }
        let t = Timer(fire: next.addingTimeInterval(0.05), interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// The one on the home page: today or tomorrow, later ones are only in the list.
    var home: Meeting? {
        let calendar = Calendar.current
        guard let featured, let limit = calendar.date(byAdding: .day, value: 2, to: calendar.startOfDay(for: Date())), featured.start < limit else { return nil }
        return featured
    }

    // MARK: Actions

    func join(_ meeting: Meeting) { if let link = meeting.link { _ = open(link.url) } }
    /// The call that is about to start or going on. Nil when there is none to join now.
    var joinable: Meeting? {
        let now = Date()
        return ([near, featured].compactMap { $0 } + upcoming).first { $0.link != nil && $0.start.addingTimeInterval(-Agenda.near) <= now }
    }
    /// Opens the event in Calendar.
    func show(_ meeting: Meeting) {
        if let id = meeting.event.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed), let url = URL(string: "ical://ekevent/\(id)"), open(url) { return }
        openCalendar()
    }
    func openCalendar() { if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") { _ = open(app) } }
}
