import Foundation

public enum Schedule {
    /// The most recent scheduled time already passed, so a missed run is caught up at launch.
    public static func lastDue(hour: Int, minute: Int, now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
        return today <= now ? today : calendar.date(byAdding: .day, value: -1, to: today) ?? today
    }

    public static func shouldRun(hour: Int, minute: Int, lastSuccess: Date?, lastAttempt: Date?, now: Date,
                                 calendar: Calendar = .current) -> Bool {
        let due = lastDue(hour: hour, minute: minute, now: now, calendar: calendar)
        if let lastSuccess, lastSuccess >= due { return false }
        // After an error, retry at most once an hour.
        if let lastAttempt, lastAttempt >= due, now.timeIntervalSince(lastAttempt) < 3600 { return false }
        return true
    }
}
