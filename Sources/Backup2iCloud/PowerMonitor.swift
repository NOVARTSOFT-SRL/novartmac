import AppKit
import IOKit.ps
import SwiftUI
import SyncEngine

/// Battery, charger and energy use. Reads a few numbers from the battery driver every 15 seconds, and only when something shows them.
@MainActor
final class PowerMonitor: ObservableObject {
    enum Place { case island, window }
    struct AppUse: Identifiable, Equatable {
        let path: String
        let watts: Double
        var id: String { path }
        @MainActor var name: String { PowerMonitor.name(path) }
    }

    @Published private(set) var reading: BatteryReading?
    @Published private(set) var apps: [AppUse] = []
    @Published private(set) var alert: AppUse?
    /// Low Power Mode, turned on by the user or by macOS.
    @Published private(set) var saving = false
    /// macOS is asking for the password.
    @Published private(set) var isChanging = false
    /// For a moment after a change that failed, on the button itself: an open notch shows no messages.
    @Published private(set) var isRefused = false
    /// Low Power Mode couldn't be changed.
    var onProblem: () -> Void = {}
    @Published private(set) var health: (percent: String, condition: String)?
    var onAlert: (AppUse) -> Void = { _ in }
    /// Called once after plugging in, when the first real numbers arrive.
    var onPlug: (BatteryReading, BatteryReading.Verdict) -> Void = { _, _ in }
    var onMoment: (BatteryWatch.Event, BatteryReading) -> Void = { _, _ in }
    var read: () -> BatteryReading? = BatteryReading.current
    var readSaving: () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// macOS lets only an administrator change it, and shows its own window for the password. The app never sees it.
    var changeSaving: @Sendable (_ on: Bool, _ plugged: Bool) -> Tool.Result = { on, plugged in
        let command = "/usr/bin/pmset \(plugged ? "-c" : "-b") lowpowermode \(on ? 1 : 0)"
        return Tool.run("/usr/bin/osascript", ["-e", "do shell script \"\(command)\" with prompt \"NovartMac wants to turn \(on ? "on" : "off") Low Power Mode.\" with administrator privileges"], timeout: 120)
    }
    private var moments = BatteryWatch()
    private var places: Set<Place> = []
    private var background = false, alerts = false
    private var timer: Timer?, energyTimer: Timer?, liveTimer: Timer?
    private var source: CFRunLoopSource?, savingChanges: Any?
    private var pluggedSince: Date?
    private var announce = false
    private var watch = EnergyWatch(threshold: 3)
    private var watchSampler = EnergySampler(), liveSampler = EnergySampler()
    private var healthDate = Date.distantPast

    var verdict: BatteryReading.Verdict { reading?.verdict(pluggedSince: pluggedSince) ?? .onBattery }

    func configure(enabled: Bool, alerts: Bool, threshold: Double) {
        if watch.threshold != threshold { watch.threshold = threshold }
        if background != enabled {
            background = enabled
            timer?.invalidate()
            timer = nil
            if enabled {
                update()
                timer = every(15) { $0.update() }
                listen()
            } else {
                if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
                source = nil
                savingChanges.map(NotificationCenter.default.removeObserver)
                savingChanges = nil
                saving = false
                reading = nil
                pluggedSince = nil
                moments = BatteryWatch()
            }
        }
        let on = enabled && alerts
        guard on != self.alerts else { return }
        self.alerts = on
        energyTimer?.invalidate()
        energyTimer = nil
        watch.reset()
        alert = nil
        if on {
            watchSampler = EnergySampler()
            energyTimer = every(60) { $0.checkEnergy() }
        }
    }

    func set(_ place: Place, visible: Bool) {
        if visible { places.insert(place) } else { places.remove(place) }
        if places.isEmpty {
            liveTimer?.invalidate()
            liveTimer = nil
        } else if liveTimer == nil {
            update()
            readHealth()
            liveSampler = EnergySampler()
            _ = liveSampler.sample()
            liveTimer = every(4) { $0.update(); $0.sampleApps() }
            // The first list comes sooner.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.liveTimer != nil { self?.sampleApps() } }
        }
    }

    /// Fresh numbers for the home page, without measuring every app.
    func glance() {
        update()
        readHealth()
    }

    private func every(_ seconds: Double, _ work: @escaping @MainActor (PowerMonitor) -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in MainActor.assumeIsolated { if let self { work(self) } } }
        t.tolerance = seconds * 0.2
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// macOS reports plugging in and out at once, and also Low Power Mode.
    private func listen() {
        if savingChanges == nil {
            savingChanges = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            }
        }
        guard source == nil else { return }
        source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let me = Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { me.update() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
    }

    func update() {
        let new = read(), save = readSaving()
        if save != saving { saving = save }
        if let old = reading, let new, old.plugged != new.plugged {
            pluggedSince = new.plugged ? Date() : nil
            announce = new.plugged
            if new.plugged { watch.reset(); alert = nil }
        }
        if new != reading { reading = new }
        if let new, let moment = moments.check(percent: new.percent, plugged: new.plugged, full: new.full) { onMoment(moment, new) }
        if announce, let new, verdict != .measuring {
            announce = false
            onPlug(new, verdict)
        }
    }

    /// Only for the battery or only for the charger, whichever is in use, so the other keeps its setting.
    func toggleSaving() {
        guard !isChanging, !isRefused, let reading else { return }
        let on = !saving, plugged = reading.plugged, change = changeSaving
        isChanging = true
        Task {
            let result = await Task.detached { change(on, plugged) }.value
            isChanging = false
            update()
            // -128: the user closed the window.
            guard !result.ok, !result.error.contains("-128") else { return }
            isRefused = true
            onProblem()
            try? await Task.sleep(for: .seconds(3))
            isRefused = false
        }
    }

    private func sampleApps() {
        let new = liveSampler.sample().sorted { $0.value > $1.value }.prefix(5).filter { $0.value >= 0.05 }.map { AppUse(path: $0.key, watts: $0.value) }
        if new != apps { apps = new }
    }

    private func checkEnergy() {
        let usage = watchSampler.sample()
        guard reading?.plugged == false else { watch.reset(); return }
        if let app = watch.check(usage, now: Date()) {
            let use = AppUse(path: app, watts: usage[app] ?? 0)
            alert = use
            onAlert(use)
        } else if let active = watch.active { alert = AppUse(path: active, watts: usage[active] ?? 0) } else if alert != nil { alert = nil }
    }

    func dismissAlert() {
        watch.dismiss()
        alert = nil
    }

    /// The official health value, the same as in System Settings.
    private func readHealth() {
        guard Date().timeIntervalSince(healthDate) > 6 * 3600 else { return }
        healthDate = Date()
        Task {
            let text = await Task.detached { Tool.run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"], timeout: 15).text }.value
            func value(_ key: String) -> String? {
                text.split(separator: "\n").first { $0.contains("\"\(key)\"") }?.split(separator: "\"").last { $0.contains(where: \.isLetter) || $0.contains("%") }.map(String.init)
            }
            guard let percent = value("sppower_battery_health_maximum_capacity") else { return healthDate = .distantPast }
            health = (percent, value("sppower_battery_health") == "Good" ? "Normal" : "Needs service")
        }
    }

    static let settings = URL(string: "x-apple.systempreferences:com.apple.Battery-Settings.extension")!

    static func name(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
}

// MARK: - Text

func watts(_ value: Double) -> String { abs(value) < 9.95 ? String(format: "%.1f W", abs(value)) : "\(Int(abs(value).rounded())) W" }

extension BatteryReading.Verdict {
    var title: String {
        switch self {
        case .onBattery: return "On Battery"
        case .measuring: return "Measuring the Charger…"
        case .fast: return "Charging Fast"
        case .normal: return "Charging"
        case .slow: return "Charging Slowly"
        case .nearFull: return "Charging, Almost Full"
        case .full: return "Fully Charged"
        case .resting: return "Plugged In, Not Charging"
        case .tooWeak: return "Charger Too Weak"
        }
    }
    /// Fits under a value.
    var short: String {
        switch self {
        case .measuring: return "Measuring…"
        case .nearFull: return "Almost Full"
        case .resting: return "Not Charging"
        default: return title
        }
    }
    var explanation: String? {
        switch self {
        case .measuring: return "The first numbers take up to a minute"
        case .slow: return "This charger or dock gives little power"
        case .nearFull: return "Slower near full, to protect the battery"
        case .resting: return "The adapter runs the Mac, the battery rests"
        case .tooWeak: return "The battery drains even though it’s plugged in"
        default: return nil
        }
    }
    var color: Color {
        switch self {
        case .fast, .normal, .nearFull, .full: return .green
        case .slow: return .orange
        case .tooWeak: return .red
        case .onBattery, .measuring, .resting: return .gray
        }
    }
    var symbol: String {
        switch self {
        case .fast, .normal, .slow, .nearFull: return "bolt.fill"
        case .full, .resting, .measuring: return "powerplug.fill"
        case .tooWeak: return "bolt.trianglebadge.exclamationmark.fill"
        case .onBattery: return "battery.75percent"
        }
    }
}

extension BatteryReading {
    /// The number worth seeing: into the battery while charging, otherwise what the Mac uses.
    func headline(_ verdict: Verdict) -> String? {
        switch verdict {
        case .measuring: return nil
        case .fast, .normal, .slow, .nearFull, .tooWeak, .onBattery: return watts(batteryWatts)
        case .full, .resting: return (inputWatts ?? systemWatts).map(watts)
        }
    }
    var timeText: String? { minutes.map { ClaudeUsage.remaining(until: Date(timeIntervalSince1970: Double($0) * 60), from: Date(timeIntervalSince1970: 0)) } }
}

// MARK: - Views

extension BatteryReading.Verdict {
    /// Green whenever the charger is connected and nothing is wrong, charging or not.
    var batteryColor: Color { color == .gray ? .green : color }
}

/// A battery as on iPhone: filled as far as it is charged, with a bolt while it charges. It fills up when it appears and when the charger is connected.
struct BatteryGlyph: View {
    let percent: Int
    let verdict: BatteryReading.Verdict
    var height: CGFloat = 12
    /// Yellow in Low Power Mode, as in the menu bar.
    var saving = false
    @State private var level = 0.0

    private var plugged: Bool { verdict != .onBattery }
    private var fill: Color {
        if saving, verdict != .tooWeak { return .yellow }
        if !plugged { return percent <= 20 ? .red : .white.opacity(0.85) }
        return verdict.batteryColor
    }
    /// The plug is a wide drawing, so it is smaller than the bolt.
    private var mark: (symbol: String, size: CGFloat)? {
        switch verdict {
        case .onBattery: return nil
        case .resting, .measuring: return ("powerplug.fill", 0.62)
        case .fast, .normal, .slow, .nearFull, .full, .tooWeak: return ("bolt.fill", 0.95)
        }
    }

    var body: some View {
        let width = height * 2.1, shape = RoundedRectangle(cornerRadius: height * 0.32, style: .continuous)
        HStack(spacing: height * 0.08) {
            shape.fill(.white.opacity(0.28))
                .overlay(alignment: .leading) { Rectangle().fill(fill).frame(width: width * level) }
                .clipShape(shape)
                .frame(width: width, height: height)
            UnevenRoundedRectangle(bottomTrailingRadius: height * 0.14, topTrailingRadius: height * 0.14).fill(.white.opacity(percent >= 100 ? 0.85 : 0.4))
                .frame(width: height * 0.13, height: height * 0.38)
        }
        // The mark is cut out of the battery, so it stays clear over both the full and the empty part.
        .overlay { if let mark { Image(systemName: mark.symbol).font(.system(size: height * mark.size * 1.07, weight: .black)).scaleEffect(1.38).offset(x: -height * 0.1).blendMode(.destinationOut) } }
        .compositingGroup()
        .overlay { if let mark { Image(systemName: mark.symbol).font(.system(size: height * mark.size, weight: .bold)).foregroundStyle(.white).offset(x: -height * 0.1).symbolEffect(.bounce, value: plugged) } }
        .onAppear { charge(from: plugged ? 0 : nil) }
        .onChange(of: percent) { charge(from: nil) }
        .onChange(of: plugged) { charge(from: plugged ? 0 : nil) }
        .accessibilityHidden(true)
    }

    private func charge(from start: Double?) {
        let target = min(1, max(0.06, Double(percent) / 100))
        guard let start, !IslandMotion.reduced else { return level = target }
        level = start
        withAnimation(.smooth(duration: 1.1).delay(0.15)) { level = target }
    }
}

/// The small sign beside the notch: the battery and the real watts.
struct PowerBadge: View {
    @EnvironmentObject var power: PowerMonitor
    static let width: CGFloat = 68

    var body: some View {
        if let reading = power.reading {
            let verdict = power.verdict
            HStack(spacing: 5) {
                BatteryGlyph(percent: reading.percent, verdict: verdict, saving: power.saving)
                if let text = reading.headline(verdict) {
                    Text(text.replacingOccurrences(of: " W", with: "W")).font(.system(size: 11, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(.white.opacity(0.85)).contentTransition(.numericText())
                }
            }
            .lineLimit(1).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(verdict.title), \(reading.percent)%, \(reading.headline(verdict) ?? "")" + (power.saving ? ", Low Power Mode" : ""))
            .help(power.saving ? "Low Power Mode is on" : "")
        }
    }
}

/// The battery on the home page: how full it is, the real watts, and how long until it is full or empty. The tab has the rest.
struct PowerReadings: View {
    @EnvironmentObject var power: PowerMonitor

    var body: some View {
        if let r = power.reading {
            let verdict = power.verdict, low = !r.plugged && r.percent <= 20, quiet = verdict == .full || verdict == .resting
            GaugeRow(height: BarCell.height) {
                BarCell(value: "\(r.percent)%", label: "battery", detail: [quiet ? verdict.short : nil, power.saving ? "Low Power Mode" : nil].compactMap { $0 }.joined(separator: " · "),
                        fraction: Double(r.percent) / 100, colors: power.saving ? [.yellow, .orange] : low ? [.red, .orange] : [.green, .mint]).columns(2)
                cell(quiet ? "laptopcomputer" : verdict == .onBattery ? "bolt.fill" : verdict.symbol, r.headline(verdict) ?? "–", quiet ? "Mac uses" : verdict.short, verdict == .onBattery ? (low ? .red : .white) : verdict.batteryColor)
                    .help(verdict.explanation ?? (quiet ? "The charger runs the Mac" : "Real power into or out of the battery"))
                if let time = r.timeText { cell("clock.fill", time, r.plugged ? "to full" : "left", low ? .red : .mint) }
                else if r.plugged { cell("powerplug.fill", r.inputWatts.map(watts) ?? "–", r.adapterWatts.map { "\($0) W adapter" } ?? "Adapter", .yellow) }
                else { cell("laptopcomputer", r.systemWatts.map(watts) ?? "–", "Mac uses", .yellow) }
            }
        }
    }

    private func cell(_ symbol: String, _ value: String, _ detail: String, _ color: Color) -> some View {
        RingCell(symbol: symbol, value: value, detail: detail, paint: .fill(color, color), height: BarCell.height).columns(1)
    }
}

/// A click opens the page with all its choices.
private struct SavingSign: View {
    var body: some View {
        Button { NSWorkspace.shared.open(PowerMonitor.settings) } label: {
            Label("Low Power Mode", systemImage: "leaf.fill").labelStyle(.titleAndIcon).font(.system(size: 10, weight: .semibold)).foregroundStyle(.yellow)
                .padding(.horizontal, 7).frame(height: 17).background(.yellow.opacity(0.18), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).help("Your Mac saves energy and can be slower. Click to change it in System Settings.")
    }
}

/// The Battery tab of the island.
struct PowerTab: View {
    @EnvironmentObject var power: PowerMonitor

    var body: some View {
        if let reading = power.reading {
            let verdict = power.verdict
            VStack(spacing: 11) {
                HStack(spacing: 11) {
                    IconTile(symbol: verdict.symbol, color: verdict.color, size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            Text(verdict.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            if power.saving { SavingSign() }
                        }
                        Text(verdict.explanation ?? supply(reading)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 6)
                    if let text = reading.headline(verdict) {
                        Text(text).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white)
                            .contentTransition(.numericText())
                    }
                }
                .frame(height: 44)
                Divider().overlay(.white.opacity(0.12))
                HStack(alignment: .top, spacing: 14) {
                    cell("Charge", "\(reading.percent)%", reading.timeText.map { $0 + (reading.plugged ? " to full" : " left") } ?? " ")
                    cell("Health", power.health?.percent ?? "–", power.health?.condition ?? " ")
                    cell("Cycles", "\(reading.cycles)", "of \(reading.designCycles)")
                    cell(reading.plugged ? "Adapter" : "Mac Uses", reading.plugged ? reading.adapterWatts.map { "\($0) W" } ?? "–" : reading.systemWatts.map(watts) ?? "–",
                         reading.plugged ? reading.inputWatts.map { watts($0) + " in use" } ?? " " : " ")
                }
                Divider().overlay(.white.opacity(0.12))
                apps
            }
            .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            Text("This Mac has no battery").font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func supply(_ r: BatteryReading) -> String {
        if r.plugged { return [r.adapterWatts.map { "\($0) W adapter" }, r.inputWatts.map { "\(watts($0)) coming in" }].compactMap { $0 }.joined(separator: " · ") }
        return r.timeText.map { "About \($0) left" } ?? "Using the battery"
    }

    private func cell(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
            Text(value).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(.white)
            Text(detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).minimumScaleFactor(0.8)
        }
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let alert = power.alert {
                HStack(spacing: 7) {
                    Image(systemName: "flame.fill").foregroundStyle(.orange)
                    Text("\(alert.name) uses a lot of battery").foregroundStyle(.white)
                    Spacer()
                    Button { power.dismissAlert() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 18).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).accessibilityLabel("Dismiss")
                }
                .font(.system(size: 11, weight: .semibold))
            } else { Text("Using the Most Energy").font(.system(size: 10)).foregroundStyle(.white.opacity(0.55)).frame(height: 18) }
            if power.apps.isEmpty { Text("Measuring…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)) }
            ForEach(power.apps.prefix(3)) { EnergyRow(app: $0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct EnergyRow: View {
    let app: PowerMonitor.AppUse
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            Text(app.name).lineLimit(1)
            Spacer()
            Text(watts(app.watts)).monospacedDigit().opacity(0.7)
        }
        .font(.system(size: 12))
    }
}

struct PowerInNotchPicker: View {
    @EnvironmentObject var appearance: Appearance
    var body: some View {
        Picker("Show watts", selection: appearance.binding(\.powerInNotch)) {
            Text("Always").tag(Appearance.PowerInNotch.always)
            Text("When plugged in or in Low Power Mode").tag(Appearance.PowerInNotch.plugged)
            Text("Never").tag(Appearance.PowerInNotch.never)
        }
    }
}

struct BatteryPane: View {
    @EnvironmentObject var power: PowerMonitor
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Form {
            if let r = power.reading {
                let verdict = power.verdict
                Section {
                    LabeledContent {
                        Text(r.headline(verdict) ?? "…").font(.title2.weight(.semibold)).foregroundStyle(.primary)
                    } label: {
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: verdict.symbol, color: verdict.color, size: 26)
                            RowLabel(verdict.title, verdict.explanation ?? "\(r.percent)%" + (r.timeText.map { ", \($0) " + (r.plugged ? "to full" : "left") } ?? ""))
                        }
                    }
                    if r.plugged {
                        LabeledContent("Adapter can give", value: r.adapterWatts.map { "\($0) W" } ?? "Unknown")
                        LabeledContent("Coming in now", value: r.inputWatts.map(watts) ?? "Unknown")
                    }
                    LabeledContent(r.batteryWatts >= 0 ? "Into the battery" : "Out of the battery", value: watts(r.batteryWatts))
                    if let system = r.systemWatts { LabeledContent("The Mac uses", value: watts(system)) }
                    LabeledContent {
                        HStack(spacing: 10) {
                            Text(power.saving ? "On" : "Off")
                            Button("Change…") { NSWorkspace.shared.open(PowerMonitor.settings) }
                        }
                    } label: { RowLabel("Low Power Mode", "Saves energy, but the Mac can be slower") }
                } footer: { Footnote("macOS updates these numbers about once a minute.") }
                Section("Health") {
                    LabeledContent("Maximum capacity", value: power.health?.percent ?? "…")
                    LabeledContent("Condition", value: power.health?.condition ?? "…")
                    LabeledContent("Charge cycles", value: "\(r.cycles) of \(r.designCycles)")
                }
                Section {
                    if power.apps.isEmpty { Text("Measuring…").foregroundStyle(.secondary) }
                    ForEach(power.apps) { EnergyRow(app: $0) }
                } header: { Text("Using the Most Energy") } footer: {
                    Footnote("Processor energy of your own apps. macOS doesn’t share the numbers of its system processes.")
                }
                Section("Options") {
                    if appearance.showsIsland { PowerInNotchPicker() }
                    Toggle(isOn: appearance.binding(\.energyAlert)) {
                        RowLabel("Alert when an app drains the battery", "Only on battery, after 3 minutes of high use")
                    }
                    if appearance.settings.energyAlert {
                        Picker("Alert above", selection: appearance.binding(\.energyLimit)) { ForEach([2.0, 3, 5, 8], id: \.self) { Text("\(Int($0)) W").tag($0) } }
                    }
                }
            } else { Section { Text("This Mac has no battery.").foregroundStyle(.secondary) } }
        }
        .formStyle(.grouped).monospacedDigit()
    }
}
