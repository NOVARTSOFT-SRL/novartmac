import Foundation
import IOKit

/// The temperature sensors inside the processor. macOS has no public way to read them, so the functions are looked up while running:
/// if a future version removes them, there is simply no temperature. Needs no permission.
public final class ChipTemperature: @unchecked Sendable {
    public static let shared = ChipTemperature()

    private typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias Match = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias Services = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias Property = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias Event = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias Value = @convention(c) (CFTypeRef, Int32) -> Double

    private let lock = NSLock()
    private var ready = false, tried = Date.distantPast
    private var client: CFTypeRef?
    private var sensors: [AnyObject] = []
    private var event: Event?, value: Value?

    /// The hottest point of the processor, in °C. Takes a few hundredths of a second, so never call it on the main thread.
    public func read() -> Double? {
        lock.withLock {
            if !ready { prepare() }
            guard let event, let value else { return nil }
            let temperature: Int64 = 15 // kIOHIDEventTypeTemperature
            let hottest = Self.hottest(sensors.compactMap { sensor in event(sensor, temperature, 0, 0).map { value($0.takeRetainedValue(), Int32(temperature << 16)) } })
            // The connection can get lost, for example while the Mac sleeps. Look for the sensors again, but not at every reading on a Mac without them.
            if hottest == nil, Date().timeIntervalSince(tried) > 10 { ready = false }
            return hottest
        }
    }

    private func prepare() {
        ready = true
        tried = Date()
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return }
        func find<T>(_ name: String, _ type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: type) } }
        guard let create = find("IOHIDEventSystemClientCreate", Create.self), let match = find("IOHIDEventSystemClientSetMatching", Match.self),
              let services = find("IOHIDEventSystemClientCopyServices", Services.self), let property = find("IOHIDServiceClientCopyProperty", Property.self),
              let event = find("IOHIDServiceClientCopyEvent", Event.self), let value = find("IOHIDEventGetFloatValue", Value.self),
              let client = create(nil)?.takeRetainedValue() else { return }
        match(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        self.client = client
        self.event = event
        self.value = value
        sensors = (services(client)?.takeRetainedValue() as [AnyObject]? ?? []).filter {
            Self.isProcessor(property($0, "Product" as CFString)?.takeRetainedValue() as? String ?? "")
        }
    }

    /// The other sensors measure the battery, the storage and the power supply.
    static func isProcessor(_ name: String) -> Bool { name.contains("tdie") || name.contains("ACC MTR Temp") }
    /// Sensors that are off report nonsense such as -9201°.
    static func hottest(_ values: [Double]) -> Double? { values.filter { $0 > 0 && $0 < 130 }.max() }
}

/// The most used of processor, memory and graphics processor.
public enum TopUsage: Equatable, Sendable {
    case cpu, memory, gpu
    /// Changes only for a clear difference, so two close values don't take turns.
    public static func pick(cpu: Double, memory: Double, gpu: Double = 0, now: TopUsage) -> TopUsage {
        func value(_ usage: TopUsage) -> Double { usage == .cpu ? cpu : usage == .memory ? memory : gpu }
        let top = [TopUsage.cpu, .memory, .gpu].max { value($0) < value($1) }!
        return value(top) - value(now) < 0.03 ? now : top
    }
}
