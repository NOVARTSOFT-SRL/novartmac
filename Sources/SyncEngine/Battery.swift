import Darwin
import Foundation
import IOKit

/// One reading of the battery and the charger. macOS refreshes these numbers about once a minute.
public struct BatteryReading: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable { case onBattery, measuring, fast, normal, slow, nearFull, full, resting, tooWeak }

    public var percent = 0
    public var plugged = false
    public var charging = false
    public var full = false
    /// Into the battery when positive, out of it when negative.
    public var batteryWatts = 0.0
    /// What the adapter says it can give.
    public var adapterWatts: Int?
    /// What really comes in from the adapter.
    public var inputWatts: Double?
    /// What the Mac uses.
    public var systemWatts: Double?
    public var cycles = 0
    public var designCycles = 1000
    /// Energy of a full battery, in Wh.
    public var capacity = 0.0
    /// Until empty or full.
    public var minutes: Int?
    public var updated = Date.distantPast

    public init() {}

    public init?(_ p: [String: Any]) {
        func number(_ key: String, in d: [String: Any]? = nil) -> Double? { ((d ?? p)[key] as? NSNumber).map { Double($0.int64Value) } }
        guard p["BatteryInstalled"] as? Bool == true, let level = number("CurrentCapacity"), let voltage = number("Voltage") else { return nil }
        percent = Int((level * 100 / max(1, number("MaxCapacity") ?? 100)).rounded())
        plugged = p["ExternalConnected"] as? Bool ?? false
        charging = p["IsCharging"] as? Bool ?? false
        full = p["FullyCharged"] as? Bool ?? false
        batteryWatts = voltage * (number("InstantAmperage") ?? number("Amperage") ?? 0) / 1_000_000
        cycles = Int(number("CycleCount") ?? 0)
        designCycles = Int(number("DesignCycleCount9C") ?? 1000)
        let data = p["BatteryData"] as? [String: Any] ?? [:]
        capacity = (number("AppleRawMaxCapacity", in: data) ?? number("AppleRawMaxCapacity") ?? 5000) * voltage / 1_000_000
        if plugged {
            adapterWatts = (p["AdapterDetails"] as? [String: Any]).flatMap { number("Watts", in: $0) }.map { Int($0) }
        }
        if let t = p["PowerTelemetryData"] as? [String: Any] {
            if plugged, let w = number("SystemPowerIn", in: t), w > 0 { inputWatts = w / 1000 }
            if let w = number("SystemLoad", in: t), w > 0 { systemWatts = w / 1000 }
        }
        if let m = number(charging ? "AvgTimeToFull" : "AvgTimeToEmpty"), m > 0, m < 6000, charging || !plugged { minutes = Int(m) }
        updated = number("UpdateTime").map { Date(timeIntervalSince1970: $0) } ?? Date()
    }

    /// Straight from the battery driver; needs no permission.
    public static func current() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return (properties?.takeRetainedValue() as? [String: Any]).flatMap(BatteryReading.init)
    }

    /// Fast and slow depend on the size of the battery, so the same limits suit every MacBook.
    /// Right after plugging in, the numbers are from before or from the first seconds, so nothing is judged until a later reading.
    public func verdict(pluggedSince: Date?) -> Verdict {
        guard plugged else { return .onBattery }
        if full { return .full }
        if let pluggedSince, updated < pluggedSince.addingTimeInterval(15) { return .measuring }
        if batteryWatts < -1 { return .tooWeak }
        guard charging || batteryWatts > 1 else { return .resting }
        if batteryWatts >= capacity * 0.4 { return .fast }
        if percent >= 80 { return .nearFull }
        return batteryWatts < capacity * 0.15 ? .slow : .normal
    }
}

/// Processor energy used by each app since the previous sample. Covers the user's own processes; macOS hides the system ones.
public struct EnergySampler {
    private var last: [Int32: UInt64] = [:]
    private var time: UInt64 = 0

    public init() {}

    /// Watts per app path. Empty for the first sample or after a long pause such as sleep.
    public mutating func sample(maxGap: Double = 150) -> [String: Double] {
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC), energy = Self.read()
        let seconds = Double(now - time) / 1e9, previous = last
        let first = time == 0
        last = energy
        time = now
        guard !first, seconds > 0.5, seconds < maxGap else { return [:] }
        var usage: [String: Double] = [:]
        for (pid, value) in energy {
            // A process that wasn't there before used all its energy in this interval.
            let before = previous[pid] ?? 0
            guard value > before else { continue }
            let watts = Double(value - before) / 1e9 / seconds
            guard watts > 0.005, let path = Self.path(pid) else { continue }
            usage[Self.app(path), default: 0] += watts
        }
        return usage
    }

    /// Helpers count toward the app that contains them.
    public static func app(_ path: String) -> String {
        path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
    }

    private static func read() -> [Int32: UInt64] {
        var pids = [Int32](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        var result: [Int32: UInt64] = [:]
        for pid in pids.prefix(Int(max(0, count))) where pid > 0 {
            var info = rusage_info_v6()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            if status == 0 { result[pid] = info.ri_energy_nj }
        }
        return result
    }

    private static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : nil
    }
}

/// Decides when an app deserves an alert: high use in several samples in a row, not a short burst.
public struct EnergyWatch {
    public var threshold: Double
    private let needed: Int
    private let quiet: TimeInterval
    private var streak: [String: Int] = [:]
    private var alerted: [String: Date] = [:]
    /// The app the user was alerted about, while it still uses a lot.
    public private(set) var active: String?

    public init(threshold: Double, needed: Int = 3, quiet: TimeInterval = 3600) {
        self.threshold = threshold
        self.needed = needed
        self.quiet = quiet
    }

    /// Returns an app only when a new alert is due; the same app is not repeated within the quiet time.
    public mutating func check(_ usage: [String: Double], now: Date) -> String? {
        streak = usage.filter { $0.value >= threshold }.reduce(into: [:]) { $0[$1.key] = (streak[$1.key] ?? 0) + 1 }
        if let a = active, streak[a] == nil { active = nil }
        guard active == nil, let app = streak.filter({ $0.value >= needed }).keys.max(by: { usage[$0]! < usage[$1]! }),
              now.timeIntervalSince(alerted[app] ?? .distantPast) > quiet else { return nil }
        alerted[app] = now
        active = app
        return app
    }
    public mutating func reset() { streak = [:]; active = nil }
    public mutating func dismiss() { active = nil }
}
