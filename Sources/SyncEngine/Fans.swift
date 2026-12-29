import Foundation
import IOKit

/// The speed of the fans, from the controller that also manages power and heat. Only reads, and needs no permission.
/// A Mac without fans has none here.
public final class Fans: @unchecked Sendable {
    public static let shared = Fans()

    public struct Speed: Equatable, Sendable {
        /// Turns per minute; 0 while the fan is off.
        public var now: Double
        public var most: Double
        public init(now: Double, most: Double) { self.now = now; self.most = most }
        /// 0...1 of the fastest.
        public var fraction: Double { most > 0 ? min(1, max(0, now / most)) : 0 }
    }

    private let lock = NSLock()
    private var connection: io_connect_t = 0
    private var ready = false
    /// What doesn't change: the size and type of each value, and the highest speeds.
    private var kinds: [String: (size: UInt32, type: UInt32)] = [:]
    private var most: [Double] = []

    public func read() -> [Speed] {
        lock.withLock {
            if !ready { prepare() }
            let speeds = most.enumerated().compactMap { i, most in value("F\(i)Ac").map { Speed(now: max(0, $0), most: most) } }
            // A fan is never missing for a moment: connect again the next time.
            if speeds.count < most.count { close() }
            return speeds
        }
    }

    private func prepare() {
        ready = true
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else { return }
        let count = min(8, Int(value("FNum") ?? 0))
        most = (0..<count).map { value("F\($0)Mx") ?? 0 }
    }

    private func close() {
        if connection != 0 { IOServiceClose(connection) }
        connection = 0
        ready = false
        most = []
        kinds = [:]
    }

    // The controller takes and returns one block of 80 bytes. These are the places used in it.
    private enum Place { static let key = 0, size = 28, type = 32, result = 40, command = 42, bytes = 48, all = 80 }

    private func value(_ key: String) -> Double? {
        let code = Self.code(key)
        if kinds[key] == nil {
            guard let answer = call(code, command: 9) else { return nil }
            kinds[key] = (answer.number(Place.size), answer.number(Place.type))
        }
        guard let kind = kinds[key], kind.size <= 32, let answer = call(code, command: 5, size: kind.size) else { return nil }
        return Self.decode(Array(answer[Place.bytes..<Place.bytes + Int(kind.size)]), type: kind.type)
    }

    private func call(_ key: UInt32, command: UInt8, size: UInt32 = 0) -> [UInt8]? {
        guard connection != 0 else { return nil }
        var question = [UInt8](repeating: 0, count: Place.all), answer = question, length = Place.all
        question.set(Place.key, key)
        question.set(Place.size, size)
        question[Place.command] = command
        guard IOConnectCallStructMethod(connection, 2, question, Place.all, &answer, &length) == kIOReturnSuccess, answer[Place.result] == 0 else { return nil }
        return answer
    }

    /// Four letters as one number.
    static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    /// Apple silicon answers with a normal decimal number, Intel with a fixed point one.
    static func decode(_ bytes: [UInt8], type: UInt32) -> Double? {
        switch type {
        case code("flt ") where bytes.count == 4:
            let value = Double(Float(bitPattern: bytes.number(0)))
            return value.isFinite ? value : nil
        case code("fpe2") where bytes.count == 2: return Double(Int(bytes[0]) << 8 | Int(bytes[1])) / 4
        case code("ui8 ") where bytes.count == 1: return Double(bytes[0])
        default: return nil
        }
    }
}

private extension [UInt8] {
    func number(_ place: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(self[place + $1]) << (8 * UInt32($1)) } }
    mutating func set(_ place: Int, _ value: UInt32) { for i in 0..<4 { self[place + i] = UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))) } }
}
