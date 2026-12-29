import Foundation

/// An event from the Mac's calendars.
public struct Meeting: Identifiable, Equatable, Sendable {
    public struct Color: Equatable, Sendable {
        public let red, green, blue: Double
        public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }
    }

    /// The name of the event in Calendar; every repetition has the same one.
    public let event: String
    public let title: String
    public let start: Date
    public let end: Date
    public let calendar: String
    public let calendarName: String
    public let color: Color
    public let place: String?
    public let link: JoinLink?

    public init(event: String, title: String, start: Date, end: Date, calendar: String = "", calendarName: String = "", color: Color = .init(red: 0.3, green: 0.6, blue: 1), place: String? = nil, link: JoinLink? = nil) {
        self.event = event
        self.title = title
        self.start = start
        self.end = end
        self.calendar = calendar
        self.calendarName = calendarName
        self.color = color
        self.place = place
        self.link = link
    }
    /// Moved to another time it is another meeting, so it is announced again.
    public var id: String { "\(event)/\(Int(start.timeIntervalSince1970))" }

    public func isNow(_ now: Date) -> Bool { start <= now && now < end }
    /// Whole minutes until it starts, rounded up: the last minute counts as one.
    public func minutes(_ now: Date) -> Int { max(0, Int((start.timeIntervalSince(now) / 60).rounded(.up))) }
}

/// One calendar, with the account it comes from.
public struct MeetingCalendar: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let account: String
    public let color: Meeting.Color
    public init(id: String, name: String, account: String, color: Meeting.Color) {
        self.id = id
        self.name = name
        self.account = account
        self.color = color
    }
}

// MARK: - Join links

/// Where a video call takes place.
public struct JoinLink: Equatable, Sendable {
    public let service: String
    public let url: URL
    public init(service: String, url: URL) { self.service = service; self.url = url }

    /// The domain with everything under it, and how the address continues. Only these get a Join button, because anyone can send an invitation with any link.
    private static let services: [(name: String, domain: String, paths: [String])] = [
        ("Zoom", "zoom.us", ["/j/", "/my/", "/w/", "/wc/"]), ("Zoom", "zoomgov.com", ["/j/", "/my/", "/w/"]), ("Zoom", "zoom.com", ["/j/", "/my/", "/w/"]),
        ("Google Meet", "meet.google.com", ["/"]),
        ("Teams", "teams.microsoft.com", ["/l/meetup-join/", "/meet/"]), ("Teams", "teams.live.com", ["/meet/", "/l/meetup-join/"]), ("Teams", "teams.microsoft.us", ["/l/meetup-join/", "/meet/"]),
        ("Webex", "webex.com", ["/meet/", "/join/", "/webappng/", "/wbxmjs/", "/m/"]),
        ("FaceTime", "facetime.apple.com", ["/join"]), ("Slack", "app.slack.com", ["/huddle/"]), ("Whereby", "whereby.com", ["/"]), ("Jitsi", "meet.jit.si", ["/"]),
        ("GoTo Meeting", "meet.goto.com", ["/"]), ("GoTo Meeting", "gotomeet.me", ["/"]), ("GoTo Meeting", "global.gotomeeting.com", ["/join/"]),
        ("RingCentral", "v.ringcentral.com", ["/join/"]), ("Chime", "chime.aws", ["/"]), ("Proton Meet", "meet.proton.me", ["/"]), ("Discord", "discord.gg", ["/"]),
    ]

    /// The first known link in the address, the place or the notes of an event.
    public static func find(in texts: [String?]) -> JoinLink? {
        for case let text? in texts where !text.isEmpty {
            for url in links(text) { if let link = known(url) { return link } }
        }
        return nil
    }

    static func known(_ url: URL, depth: Int = 0) -> JoinLink? {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), url.user() == nil else { return nil }
        if let service = services.first(where: { item in
            (host == item.domain || host.hasSuffix("." + item.domain)) && item.paths.contains { url.path().lowercased().hasPrefix($0) && url.path().count > ($0 == "/" ? 1 : 0) }
        }) { return JoinLink(service: service.name, url: url) }
        // Outlook and Google put the real address inside one of their own.
        let wrapper = host.hasSuffix(".safelinks.protection.outlook.com") ? "url" : (host == "www.google.com" || host == "google.com") && url.path() == "/url" ? "q" : nil
        guard depth < 3, let wrapper, let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == wrapper })?.value.flatMap({ URL(string: $0) }) else { return nil }
        return known(inner, depth: depth + 1)
    }

    /// Notes can be plain text or a piece of a web page.
    private static func links(_ text: String) -> [URL] {
        let plain = String(text.prefix(40_000)).replacingOccurrences(of: "&amp;", with: "&")
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)).compactMap(\.url)
    }
}

// MARK: - What to show

public enum Agenda {
    /// How long before the start a meeting shows beside the notch.
    public static let near: TimeInterval = 15 * 60
    /// How long after the start people still join.
    public static let joining: TimeInterval = 10 * 60

    /// Not over yet, in order, and each only once: the same invitation is often in the calendars of several accounts.
    public static func upcoming(_ meetings: [Meeting], hidden: Set<String> = [], now: Date) -> [Meeting] {
        var places: [String: Int] = [:], list: [Meeting] = []
        for meeting in meetings.filter({ $0.end > now && !hidden.contains($0.calendar) }).sorted(by: { ($0.start, $0.end, $0.title) < ($1.start, $1.end, $1.title) }) {
            let key = "\(meeting.title.lowercased().trimmingCharacters(in: .whitespaces))|\(Int(meeting.start.timeIntervalSince1970.rounded()))|\(Int(meeting.end.timeIntervalSince1970.rounded()))"
            if let i = places[key] {
                if list[i].link == nil, meeting.link != nil { list[i] = meeting }
            } else {
                places[key] = list.count
                list.append(meeting)
            }
        }
        return list
    }

    /// The one that matters now. A meeting that has just started stays until people have joined; a call can be joined again until the next one is near.
    public static func featured(_ upcoming: [Meeting], now: Date) -> Meeting? {
        let running = upcoming.filter { $0.isNow(now) }.sorted { $0.start > $1.start }, next = upcoming.first { $0.start > now }
        if let fresh = running.first(where: { now.timeIntervalSince($0.start) < joining }) { return fresh }
        if let call = running.first(where: { $0.link != nil }), next.map({ $0.start.timeIntervalSince(now) > near }) ?? true { return call }
        return next ?? running.first
    }

    /// The one shown beside the closed notch.
    public static func near(_ upcoming: [Meeting], now: Date) -> Meeting? {
        featured(upcoming, now: now).flatMap { now >= $0.start.addingTimeInterval(-near) && now < $0.start.addingTimeInterval(joining) ? $0 : nil }
    }

    /// When something of the above changes next, so nothing has to be checked in between.
    public static func nextChange(_ upcoming: [Meeting], lead: TimeInterval, now: Date) -> Date? {
        upcoming.flatMap { meeting -> [Date] in
            let start = meeting.start, minutes = stride(from: 0.0, through: near, by: 60).map { start.addingTimeInterval(-$0) }
            return minutes + [start.addingTimeInterval(-lead), start.addingTimeInterval(joining), meeting.end]
        }
        .filter { $0 > now }.min()
    }
}

/// Announces every meeting twice: a few minutes before, and when it starts.
public struct MeetingWatch: Sendable {
    public enum Moment: Equatable, Sendable { case soon, start }
    private var told: [String: Date] = [:], started: [String: Date] = [:]
    /// After this the start is old news, for example when the Mac wakes up during the meeting.
    static let late: TimeInterval = 120

    public init() {}

    /// Meetings at the same time come together.
    public mutating func check(_ upcoming: [Meeting], lead: TimeInterval, now: Date) -> (moment: Moment, meetings: [Meeting])? {
        told = told.filter { $0.value > now.addingTimeInterval(-86_400) }
        started = started.filter { $0.value > now.addingTimeInterval(-86_400) }
        let starting = upcoming.filter { $0.start <= now && now < $0.start.addingTimeInterval(Self.late) && started[$0.id] == nil }
        if !starting.isEmpty {
            for meeting in starting { told[meeting.id] = meeting.start; started[meeting.id] = meeting.start }
            return (.start, starting)
        }
        // Also when it was added in the last moment, or the Mac was asleep.
        let soon = upcoming.filter { $0.start > now && $0.start.addingTimeInterval(-lead) <= now && told[$0.id] == nil }
        guard let first = soon.first else { return nil }
        let together = soon.filter { abs($0.start.timeIntervalSince(first.start)) < 1 }
        for meeting in together { told[meeting.id] = meeting.start }
        return (.soon, together)
    }
}
