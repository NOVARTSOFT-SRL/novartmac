import Darwin
import Foundation

/// The memory of one app with everything it started. Covers the user's own processes; macOS hides the system ones.
public struct AppMemory: Equatable, Identifiable, Sendable {
    /// Something inside that isn't the app itself, for example a server started in its terminal.
    public struct Part: Equatable, Sendable {
        public let name: String
        public let bytes: UInt64
        public init(name: String, bytes: UInt64) { self.name = name; self.bytes = bytes }
    }
    public struct Process: Sendable {
        public let pid: Int32, path: String, owner: String, bytes: UInt64
        /// `owner` is the path of the program that macOS holds responsible for this one.
        public init(pid: Int32, path: String, owner: String, bytes: UInt64) { self.pid = pid; self.path = path; self.owner = owner; self.bytes = bytes }
    }

    public let path: String
    /// As in Activity Monitor, with what was compressed or moved to the storage. So all apps together can have more than the Mac.
    public let bytes: UInt64
    /// The largest first.
    public let parts: [Part]
    /// The processes of the app itself, without what it started.
    public let pids: [Int32]
    public var id: String { path }

    public init(path: String, bytes: UInt64, parts: [Part] = [], pids: [Int32] = []) { self.path = path; self.bytes = bytes; self.parts = parts; self.pids = pids }

    /// The largest first.
    public static func group(_ processes: [Process]) -> [AppMemory] {
        func total(_ list: [Process]) -> UInt64 { list.reduce(0) { $0 + $1.bytes } }
        return Dictionary(grouping: processes) { EnergySampler.app($0.owner) }.map { path, all in
            let own = all.filter { EnergySampler.app($0.path) == path }, others = all.filter { EnergySampler.app($0.path) != path }
            let parts = Dictionary(grouping: others) { partName($0.path) }.compactMap { name, list in name.map { Part(name: $0, bytes: total(list)) } }
            return AppMemory(path: path, bytes: total(all), parts: parts.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }, pids: own.map(\.pid).sorted())
        }
        .sorted { ($0.bytes, $1.path) > ($1.bytes, $0.path) }
    }

    /// Nil for the many small helpers of macOS, whose names say nothing.
    static func partName(_ path: String) -> String? {
        let file = (path as NSString).lastPathComponent
        if file == "com.apple.Virtualization.VirtualMachine" { return "virtual machine" }
        return file.hasPrefix("com.apple.") ? nil : name(path)
    }

    public static func name(_ path: String) -> String {
        let app = (EnergySampler.app(path) as NSString).lastPathComponent
        if app.hasSuffix(".app") { return String(app.dropLast(4)) }
        // Some tools are a file named after their version: …/claude/versions/2.1.3
        return path.split(separator: "/").map(String.init).last { part in
            part.contains(where: \.isLetter) && !(part.first == "v" && part.dropFirst().allSatisfy { $0.isNumber || $0 == "." }) && !["versions", "bin"].contains(part)
        } ?? app
    }

    // MARK: Reading

    /// Takes about a hundredth of a second. Needs no permission.
    public static func read() -> [AppMemory] {
        var pids = [Int32](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        return group(pids.prefix(Int(max(0, count))).compactMap { pid in
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard pid > 0, status == 0, let path = path(pid) else { return nil }
            let owner = responsible?(pid) ?? pid
            return Process(pid: pid, path: path, owner: owner == pid || owner <= 0 ? path : Self.path(owner) ?? path, bytes: info.ri_phys_footprint)
        })
    }

    /// macOS has run out of room and works hard to make more. A lot of memory in use alone is normal.
    public static func isShort() -> Bool {
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level > 1
    }

    /// Which program a process belongs to, as Activity Monitor groups them. There is no public function for it, so it is looked up while running:
    /// without it, every program only counts for itself.
    private static let responsible: (@convention(c) (Int32) -> Int32)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (Int32) -> Int32).self) }

    private static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, 4096) > 0 ? String(cString: buffer) : nil
    }
}
