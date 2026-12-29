import SwiftUI
import SyncEngine

/// Reads usage only while someone is looking. With no visible place there is no timer.
@MainActor
final class SystemMonitor: ObservableObject {
    enum Place: Hashable { case panel, island, window, notch }

    @Published private(set) var rates = SystemRates()
    @Published private(set) var memoryUsed: UInt64 = 0
    /// Memory that didn't fit and was moved to the storage.
    @Published private(set) var swap: (used: UInt64, total: UInt64) = (0, 0)
    /// How busy the graphics processor is, 0...1. Nil when macOS doesn't tell.
    @Published private(set) var gpu: Double?
    @Published private(set) var disk: (free: Int64, total: Int64) = (0, 0)
    @Published private(set) var history: [SystemRates] = []
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var gpuHistory: [Double] = []
    /// The hottest point of the processor in °C; nil when it isn't wanted or can't be read.
    @Published private(set) var temperature: Double?
    @Published private(set) var temperatureHistory: [Double] = []
    /// The last minutes for the graphs on the home page. It goes on while only the numbers beside the notch are visible, so the graphs are full when the notch opens.
    @Published private(set) var trail: [Moment] = []
    struct Moment { let date: Date, cpu: Double, gpu: Double, download: Double, upload: Double, fan: Double, temperature: Double? }
    /// Empty on a Mac without fans.
    @Published private(set) var fans: [Fans.Speed] = []
    /// The fastest one: with two fans they turn almost the same.
    var fan: Fans.Speed? { fans.max { $0.now < $1.now } }
    static let trailLength: TimeInterval = 180
    @Published private(set) var top = TopUsage.memory
    var wantsTemperature = false { didSet { if !wantsTemperature, temperature != nil { temperature = nil } else if wantsTemperature, !oldValue, running { readTemperature() } } }
    /// Wanted, and this Mac has the sensors. Known before the first reading, so the numbers around it don’t move.
    var hasTemperature: Bool { wantsTemperature && !noSensors }
    @Published private(set) var noSensors = false
    /// Readings in a row without a temperature.
    private var missed = 0
    let memoryTotal = ProcessInfo.processInfo.physicalMemory

    private(set) var samples = 0
    private var places: Set<Place> = []
    private var timer: Timer?
    private var last: SystemCounters?
    var running: Bool { timer != nil }

    var memoryFraction: Double { memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0 }
    /// Compared with the memory of the Mac. The space for swap grows with its contents, so that says nothing.
    var swapFraction: Double { memoryTotal > 0 ? Double(swap.used) / Double(memoryTotal) : 0 }
    var diskFraction: Double { disk.total > 0 ? 1 - Double(disk.free) / Double(disk.total) : 0 }

    func set(_ place: Place, visible: Bool) {
        let wasQuiet = quiet
        if visible { places.insert(place) } else { places.remove(place) }
        if places.isEmpty {
            timer?.invalidate()
            timer = nil
            last = nil
        } else if timer == nil || wasQuiet && !quiet { start() }
    }

    /// Only the small numbers beside the notch are visible, and those can wait longer.
    private var quiet: Bool { places.isSubset(of: [.notch]) }

    private func start() {
        history = []
        memoryHistory = []
        gpuHistory = []
        temperatureHistory = []
        // Nothing was read for a while: the old values would look as if they were recent.
        if let end = trail.last?.date, Date().timeIntervalSince(end) > 15 { trail = [] }
        timer?.invalidate()
        last = SystemCounters.read()
        readMemory()
        gpu = SystemStats.gpu()
        fans = Fans.shared.read()
        Task {
            let space = await Task.detached { SystemStats.diskSpace() }.value
            disk = space
        }
        readTemperature()
        // The first value comes quickly, then every 2 seconds.
        schedule(after: 0.5)
    }

    private func schedule(after delay: Double) {
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        t.tolerance = delay * 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func sample() {
        let now = SystemCounters.read()
        if let last { rates = SystemRates(from: last, to: now) }
        last = now
        readMemory()
        gpu = SystemStats.gpu()
        let speeds = Fans.shared.read()
        if speeds != fans { fans = speeds }
        samples += 1
        history = (history + [rates]).suffix(60)
        memoryHistory = (memoryHistory + [memoryFraction]).suffix(60)
        let date = Date()
        trail = trail.filter { date.timeIntervalSince($0.date) < Self.trailLength + 6 } + [Moment(date: date, cpu: rates.cpu, gpu: gpu ?? 0, download: rates.download, upload: rates.upload, fan: fan?.fraction ?? 0, temperature: temperature)]
        if let gpu { gpuHistory = (gpuHistory + [gpu]).suffix(60) }
        let new = TopUsage.pick(cpu: rates.cpu, memory: memoryFraction, gpu: gpu ?? 0, now: top)
        if new != top { top = new }
        readTemperature()
        schedule(after: quiet ? 5 : 2)
    }

    private func readMemory() {
        memoryUsed = SystemStats.memoryUsed()
        swap = SystemStats.swap()
    }

    private func readTemperature() {
        guard wantsTemperature else { return }
        Task {
            let new = await Task.detached { ChipTemperature.shared.read() }.value
            guard wantsTemperature else { return }
            if let new {
                missed = 0
                noSensors = false
                temperature = new
                temperatureHistory = (temperatureHistory + [new]).suffix(60)
            } else {
                // One failed reading says nothing: the last value stays for a moment, and its place stays for good.
                missed += 1
                if temperatureHistory.isEmpty, temperature == nil, missed == 1 { noSensors = true }
                if missed >= 5, temperature != nil { temperature = nil }
            }
        }
    }
}

func speed(_ bytesPerSecond: Double) -> String {
    if bytesPerSecond < 1000 { return "0 KB/s" }
    if bytesPerSecond < 1_000_000 { return "\(Int(bytesPerSecond / 1000)) KB/s" }
    return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
}

/// Memory is counted in steps of 1024, as in Activity Monitor.
func memory(_ bytes: UInt64) -> String {
    let megabytes = Double(bytes) / 1_048_576
    return megabytes < 1000 ? "\(Int(megabytes.rounded())) MB" : String(format: "%.1f GB", megabytes / 1024)
}

/// In the unit chosen in System Settings.
func degrees(_ celsius: Double) -> String {
    let fahrenheit = UserDefaults.standard.string(forKey: "AppleTemperatureUnit").map { $0 == "Fahrenheit" } ?? (Locale.current.measurementSystem == .us)
    return "\(Int((fahrenheit ? celsius * 9 / 5 + 32 : celsius).rounded()))°"
}
/// Apple's processors work normally up to about 100°.
private func heat(_ celsius: Double) -> Color? { celsius >= 95 ? .red : celsius >= 80 ? .orange : nil }

func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
private func level(_ value: Double) -> Color { value > 0.9 ? .red : value > 0.8 ? .orange : .accentColor }

/// Beside the notch and on the home page. A Mac that works well often uses 80% of its memory, so the warning starts later.
private func strain(_ value: Double) -> Color? { value > 0.95 ? .red : value > 0.9 ? .orange : nil }

/// The thin bar under a value.
private struct Meter: View {
    let value: Double
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(level(value)).frame(width: max(4, g.size.width * min(1, max(0, value))))
                }
        }
        .frame(height: 4)
    }
}

/// To the right of the notch: what is used the most now, and the temperature.
struct UsageBadge: View {
    @EnvironmentObject var monitor: SystemMonitor
    let usage: Bool, temperature: Bool
    /// A click while the memory is what is used the most.
    let showMemory: () -> Void
    static let usageWidth: CGFloat = 56, temperatureWidth: CGFloat = 30

    var body: some View {
        HStack(spacing: 0) {
            if usage {
                let (name, value) = most
                HStack(spacing: 4) {
                    Text(name).font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                    Text(percent(value)).foregroundStyle(strain(value) ?? .white.opacity(0.85)).contentTransition(.numericText())
                }
                .frame(width: Self.usageWidth, height: 26).contentShape(Rectangle())
                .gesture(TapGesture().onEnded(showMemory), isEnabled: monitor.top == .memory)
                .help(monitor.top == .memory ? "See what uses the memory" : "")
            }
            if temperature, let celsius = monitor.temperature {
                Text(degrees(celsius)).foregroundStyle(heat(celsius) ?? .white.opacity(0.85)).contentTransition(.numericText()).frame(width: Self.temperatureWidth)
                    .accessibilityLabel("Processor temperature, \(degrees(celsius))")
            }
        }
        .font(.system(size: 11, weight: .semibold)).monospacedDigit().lineLimit(1)
    }

    private var most: (String, Double) {
        switch monitor.top {
        case .cpu: return ("CPU", monitor.rates.cpu)
        case .memory: return ("RAM", monitor.memoryFraction)
        case .gpu: return ("GPU", monitor.gpu ?? 0)
        }
    }
}

/// Compact version for the menu.
struct SystemStrip: View {
    @EnvironmentObject var monitor: SystemMonitor

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .topLeading), count: 4), alignment: .leading, spacing: 12) {
            cell("CPU", percent(monitor.rates.cpu), monitor.rates.cpu)
            cell("RAM", percent(monitor.memoryFraction), monitor.memoryFraction)
            cell("SSD", percent(monitor.diskFraction), monitor.diskFraction)
            VStack(alignment: .leading, spacing: 3) {
                Text("Network").font(.system(size: 10)).foregroundStyle(.secondary)
                Text("↓ \(speed(monitor.rates.download))")
                Text("↑ \(speed(monitor.rates.upload))").foregroundStyle(.secondary)
            }
            .font(.system(size: 11, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func cell(_ title: String, _ value: String, _ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 10)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit()
            Meter(value: fraction)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The home page: graphs for what changes every second, and under them rings for what has a limit.
struct SystemReadings: View {
    @EnvironmentObject var monitor: SystemMonitor
    let showMemory: () -> Void
    static let height = GraphRow.height + GaugeRow.spacing + RingCell.height
    static let heatScale: [Gradient.Stop] = [.init(color: .green, location: 0), .init(color: .green, location: 0.5), .init(color: .yellow, location: 0.64), .init(color: .orange, location: 0.73), .init(color: .red, location: 0.86)]
    /// The ring is full a little above what the processor allows.
    static let hottest = 110.0
    private static let down = Color(red: 0.6, green: 0.62, blue: 1), up = Color.mint, fan = Color(red: 0.62, green: 0.85, blue: 1)

    var body: some View {
        VStack(spacing: GaugeRow.spacing) {
            GaugeRow(height: GraphRow.height) {
                busy("cpu.fill", "CPU", monitor.rates.cpu, strain(monitor.rates.cpu) ?? .cyan, \.cpu).columns(monitor.gpu == nil ? 2 : 1).help("Processor, the last \(minutes)")
                // A graphics processor at its limit is only working, so it never warns.
                if let gpu = monitor.gpu { busy("cube.fill", "GPU", gpu, Color(red: 0.36, green: 0.6, blue: 1), \.gpu).columns(1).help("Graphics processor, the last \(minutes)") }
                network.columns(monitor.fans.isEmpty ? 2 : 1)
                if let fan = monitor.fan { cooling(fan).columns(1) }
            }
            GaugeRow {
                if monitor.hasTemperature {
                    let celsius = monitor.temperature
                    RingCell(symbol: celsius.flatMap(heat) == nil ? "thermometer.medium" : "thermometer.high", value: celsius.map(degrees) ?? "–",
                             detail: "Temperature" + (celsius.map { $0 >= 95 ? " · Hot" : $0 >= 80 ? " · Warm" : "" } ?? ""), fraction: (celsius ?? 0) / Self.hottest, paint: .scale(Self.heatScale))
                        .help("The hottest point of the processor")
                }
                Button(action: showMemory) { ring("memorychip.fill", "RAM", monitor.memoryFraction, .purple, .pink, opens: true) }.buttonStyle(RingStyle()).columns(1)
                    .help("Memory in use. Click to see what uses it.")
                ring("internaldrive.fill", "SSD", monitor.diskFraction, .teal, .mint).help("\(bytes(monitor.disk.free)) available")
                Button(action: showMemory) { RingCell(symbol: "arrow.left.arrow.right", value: memory(monitor.swap.used), detail: "Swap", fraction: monitor.swapFraction, paint: .fill(.purple, .pink), opens: true) }
                    .buttonStyle(RingStyle()).columns(1)
                    .help("Memory that didn’t fit and was moved to the SSD. The ring is full at \(memory(monitor.memoryTotal)), as much as this Mac has. Click to see what uses it.")
            }
        }
    }

    private func ring(_ symbol: String, _ name: String, _ value: Double, _ a: Color, _ b: Color, opens: Bool = false) -> some View {
        let warning = strain(value)
        return RingCell(symbol: symbol, value: percent(value), detail: name, fraction: value, paint: .fill(warning ?? a, warning ?? b), opens: opens).columns(1)
    }

    private func busy(_ symbol: String, _ name: String, _ value: Double, _ color: Color, _ key: KeyPath<SystemMonitor.Moment, Double>) -> some View {
        GraphTile(lines: [.init(points: points(key), color: color)], text: 70) {
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 17).accessibilityHidden(true)
                CellText(value: percent(value), detail: name)
            }
        }
    }

    /// Both directions on one scale, so they can be compared. It follows the fastest moment, but a quiet network stays flat.
    private var network: some View {
        let most = max(200_000, monitor.trail.map { max($0.download, $0.upload) }.max() ?? 0)
        return GraphTile(lines: [.init(points: points(\.upload, most), color: Self.up), .init(points: points(\.download, most), color: Self.down)], text: 90) {
            VStack(alignment: .leading, spacing: 1) {
                line("arrow.down", speed(monitor.rates.download), Self.down, "Download")
                line("arrow.up", speed(monitor.rates.upload), Self.up, "Upload")
            }
        }
        .help("Download and upload, the last \(minutes). The top is \(speed(most))")
    }
    /// The fan and the temperature it answers to.
    private func cooling(_ fan: Fans.Speed) -> some View {
        let warm = monitor.temperature.flatMap(heat) ?? .green, shows = monitor.hasTemperature
        var lines = [GraphLine(points: points(\.fan), color: Self.fan)]
        // From a cold Mac to the hottest it may get.
        if shows { lines.insert(.init(points: points(\.temperature).map { CGPoint(x: $0.x, y: ($0.y - 25) / (Self.hottest - 25)) }, color: warm), at: 0) }
        return GraphTile(lines: lines, text: 80) {
            VStack(alignment: .leading, spacing: 1) {
                line("fan.fill", fan.now < 1 ? "Off" : "\(Int(fan.now.rounded()))", Self.fan, "Fan", unit: fan.now < 1 ? "" : "rpm")
                if shows { line("thermometer.medium", monitor.temperature.map(degrees) ?? "–", warm, "Processor temperature") }
            }
        }
        .help("Fan and processor temperature, the last \(minutes). " + (monitor.fans.count > 1 ? monitor.fans.map { "\(Int($0.now)) rpm" }.joined(separator: " and ") + ", the fastest is " : "The fastest is ") + "\(Int(fan.most)) rpm")
    }
    private func line(_ symbol: String, _ text: String, _ color: Color, _ name: String, unit: String = "") -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).foregroundStyle(color).frame(width: 12).accessibilityLabel(name)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(text).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(.white).monospacedDigit().contentTransition(.numericText())
                if !unit.isEmpty { Text(unit).font(.system(size: 9.5)).foregroundStyle(.white.opacity(0.55)) }
            }
            .lineLimit(1)
        }
    }

    /// The graph always reaches the right edge. In the beginning it covers less time, so it isn't an empty tile.
    private var span: TimeInterval {
        guard let first = monitor.trail.first?.date, let last = monitor.trail.last?.date else { return SystemMonitor.trailLength }
        return min(SystemMonitor.trailLength, max(20, last.timeIntervalSince(first)))
    }
    private var minutes: String { span < 90 ? "minute" : "\(Int((span / 60).rounded())) minutes" }
    private func points(_ key: KeyPath<SystemMonitor.Moment, Double>, _ most: Double = 1) -> [CGPoint] {
        guard let end = monitor.trail.last?.date else { return [] }
        return monitor.trail.map { CGPoint(x: 1 - end.timeIntervalSince($0.date) / span, y: $0[keyPath: key] / most) }
    }
    private func points(_ key: KeyPath<SystemMonitor.Moment, Double?>) -> [CGPoint] {
        guard let end = monitor.trail.last?.date else { return [] }
        return monitor.trail.compactMap { moment in moment[keyPath: key].map { CGPoint(x: 1 - end.timeIntervalSince(moment.date) / span, y: $0) } }
    }
}
