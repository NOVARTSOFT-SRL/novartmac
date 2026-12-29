import SwiftUI
import SyncEngine

/// The user's Claude plan usage. Asks the installed Claude Code, so this app never handles the account or its credentials.
/// Works only while the usage is visible.
@MainActor
final class ClaudeMonitor: ObservableObject {
    enum Place { case menu, island, window }

    @Published private(set) var usage: ClaudeUsage?
    @Published private(set) var refreshing = false
    @Published private(set) var message: String?
    /// Advances while visible, to keep the countdowns right.
    @Published private(set) var now = Date()
    var onLimit: (LimitWatch.Event) -> Void = { _ in }
    private var watch = LimitWatch(), watchTimer: Timer?
    private var places: Set<Place> = []
    private var timer: Timer?
    private var lastRequest: Date?
    private static let maxAge = 300.0

    var limits: [ClaudeLimit] { usage?.limits.map { $0.current(at: now) } ?? [] }
    /// Session and week always; limits for one model only when they are in use.
    var mainLimits: [ClaudeLimit] { limits.enumerated().filter { $0.offset < 2 || $0.element.used > 0 }.map(\.element) }

    func set(_ place: Place, visible: Bool) {
        let wasVisible = !places.isEmpty
        if visible { places.insert(place) } else { places.remove(place) }
        if places.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if !wasVisible {
            tick()
            let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
            t.tolerance = 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    private func tick() {
        now = Date()
        let due = lastRequest.map { now.timeIntervalSince($0) > Self.maxAge } ?? true
        if due, (usage.map { now.timeIntervalSince($0.updated) > Self.maxAge } ?? true) { refresh(force: false) }
    }

    /// First what Claude Code already saved, then, if that is old, a new reading. `/usage` is answered without using tokens.
    func refresh(force: Bool) {
        guard !refreshing else { return }
        refreshing = true
        lastRequest = Date()
        Task {
            if let saved = await Task.detached(operation: Self.readSaved).value, saved.updated > usage?.updated ?? .distantPast { usage = saved }
            let age = usage.map { Date().timeIntervalSince($0.updated) } ?? .infinity
            if force || age > Self.maxAge {
                let tool = await Task.detached(operation: Self.findTool).value
                if let tool {
                    let new = await Task.detached { Self.ask(tool) }.value
                    if let new { usage = new }
                    message = new == nil ? "Claude Code didn’t return the usage. Check that you’re signed in with your Claude plan." : nil
                } else { message = "Claude Code isn’t installed on this Mac." }
            } else { message = nil }
            now = Date()
            refreshing = false
            if watchTimer != nil { announce() }
        }
    }

    // MARK: Watching

    /// A new reading costs a few seconds of processor time, so in the background it is asked for only while Claude is being used:
    /// every 15 minutes, or every 8 when a limit comes near.
    func configureWatch(_ on: Bool) {
        guard on != (watchTimer != nil) else { return }
        watchTimer?.invalidate()
        watchTimer = nil
        guard on else { return }
        watch = LimitWatch()
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
        look()
    }

    func look() {
        Task {
            if let saved = await Task.detached(operation: Self.readSaved).value, saved.updated > usage?.updated ?? .distantPast { usage = saved }
            announce()
            let near = (usage?.limits.map(\.used).max() ?? 0) >= 0.6, limit = Date().addingTimeInterval(near ? -480 : -900)
            guard usage?.updated ?? .distantPast < limit, lastRequest ?? .distantPast < limit, await Task.detached(operation: Self.isUsed).value else { return }
            refresh(force: true)
        }
    }

    /// Also without new numbers: a window can end in the meantime.
    private func announce() { usage.map { watch.check($0.limits.map { $0.current(at: Date()) }) }?.forEach(onLimit) }

    /// A conversation changed in the last few minutes.
    private nonisolated static func isUsed() -> Bool {
        let files = FileManager.default, recent = Date().addingTimeInterval(-300)
        func list(_ url: URL) -> [URL] { (try? files.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] }
        return list(URL(fileURLWithPath: Paths.claudeProjects)).contains { project in
            list(project).contains { ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > recent }
        }
    }

    private nonisolated static func readSaved() -> ClaudeUsage? {
        FileManager.default.contents(atPath: Paths.claude).flatMap(ClaudeUsage.saved)
    }

    /// The command line tool, or the copy inside the editor extension.
    private nonisolated static func findTool() -> String? {
        let fm = FileManager.default
        let fixed = ["/.local/bin/claude", "/.claude/local/claude"].map { Paths.home + $0 } + ["/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let tool = fixed.first(where: fm.isExecutableFile) { return tool }
        for editor in [".vscode", ".cursor", ".vscode-insiders", ".windsurf"] {
            let folder = "\(Paths.home)/\(editor)/extensions"
            let versions = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("anthropic.claude-code-") }
                .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            if let tool = versions.map({ "\(folder)/\($0)/resources/native-binary/claude" }).first(where: fm.isExecutableFile) { return tool }
        }
        return nil
    }

    private nonisolated static func ask(_ tool: String) -> ClaudeUsage? {
        let p = Process(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        // No tools, hooks, servers or saved session. The budget stops it if a future version treats this as a question.
        p.arguments = ["-p", "/usage", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
                       "--setting-sources", "", "--strict-mcp-config", "--tools", "", "--max-budget-usd", "0.01"]
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        p.environment = Paths.env.filter { !$0.key.hasPrefix("CLAUDE") }
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        p.standardOutput = output
        guard (try? p.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 40, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        return ClaudeUsage.report(in: data, now: Date())
    }
}

// MARK: - Views

func claudeResetText(_ limit: ClaudeLimit) -> String { resetText(limit, Date()) }

private func usageColor(_ value: Double) -> Color { value >= 0.9 ? .red : value >= 0.75 ? .orange : .accentColor }

private func resetText(_ limit: ClaudeLimit, _ now: Date) -> String {
    guard let end = limit.resets else { return "Starts with your next message" }
    return "Resets in " + ClaudeUsage.remaining(until: end, from: now)
}

private func resetTime(_ limit: ClaudeLimit) -> String? {
    guard let end = limit.resets else { return nil }
    let time = end.formatted(date: .omitted, time: .shortened), calendar = Calendar.current
    if calendar.isDateInToday(end) { return "Today at \(time)" }
    if calendar.isDateInTomorrow(end) { return "Tomorrow at \(time)" }
    return "\(end.formatted(.dateTime.weekday(.wide))) at \(time)"
}

/// Name and percentage, bar, time left until reset.
struct ClaudeLimitRow: View {
    let limit: ClaudeLimit
    let now: Date
    var compact = true

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(limit.title).font(.system(size: compact ? 12 : 13, weight: .medium))
                Spacer()
                Text("\(percent(limit.used)) used").font(.system(size: compact ? 12 : 13, weight: .semibold))
                    .foregroundStyle(limit.used >= 0.75 ? usageColor(limit.used) : .primary)
            }
            Capsule().fill(.primary.opacity(0.12)).frame(height: compact ? 5 : 7)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(usageColor(limit.used)).frame(width: limit.used > 0 ? max(5, g.size.width * limit.used) : 0)
                    }
                }
            HStack {
                Text(resetText(limit, now))
                Spacer()
                if let time = resetTime(limit) { Text(time) }
            }
            .font(.system(size: compact ? 10.5 : 11.5)).foregroundStyle(.secondary)
        }
        .monospacedDigit().lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Compact version for the menu and the island.
struct ClaudeStrip: View {
    @EnvironmentObject var claude: ClaudeMonitor

    var body: some View {
        if claude.limits.isEmpty {
            Text(claude.refreshing ? "Reading usage…" : claude.message ?? "No usage yet")
                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(spacing: 10) { ForEach(claude.mainLimits) { ClaudeLimitRow(limit: $0, now: claude.now) } }
        }
    }
}

/// The home page: the session and the week.
struct ClaudeReadings: View {
    @EnvironmentObject var claude: ClaudeMonitor
    private static let logo = Bundle.main.url(forResource: "claude-logo", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        GaugeRow(height: BarCell.height) {
            if claude.limits.isEmpty {
                HStack(spacing: 8) {
                    if let logo = Self.logo { Image(nsImage: logo).resizable().frame(width: 24, height: 24).accessibilityHidden(true) }
                    Text(claude.refreshing ? "Reading usage…" : claude.message ?? "No usage yet").font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                ForEach(claude.limits.prefix(2)) { limit in
                    let pace = limit.pace(at: claude.now), high = limit.used >= 0.9
                    BarCell(value: percent(limit.used), label: limit.id == "session" ? "Claude session" : "Claude week", detail: resetText(limit, claude.now), fraction: limit.used,
                            colors: high ? [.red, .orange] : [Pane.claude.color, Color(red: 1, green: 0.68, blue: 0.5)], mark: pace, logo: Self.logo)
                        .help(pace.map { "The mark is the time: \(percent($0)) has passed. " + (limit.used > $0 ? "You are ahead of it, so at this rate the limit comes before the reset." : "You are behind it, so at this rate the limit lasts until the reset.") } ?? "")
                }
            }
        }
    }
}

struct ClaudePane: View {
    @EnvironmentObject var claude: ClaudeMonitor

    var body: some View {
        Form {
            if claude.limits.isEmpty {
                Section { ClaudeStrip() }
            } else {
                Section { ForEach(claude.limits) { ClaudeLimitRow(limit: $0, now: claude.now, compact: false).padding(.vertical, 5) } }
            }
            Section {
                LabeledContent {
                    Button("Refresh") { claude.refresh(force: true) }.disabled(claude.refreshing)
                } label: {
                    RowLabel(claude.refreshing ? "Updating…" : updated, "Read from Claude Code on this Mac, without using tokens")
                }
            } footer: {
                if let message = claude.message { Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary) }
            }
        }
        .formStyle(.grouped)
    }

    private var updated: String {
        guard let date = claude.usage?.updated else { return "Not updated yet" }
        let seconds = claude.now.timeIntervalSince(date)
        return seconds < 60 ? "Updated just now" : "Updated \(ClaudeUsage.remaining(until: claude.now, from: date)) ago"
    }
}
