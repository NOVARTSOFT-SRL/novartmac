import Darwin
import Foundation
import IOKit

/// Raw system counters. Rates come from the difference between two readings.
public struct SystemCounters: Sendable, Equatable {
    public var time: Double
    public var cpuBusy: UInt64, cpuTotal: UInt64
    public var received: UInt64, sent: UInt64
    public var diskRead: UInt64, diskWritten: UInt64

    public init(time: Double, cpuBusy: UInt64, cpuTotal: UInt64, received: UInt64, sent: UInt64, diskRead: UInt64, diskWritten: UInt64) {
        self.time = time
        self.cpuBusy = cpuBusy; self.cpuTotal = cpuTotal
        self.received = received; self.sent = sent
        self.diskRead = diskRead; self.diskWritten = diskWritten
    }

    public static func read() -> SystemCounters {
        let cpu = SystemStats.cpuTicks(), net = SystemStats.networkBytes(), disk = SystemStats.diskBytes()
        return SystemCounters(time: ProcessInfo.processInfo.systemUptime, cpuBusy: cpu.busy, cpuTotal: cpu.total,
                              received: net.received, sent: net.sent, diskRead: disk.read, diskWritten: disk.written)
    }
}

public struct SystemRates: Sendable, Equatable {
    public var cpu = 0.0 // 0...1
    public var download = 0.0, upload = 0.0, diskRead = 0.0, diskWrite = 0.0 // bytes per second

    public init() {}
    public init(from old: SystemCounters, to new: SystemCounters) {
        let seconds = new.time - old.time
        guard seconds > 0 else { return }
        // A counter can drop when an interface or disk goes away; the rate is then 0.
        func rate(_ a: UInt64, _ b: UInt64) -> Double { b >= a ? Double(b - a) / seconds : 0 }
        if new.cpuTotal > old.cpuTotal, new.cpuBusy >= old.cpuBusy {
            cpu = min(1, Double(new.cpuBusy - old.cpuBusy) / Double(new.cpuTotal - old.cpuTotal))
        }
        download = rate(old.received, new.received)
        upload = rate(old.sent, new.sent)
        diskRead = rate(old.diskRead, new.diskRead)
        diskWrite = rate(old.diskWritten, new.diskWritten)
    }
}

public enum SystemStats {
    static func cpuTicks() -> (busy: UInt64, total: UInt64) {
        var count: natural_t = 0, size: mach_msg_type_number_t = 0
        var info: processor_info_array_t?
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &size) == KERN_SUCCESS, let info else { return (0, 0) }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(size) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        var busy: UInt64 = 0, total: UInt64 = 0
        for core in 0..<Int(count) {
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + Int(state)])) }
            let used = tick(CPU_STATE_USER) + tick(CPU_STATE_SYSTEM) + tick(CPU_STATE_NICE)
            busy += used
            total += used + tick(CPU_STATE_IDLE)
        }
        return (busy, total)
    }

    /// Memory used, as in Activity Monitor: app + wired + compressed.
    public static func memoryUsed() -> UInt64 {
        var stats = vm_statistics64()
        var size = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { host_statistics64(host, HOST_VM_INFO64, $0, &size) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let app = UInt64(stats.internal_page_count) - min(UInt64(stats.internal_page_count), UInt64(stats.purgeable_count))
        return (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * UInt64(getpagesize())
    }

    /// Memory that macOS moved to the storage because there was no room for it, and the space it has made for that so far.
    public static func swap() -> (used: UInt64, total: UInt64) {
        var usage = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? (usage.xsu_used, usage.xsu_total) : (0, 0)
    }

    /// How busy the graphics processor is, 0...1. Nil when macOS doesn't tell, like in a virtual machine.
    public static func gpu() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var busiest: Double?
        while case let chip = IOIteratorNext(iterator), chip != 0 {
            defer { IOObjectRelease(chip) }
            let s = IORegistryEntryCreateCFProperty(chip, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
            // Intel Macs can have two, and the ones from AMD use another name.
            guard let value = (s?["Device Utilization %"] ?? s?["GPU Activity(%)"]) as? NSNumber else { continue }
            busiest = max(busiest ?? 0, min(1, value.doubleValue / 100))
        }
        return busiest
    }

    /// Physical interfaces only (en*), so VPN traffic is not counted twice.
    static func networkBytes() -> (received: UInt64, sent: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
        length += 4096 // the list can grow between the two calls
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return (0, 0) }
        var received: UInt64 = 0, sent: UInt64 = 0, offset = 0
        buffer.withUnsafeBytes { raw in
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil, String(cString: name).hasPrefix("en") {
                        received += message.ifm_data.ifi_ibytes
                        sent += message.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (received, sent)
    }

    static func diskBytes() -> (read: UInt64, written: UInt64) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return (0, 0) }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0, written: UInt64 = 0
        while case let driver = IOIteratorNext(iterator), driver != 0 {
            defer { IOObjectRelease(driver) }
            guard let s = IORegistryEntryCreateCFProperty(driver, "Statistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any] else { continue }
            read += (s["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (s["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        return (read, written)
    }

    /// Free space as Finder shows it, including what macOS can purge.
    public static func diskSpace() -> (free: Int64, total: Int64) {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys)
        return (values?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values?.volumeTotalCapacity ?? 0))
    }
}
