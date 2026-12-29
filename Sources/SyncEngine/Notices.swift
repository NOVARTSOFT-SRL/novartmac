import Foundation

// MARK: - Which message shows

/// A message under the notch.
public protocol Notice: Identifiable where ID == UUID {
    /// Messages about the same thing replace each other.
    var key: String { get }
    /// A problem: it stays until it is closed or solved.
    var stays: Bool { get }
    /// An answer to something the user just did; never kept for later.
    var quiet: Bool { get }
    var date: Date { get }
}

/// Decides which message is under the notch and which ones wait on the home page.
public struct NoticeQueue<Item: Notice> {
    /// Shows for a moment.
    public private(set) var passing: Item?
    /// Problems, and what appeared while nobody was at the Mac. Newest first.
    public private(set) var waiting: [Item] = []
    private let limit: Int

    public init(limit: Int = 8) { self.limit = limit }

    public var problems: [Item] { waiting.filter(\.stays) }
    public var missed: [Item] { waiting.filter { !$0.stays } }
    /// The one under the notch.
    public var current: Item? { passing ?? problems.first }

    /// `visible`: it can be shown now; otherwise it waits. `seen`: someone was there while the previous one was showing.
    public mutating func post(_ item: Item, visible: Bool, seen: Bool) {
        resolve(item.key)
        if item.stays || visible { end(seen: seen) }
        if item.stays || !visible && !item.quiet { waiting.insert(item, at: 0) } else if visible { passing = item }
        trim(now: item.date)
    }

    /// The time of the passing message is over.
    public mutating func end(seen: Bool) {
        guard let item = passing else { return }
        passing = nil
        if !seen, !item.quiet { waiting.insert(item, at: 0) }
    }

    public mutating func close(_ id: UUID) { remove { $0.id == id } }
    /// The problem is solved, or something newer replaces it.
    public mutating func resolve(_ key: String) { remove { $0.key == key } }
    public mutating func remove(where test: (Item) -> Bool) {
        if let item = passing, test(item) { passing = nil }
        waiting.removeAll(where: test)
    }
    /// The user saw the list. Problems stay.
    public mutating func clearMissed() { waiting.removeAll { !$0.stays } }

    private mutating func trim(now: Date) {
        let old = now.addingTimeInterval(-86400)
        waiting.removeAll { !$0.stays && $0.date < old }
        waiting = Array(waiting.prefix(limit))
    }
}

// MARK: - What is worth a message

/// Moments of the battery worth a message.
public struct BatteryWatch: Sendable {
    public enum Event: Equatable, Sendable { case plugged, unplugged, low, veryLow, full }
    private var last: (percent: Int, plugged: Bool)?
    private var wasFull = false

    public init() {}

    /// The first reading is only the starting point.
    public mutating func check(percent: Int, plugged: Bool, full: Bool) -> Event? {
        defer { last = (percent, plugged) }
        guard let last else { wasFull = full; return nil }
        if last.plugged != plugged {
            // Plugging in a full battery isn't news.
            wasFull = full
            return plugged ? .plugged : percent <= 10 ? .veryLow : .unplugged
        }
        if plugged {
            guard full, !wasFull else { return nil }
            wasFull = true // once, even if macOS tops it up again
            return .full
        }
        if last.percent > 10, percent <= 10 { return .veryLow }
        return last.percent > 20 && percent <= 20 ? .low : nil
    }
}

/// Notices a processor that stays very hot or fully busy for minutes, not in short bursts.
public struct LoadWatch: Sendable {
    public enum Event: Equatable, Sendable { case hot, busy }
    private let needed: Int, quiet: TimeInterval
    private var hot = 0, busy = 0
    private var active = false, last = Date.distantPast

    public init(needed: Int = 6, quiet: TimeInterval = 3600) { self.needed = needed; self.quiet = quiet }

    /// One sample before a possible alert, to start measuring which app causes it.
    public var suspicious: Bool { !active && max(hot, busy) >= needed - 1 }

    public mutating func check(cpu: Double?, temperature: Double?, now: Date) -> Event? {
        hot = (temperature ?? 0) >= 95 ? hot + 1 : 0
        busy = (cpu ?? 0) >= 0.9 ? busy + 1 : 0
        if hot == 0, busy == 0 { active = false }
        guard !active, max(hot, busy) >= needed, now.timeIntervalSince(last) > quiet else { return nil }
        active = true
        last = now
        return hot >= needed ? .hot : .busy
    }
}

/// Notices when a limit of the Claude plan passes 80% and 95%, and when it starts again.
public struct LimitWatch: Sendable {
    public enum Event: Equatable, Sendable { case reached(ClaudeLimit), reset(ClaudeLimit) }
    private var levels: [String: Double] = [:]
    private var started = false

    public init() {}

    /// The first reading is only the starting point.
    public mutating func check(_ limits: [ClaudeLimit]) -> [Event] {
        defer { if !limits.isEmpty { started = true } }
        return limits.compactMap { limit in
            let old = levels[limit.id] ?? 0, new = [0.95, 0.8].first { limit.used >= $0 } ?? 0
            if new > old {
                levels[limit.id] = new
                return started ? .reached(limit) : nil
            }
            // Usage only grows inside a window, so a large drop is a new window.
            guard old > 0, limit.used < old - 0.3 else { return nil }
            levels[limit.id] = 0
            return .reset(limit)
        }
    }
}

/// Follows `docker events` and tells a crash from a container that was stopped on purpose.
public struct ContainerWatch: Sendable {
    public struct Event: Equatable, Sendable {
        public var action: String
        public var id: String
        public var exitCode: Int?
        /// Made by `compose run` for one job.
        public var oneOff = false
    }
    public enum News: Equatable, Sendable {
        /// It ended on its own with an error. A restart policy may already be starting it again.
        case crashed(String)
        case started(String), healthy(String), unhealthy(String), removed(String)
        /// Stopped on purpose or finished its job.
        case ended(String)
    }

    // Health checks run a command in the container all the time; with these filters their events are left out.
    public static let command = ["events", "--filter", "type=container"]
        + ["start", "die", "kill", "oom", "destroy", "health_status"].flatMap { ["--filter", "event=" + $0] } + ["--format", "{{json .}}"]

    private var killed: [String: Date] = [:], memory: Set<String> = [], codes: [String: Int] = [:], crashes: [String: [Date]] = [:]

    public init() {}

    public static func parse(_ line: String) -> Event? {
        guard let item = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], let action = item["Action"] as? String,
              let actor = item["Actor"] as? [String: Any], let id = actor["ID"] as? String else { return nil }
        let attributes = actor["Attributes"] as? [String: Any] ?? [:]
        return Event(action: action, id: id, exitCode: (attributes["exitCode"] as? String).flatMap(Int.init), oneOff: attributes["com.docker.compose.oneoff"] as? String == "True")
    }

    public mutating func handle(_ event: Event, now: Date) -> News? {
        let id = event.id
        switch event.action {
        // `docker stop` first sends a signal; a crash has no signal before it.
        case "kill": killed[id] = now; return nil
        case "oom": memory.insert(id); return nil
        case "start": memory.remove(id); return .started(id)
        case "destroy":
            killed[id] = nil; memory.remove(id); codes[id] = nil; crashes[id] = nil
            return .removed(id)
        case "die":
            let onPurpose = killed.removeValue(forKey: id).map { now.timeIntervalSince($0) < 30 } ?? false
            codes[id] = event.exitCode
            guard !onPurpose, !event.oneOff, event.exitCode != 0 else { return .ended(id) }
            crashes[id] = (crashes[id] ?? []).filter { now.timeIntervalSince($0) < 300 } + [now]
            return .crashed(id)
        case "health_status: healthy": return .healthy(id)
        case "health_status: unhealthy": return .unhealthy(id)
        default: return nil
        }
    }

    /// In the last five minutes.
    public func crashCount(_ id: String, since: Date = .distantPast, now: Date) -> Int { (crashes[id] ?? []).filter { now.timeIntervalSince($0) < 300 && $0 > since }.count }
    public func reason(_ id: String) -> String { memory.contains(id) ? "out of memory" : codes[id].map { "exit code \($0)" } ?? "unknown reason" }
}

// MARK: - Colors on the clipboard

/// A color written as text, such as #3366FF, rgb(51, 102, 255) or hsl(225 100% 60%).
public struct ClipColor: Equatable, Sendable {
    /// 0...1
    public var red: Double, green: Double, blue: Double, alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) { self.red = red; self.green = green; self.blue = blue; self.alpha = alpha }

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.count <= 40 else { return nil }
        if text.hasPrefix("#") {
            let digits = text.dropFirst().compactMap(\.hexDigitValue).map(Double.init)
            guard digits.count == text.count - 1 else { return nil }
            let parts: [Double]
            switch digits.count {
            case 3, 4: parts = digits.map { $0 / 15 }
            case 6, 8: parts = stride(from: 0, to: digits.count, by: 2).map { (digits[$0] * 16 + digits[$0 + 1]) / 255 }
            default: return nil
            }
            self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count > 3 ? parts[3] : 1)
            return
        }
        guard text.hasSuffix(")"), let open = text.firstIndex(of: "(") else { return nil }
        let name = text[..<open], words = text[text.index(after: open)...].dropLast().split { " ,/".contains($0) }
        guard words.count == 3 || words.count == 4 else { return nil }
        /// Percent signs count as parts of 1, plain numbers are divided by `scale`.
        func number(_ i: Int, _ scale: Double) -> Double? {
            let word = words[i], percent = word.hasSuffix("%")
            return Double(percent ? word.dropLast() : word.hasSuffix("deg") ? word.dropLast(3) : word).map { percent ? $0 / 100 : $0 / scale }
        }
        guard let a = number(0, name.hasPrefix("hsl") ? 360 : 255), let b = number(1, name.hasPrefix("hsl") ? 100 : 255), let c = number(2, name.hasPrefix("hsl") ? 100 : 255),
              let alpha = words.count == 4 ? number(3, 1) : 1, (0...1).contains(alpha), (0...1).contains(b), (0...1).contains(c) else { return nil }
        switch name {
        case "rgb", "rgba":
            guard (0...1).contains(a) else { return nil }
            self.init(red: a, green: b, blue: c, alpha: alpha)
        case "hsl", "hsla":
            let hue = a - a.rounded(.down), size = b * min(c, 1 - c)
            func part(_ n: Double) -> Double {
                let k = (n + hue * 12).truncatingRemainder(dividingBy: 12)
                return c - size * max(-1, min(k - 3, 9 - k, 1))
            }
            self.init(red: part(0), green: part(8), blue: part(4), alpha: alpha)
        default: return nil
        }
    }

    private var bytes: [Int] { [red, green, blue].map { Int(($0 * 255).rounded()) } }
    public var hex: String { "#" + (bytes + (alpha < 1 ? [Int((alpha * 255).rounded())] : [])).map { String(format: "%02X", $0) }.joined() }
    public var rgb: String {
        let list = bytes.map(String.init).joined(separator: ", ")
        return alpha < 1 ? "rgba(\(list), \(String(format: "%.2g", alpha)))" : "rgb(\(list))"
    }
}
