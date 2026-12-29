import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI
import SyncEngine

struct AwakeSettings: Codable, Equatable {
    var hours = 3.0
    var lidClosed = false
    var displayOn = false
    var useBatteryLimit = true
    var batteryLimit = 20
}

/// Direct calls to macOS power management.
enum Power {
    /// While on, closing the lid does not put the Mac to sleep.
    @discardableResult static func ignoreLid(_ on: Bool) -> Bool {
        let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard connection != 0 else { return false }
        defer { IOServiceClose(connection) }
        var input: [UInt64] = [on ? 1 : 0]
        var outputs: UInt32 = 0
        return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &input, 1, nil, &outputs) == KERN_SUCCESS
    }

    static var lidIsClosed: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return false }
        defer { IOObjectRelease(root) }
        return IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    static func sleepNow() {
        let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        guard connection != 0 else { return }
        IOPMSleepSystem(connection)
        IOServiceClose(connection)
    }

    static var battery: (percent: Int?, onBattery: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return (nil, false) }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return (current * 100 / max, d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue)
        }
        return (nil, false)
    }
}

@MainActor
final class KeepAwake: ObservableObject {
    @Published var settings: AwakeSettings {
        didSet {
            guard settings != oldValue else { return }
            save()
            if active { apply() }
        }
    }
    @Published private(set) var active = false
    @Published private(set) var end: Date?
    @Published private(set) var message: String?

    /// A few minutes before the end, while there is still time to extend it.
    var onEnding: () -> Void = {}
    /// It turned itself off; `message` says why.
    var onStop: () -> Void = {}
    static let warning = 300.0
    private var warned = false
    private var assertion: IOPMAssertionID = 0
    private var ignoringLid = false
    private var timer: Timer?
    private let path = Paths.state + "/awake.json"
    /// Exists only while the lid is ignored; after a crash it tells us to restore normal behavior.
    private let lidMarker = Paths.state + "/lid-override"

    init() {
        settings = FileManager.default.contents(atPath: path)
            .flatMap { try? JSONDecoder().decode(AwakeSettings.self, from: $0) } ?? AwakeSettings()
        if FileManager.default.fileExists(atPath: lidMarker), Power.ignoreLid(false) {
            try? FileManager.default.removeItem(atPath: lidMarker)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    var statusText: String {
        guard active else { return "Off" }
        guard let end else { return "Until you turn it off" }
        let today = Calendar.current.isDateInToday(end)
        return "Until \(end.formatted(date: today ? .omitted : .abbreviated, time: .shortened))"
    }

    /// `hours == nil` means no time limit.
    func start(hours: Double?) {
        message = nil
        end = hours.map { Date().addingTimeInterval($0 * 3600) }
        // A very short session needs no warning.
        warned = hours.map { $0 * 3600 < 2 * Self.warning } ?? false
        active = true
        apply()
        guard active else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
        check()
    }

    func extend(hours: Double) {
        guard active, let old = end else { return }
        end = max(old, Date()).addingTimeInterval(hours * 3600)
        warned = false
    }

    func stop() {
        let sleepAfter = ignoringLid && Power.lidIsClosed && !hasExternalDisplay
        release()
        // With the lid closed macOS already missed its moment to sleep, so ask for it.
        if sleepAfter { Power.sleepNow() }
    }

    /// Right-click on the menu bar icon or the island: turn on indefinitely, or turn off.
    func toggle() { active ? stop() : start(hours: nil) }

    private var hasExternalDisplay: Bool {
        NSScreen.screens.contains {
            guard let id = $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return false }
            return CGDisplayIsBuiltin(id) == 0
        }
    }

    private func check() {
        guard active else { return }
        let battery = Power.battery
        let thermal = ProcessInfo.processInfo.thermalState
        guard let reason = AwakePolicy.stopReason(
            end: end, now: Date(), battery: battery.percent, onBattery: battery.onBattery,
            batteryLimit: settings.useBatteryLimit ? settings.batteryLimit : nil,
            lidMode: settings.lidClosed, hot: thermal == .serious || thermal == .critical) else {
            // Reapplied regularly: a power source change can reset it.
            if ignoringLid { Power.ignoreLid(true) }
            if let end, !warned, end.timeIntervalSinceNow <= Self.warning + 10 {
                warned = true
                onEnding()
            }
            return
        }
        switch reason {
        case .timeUp: message = "Turned off: the time is up"
        case .lowBattery: message = "Turned off: battery at \(battery.percent ?? 0)%"
        case .tooHot: message = "Turned off: the Mac is too hot"
        }
        onStop()
        stop()
    }

    private func apply() {
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        let type = settings.displayOn ? kIOPMAssertPreventUserIdleDisplaySleep : kIOPMAssertPreventUserIdleSystemSleep
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "NovartMac keep awake" as CFString, &assertion)
        guard result == kIOReturnSuccess else {
            assertion = 0
            release()
            message = "macOS refused the request"
            return
        }
        if settings.lidClosed != ignoringLid { setLid(settings.lidClosed) }
    }

    private func setLid(_ on: Bool) {
        if on {
            try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: lidMarker, contents: nil)
        }
        if Power.ignoreLid(on) {
            ignoringLid = on
            if !on { try? FileManager.default.removeItem(atPath: lidMarker) }
        } else { message = "Lid-closed mode couldn’t be changed" }
    }

    private func release() {
        timer?.invalidate()
        timer = nil
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        if ignoringLid { setLid(false) }
        active = false
        end = nil
    }

    private func save() {
        try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
        try? JSONEncoder().encode(settings).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
