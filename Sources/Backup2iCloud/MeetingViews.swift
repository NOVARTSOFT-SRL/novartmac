import SwiftUI
import SyncEngine

/// What decides the height of the meetings in the island.
struct MeetingShape: Equatable {
    var days = 0, count = 0, access = MeetingMonitor.Access.notAsked
    /// One is on the home page; one shows beside the closed notch.
    var home = false, near = false

    static let day: CGFloat = 24, row: CGFloat = 44, gap: CGFloat = 2, most: CGFloat = 330
    var height: CGFloat {
        guard access == .allowed else { return 178 }
        return count == 0 ? 116 : 8 + min(Self.most, CGFloat(days) * Self.day + CGFloat(count) * (Self.row + Self.gap)) + 12
    }
    static let tallest: CGFloat = 20 + most
}

extension Meeting {
    /// Dark calendar colors would disappear on black.
    var tint: SwiftUI.Color {
        let light = 0.299 * color.red + 0.587 * color.green + 0.114 * color.blue, lift = max(0, 0.5 - light)
        func up(_ part: Double) -> Double { part + (1 - part) * lift }
        return .init(red: up(color.red), green: up(color.green), blue: up(color.blue))
    }
    var symbol: String { link == nil ? "calendar" : "video.fill" }

    private static func hour(_ date: Date, near other: Date) -> String {
        Calendar.current.isDate(date, inSameDayAs: other) ? date.formatted(date: .omitted, time: .shortened) : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
    var startText: String { start.formatted(date: .omitted, time: .shortened) }
    var endText: String { Self.hour(end, near: start) }
    /// In how many minutes, until when, or at what time.
    func when(_ now: Date) -> String {
        if isNow(now) { return "Now, until \(Self.hour(end, near: now))" }
        let minutes = minutes(now), hours = "\(startText) – \(endText)"
        if minutes <= 60 { return "In \(minutes) min · \(hours)" }
        let calendar = Calendar.current
        if calendar.isDateInToday(start) { return "Today \(hours)" }
        return (calendar.isDateInTomorrow(start) ? "Tomorrow" : start.formatted(.dateTime.weekday(.wide))) + " \(hours)"
    }
}

/// The meetings under the day they are on; the ones going on come first.
struct MeetingDays {
    var days: [(title: String, meetings: [Meeting])] = []

    init(_ upcoming: [Meeting], now: Date) {
        let calendar = Calendar.current
        for meeting in upcoming {
            let title = meeting.isNow(now) ? "Now" : calendar.isDateInToday(meeting.start) ? "Today" : calendar.isDateInTomorrow(meeting.start) ? "Tomorrow"
                : meeting.start.formatted(.dateTime.weekday(.wide).day().month(.wide))
            if let i = days.firstIndex(where: { $0.title == title }) { days[i].meetings.append(meeting) } else { days.append((title, [meeting])) }
        }
    }
}

struct JoinButton: View {
    @EnvironmentObject var meetings: MeetingMonitor
    let meeting: Meeting
    /// It is time to join.
    let now: Bool

    var body: some View {
        if let link = meeting.link {
            Button { meetings.join(meeting) } label: {
                Text("Join").font(.system(size: 12, weight: .semibold)).foregroundStyle(now ? .black : .white)
                    .padding(.horizontal, 13).frame(height: 26).background(now ? .green : .white.opacity(0.16), in: Capsule()).contentShape(Capsule())
            }
            .buttonStyle(.plain).help("Join with \(link.service)").accessibilityLabel("Join \(meeting.title) with \(link.service)")
        }
    }
}

// MARK: - Island

/// Beside the notch shortly before a meeting: it counts the minutes.
struct MeetingIcon: View {
    @EnvironmentObject var meetings: MeetingMonitor

    var body: some View {
        if let near = meetings.near {
            let minutes = meetings.minutes, late = minutes <= 5
            ZStack {
                Circle().stroke(near.tint.opacity(0.28), lineWidth: 2)
                Circle().trim(from: 0, to: minutes == 0 ? 1 : max(0.04, Double(minutes) * 60 / Agenda.near)).stroke(minutes == 0 ? .green : late ? .orange : near.tint, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                if minutes == 0 { Image(systemName: near.symbol).font(.system(size: 8, weight: .semibold)).foregroundStyle(.green) }
                else { Text("\(minutes)").font(.system(size: 9.5, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(.white).contentTransition(.numericText()) }
            }
            .frame(width: 20, height: 20)
            .animation(IslandMotion.reduced ? nil : .snappy(duration: 0.4), value: minutes)
            .help(minutes == 0 ? "\(near.title), started" : "\(near.title), in \(minutes) min")
            .accessibilityElement().accessibilityLabel(minutes == 0 ? "\(near.title), started" : "\(near.title), in \(minutes) minutes")
        }
    }
}

/// On the home page: the next meeting.
struct MeetingTile: View {
    @EnvironmentObject var meetings: MeetingMonitor
    let open: () -> Void

    var body: some View {
        if let meeting = meetings.home {
            Button(action: open) {
                HStack(spacing: 10) {
                    IconTile(symbol: meeting.symbol, color: meeting.tint, size: 32)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(meeting.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                        TimelineView(.everyMinute) { context in
                            Text([meeting.when(max(context.date, Date())), meeting.place, meeting.calendarName].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).monospacedDigit()
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if meeting.link != nil { Color.clear.frame(width: 52) } else { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.4)).padding(.trailing, 4).accessibilityHidden(true) }
                }
                .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(TileStyle(tint: meetings.near == nil ? nil : meeting.tint))
            .overlay(alignment: .trailing) { JoinButton(meeting: meeting, now: meetings.near == meeting || meeting.isNow(Date())).padding(.trailing, 10) }
            .frame(height: ClipTile.height)
            .accessibilityHint("Opens the list of meetings")
        }
    }
}

/// The Calendar tab: the next seven days from all calendars.
struct MeetingTab: View {
    @EnvironmentObject var meetings: MeetingMonitor

    var body: some View {
        switch meetings.access {
        case .notAsked:
            IslandPrompt("calendar", "See Your Next Meeting", "macOS asks for your permission. NovartMac only reads the calendars on this Mac: iCloud, Google, Exchange and the others.") {
                Button("Allow Access…") { meetings.requestAccess() }
            }
        case .needsSettings:
            IslandPrompt("hand.raised.fill", "One More Step", "In System Settings, turn on NovartMac under Calendars and choose Full Access.") { Button("Open System Settings") { meetings.openSettings() } }
        case .allowed:
            if meetings.upcoming.isEmpty {
                IslandPrompt("calendar", meetings.loaded ? "No Meetings" : "Reading Your Calendars…", meetings.loaded ? "Nothing in the next seven days." : "") {}
            } else { list }
        }
    }

    private var list: some View {
        TimelineView(.everyMinute) { context in
            let now = max(context.date, Date())
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(MeetingDays(meetings.upcoming, now: now).days, id: \.title) { day in
                        Text(day.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.5)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: MeetingShape.day)
                        ForEach(day.meetings) { MeetingRow(meeting: $0, now: now).padding(.bottom, MeetingShape.gap) }
                    }
                }
                .padding(.bottom, 12)
            }
            .scrollIndicators(.never)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.94), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        }
        .padding(.horizontal, 14).padding(.top, 8)
    }
}

private struct MeetingRow: View {
    @EnvironmentObject var meetings: MeetingMonitor
    let meeting: Meeting, now: Date
    @State private var hovering = false

    var body: some View {
        let near = meetings.near == meeting, running = meeting.isNow(now), minutes = meeting.minutes(now)
        HStack(spacing: 10) {
            Capsule().fill(meeting.tint).frame(width: 3.5, height: 28)
            VStack(alignment: .trailing, spacing: 1) {
                Text(meeting.startText).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                Text(meeting.endText).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
            }
            .monospacedDigit().lineLimit(1).fixedSize().frame(minWidth: 38, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(meeting.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                Text(([!running && minutes <= 60 ? "In \(minutes) min" : nil, meeting.calendarName, meeting.place] as [String?]).compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            JoinButton(meeting: meeting, now: near || running)
        }
        .padding(.horizontal, 8).frame(height: MeetingShape.row)
        .background((near ? meeting.tint.opacity(hovering ? 0.28 : 0.2) : .white.opacity(hovering ? 0.12 : 0)), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { meetings.show(meeting) }
        .help("Open in Calendar").accessibilityElement(children: .contain).accessibilityAction(named: "Open in Calendar") { meetings.show(meeting) }
    }
}

// MARK: - Settings

struct CalendarPane: View {
    @EnvironmentObject var meetings: MeetingMonitor
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Form {
            if meetings.access != .allowed {
                Section {
                    HStack {
                        RowLabel("Access to Your Calendars", meetings.access == .notAsked ? "macOS asks once. NovartMac only reads them" : "Turn on NovartMac under Calendars and choose Full Access")
                        Spacer()
                        if meetings.access == .notAsked { Button("Allow Access…") { meetings.requestAccess() } } else { Button("Open System Settings") { meetings.openSettings() } }
                    }
                } footer: { Footnote("Every account added to this Mac is included: iCloud, Google, Exchange and others. Add more in System Settings, under Internet Accounts.") }
            } else {
                Section("Next") {
                    if meetings.upcoming.isEmpty { Text(meetings.loaded ? "Nothing in the next seven days." : "Reading your calendars…").foregroundStyle(.secondary) }
                    TimelineView(.everyMinute) { context in
                        VStack(spacing: 10) { ForEach(meetings.upcoming.prefix(3)) { row($0, max(context.date, Date())) } }
                    }
                }
                Section {
                    Picker("Remind me", selection: appearance.binding(\.meetingLead)) {
                        ForEach([1, 2, 5, 10, 15], id: \.self) { Text($0 == 1 ? "1 minute before" : "\($0) minutes before").tag($0) }
                    }
                } footer: { Footnote("A message appears under the notch then and when the meeting starts. Turn it off under Notifications. All-day events and meetings you declined are left out.") }
                ForEach(accounts, id: \.name) { account in
                    Section(account.name) {
                        ForEach(account.calendars) { calendar in
                            Toggle(isOn: binding(calendar)) {
                                HStack(spacing: 8) {
                                    Circle().fill(Color(red: calendar.color.red, green: calendar.color.green, blue: calendar.color.blue)).frame(width: 10, height: 10).accessibilityHidden(true)
                                    Text(calendar.name)
                                }
                            }
                        }
                    }
                }
                if meetings.loaded, meetings.calendars.isEmpty { Section { Text("There are no calendars on this Mac. Add an account in System Settings, under Internet Accounts.").foregroundStyle(.secondary) } }
            }
        }
        .formStyle(.grouped)
        .onAppear { meetings.refreshAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in meetings.refreshAccess() }
    }

    private func row(_ meeting: Meeting, _ now: Date) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(Color(red: meeting.color.red, green: meeting.color.green, blue: meeting.color.blue)).frame(width: 4, height: 30).accessibilityHidden(true)
            RowLabel(meeting.title, meeting.when(now) + " · " + meeting.calendarName).lineLimit(1)
            Spacer()
            if let link = meeting.link { Button("Join") { meetings.join(meeting) }.help("Join with \(link.service)") }
        }
    }
    private var accounts: [(name: String, calendars: [MeetingCalendar])] {
        Dictionary(grouping: meetings.calendars, by: \.account).map { ($0.key, $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private func binding(_ calendar: MeetingCalendar) -> Binding<Bool> {
        Binding { !appearance.settings.calendarsHidden.contains(calendar.id) } set: { on in
            appearance.change { if on { $0.calendarsHidden.remove(calendar.id) } else { $0.calendarsHidden.insert(calendar.id) } }
        }
    }
}
