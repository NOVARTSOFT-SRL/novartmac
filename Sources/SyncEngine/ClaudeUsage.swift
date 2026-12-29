import Foundation

/// One limit of the user's Claude plan.
public struct ClaudeLimit: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    /// 0...1
    public let used: Double
    public let resets: Date?

    public init(id: String, title: String, used: Double, resets: Date?) { self.id = id; self.title = title; self.used = used; self.resets = resets }

    /// How long the plan counts before it starts again. Unknown for kinds that may be added later.
    private var window: TimeInterval? { id == "session" ? 5 * 3600 : id.hasPrefix("weekly") ? 7 * 86_400 : nil }
    /// How much of the window has passed, 0...1. With less used than this, the limit lasts until the reset at the same rate.
    public func pace(at now: Date) -> Double? {
        guard let window, let left = resets?.timeIntervalSince(now), left > 0, left <= window else { return nil }
        return 1 - left / window
    }

    /// A window that has already reset starts again from zero.
    public func current(at now: Date) -> ClaudeLimit {
        guard let resets, resets <= now else { return self }
        return ClaudeLimit(id: id, title: title, used: 0, resets: nil)
    }
}

public struct ClaudeUsage: Equatable, Sendable {
    public let limits: [ClaudeLimit]
    public let updated: Date

    private struct Row: Decodable {
        struct Scope: Decodable {
            struct Name: Decodable { let display_name: String? }
            let model: Name?, surface: Name?
        }
        let kind: String
        let percent: Double
        let resets_at: String?
        let scope: Scope?
    }
    private struct Limits: Decodable { let limits: [Row]? }

    /// What Claude Code last saved in ~/.claude.json.
    public static func saved(in data: Data) -> ClaudeUsage? {
        struct File: Decodable {
            struct Cache: Decodable { let fetchedAtMs: Double; let utilization: Limits }
            let cachedUsageUtilization: Cache?
        }
        guard let cache = (try? JSONDecoder().decode(File.self, from: data))?.cachedUsageUtilization else { return nil }
        return make(cache.utilization, Date(timeIntervalSince1970: cache.fetchedAtMs / 1000))
    }

    /// The answer of `claude -p "/usage" --output-format stream-json`, one JSON object per line.
    public static func report(in data: Data, now: Date) -> ClaudeUsage? {
        struct Line: Decodable {
            struct Report: Decodable { let rate_limits: Limits? }
            let usage_report: Report?
        }
        for line in data.split(separator: UInt8(ascii: "\n")) {
            if let limits = (try? JSONDecoder().decode(Line.self, from: Data(line)))?.usage_report?.rate_limits { return make(limits, now) }
        }
        return nil
    }

    private static func make(_ source: Limits, _ updated: Date) -> ClaudeUsage? {
        let limits = (source.limits ?? []).map { row -> ClaudeLimit in
            let name = row.scope?.model?.display_name ?? row.scope?.surface?.display_name
            let title: String
            switch row.kind {
            case "session": title = "Current Session"
            case "weekly_all": title = "This Week"
            default: title = name.map { "This Week, \($0)" } ?? row.kind.replacingOccurrences(of: "_", with: " ").capitalized
            }
            return ClaudeLimit(id: row.kind + (name ?? ""), title: title, used: min(1, max(0, row.percent / 100)), resets: row.resets_at.flatMap(date))
        }
        return limits.isEmpty ? nil : ClaudeUsage(limits: limits, updated: updated)
    }

    private static func date(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        if let d = f.date(from: text) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: text)
    }

    /// "2 h 48 min", "3 days 4 h"
    public static func remaining(until end: Date, from now: Date) -> String {
        let minutes = max(1, Int((end.timeIntervalSince(now) / 60).rounded(.up)))
        let days = minutes / 1440, hours = minutes % 1440 / 60, rest = minutes % 60
        func join(_ a: String, _ b: String?) -> String { b.map { a + " " + $0 } ?? a }
        if days > 0 { return join(days == 1 ? "1 day" : "\(days) days", hours > 0 ? "\(hours) h" : nil) }
        if hours > 0 { return join("\(hours) h", rest > 0 ? "\(rest) min" : nil) }
        return "\(rest) min"
    }
}
