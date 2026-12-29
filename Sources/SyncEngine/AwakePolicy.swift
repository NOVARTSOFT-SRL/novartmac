import Foundation

public enum AwakeStop: Equatable, Sendable { case timeUp, lowBattery, tooHot }

public enum AwakePolicy {
    /// Decides whether a keep-awake session must end. `battery` is nil on a Mac without one.
    public static func stopReason(end: Date?, now: Date, battery: Int?, onBattery: Bool, batteryLimit: Int?,
                                  lidMode: Bool, hot: Bool) -> AwakeStop? {
        if let end, now >= end { return .timeUp }
        if let battery, let batteryLimit, onBattery, battery <= batteryLimit { return .lowBattery }
        if lidMode && hot { return .tooHot }
        return nil
    }
}
