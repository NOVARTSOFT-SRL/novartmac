import AppKit
import SyncEngine

/// Looks every half minute for a processor that stays very hot or fully busy. Works only while its messages are on.
@MainActor
final class LoadMonitor {
    /// What happened, the value and the app that uses the most energy.
    var onLoad: (LoadWatch.Event, Double, String?) -> Void = { _, _, _ in }
    private var watch = LoadWatch(), sampler = EnergySampler()
    private var last: SystemCounters?
    private var timer: Timer?
    private var cpu = false, temperature = false

    func configure(cpu: Bool, temperature: Bool) {
        guard cpu != self.cpu || temperature != self.temperature else { return }
        self.cpu = cpu
        self.temperature = temperature
        timer?.invalidate()
        timer = nil
        watch = LoadWatch()
        last = nil
        guard cpu || temperature else { return }
        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func look() {
        let now = SystemCounters.read(), usage = last.map { SystemRates(from: $0, to: now).cpu }
        last = now
        Task {
            let heat = temperature ? await Task.detached { ChipTemperature.shared.read() }.value : nil
            check(cpu: cpu ? usage : nil, heat: heat)
        }
    }

    func check(cpu: Double?, heat: Double?) {
        if let event = watch.check(cpu: cpu, temperature: heat, now: Date()) {
            let app = sampler.sample().max { $0.value < $1.value }?.key
            onLoad(event, (event == .hot ? heat : cpu) ?? 0, app.map(PowerMonitor.name))
        } else if watch.suspicious {
            // The apps are measured only when a message may come next.
            sampler = EnergySampler()
            _ = sampler.sample()
        }
    }
}

/// Says once when the storage is almost full, and again only after there was room.
@MainActor
final class StorageMonitor {
    var onLow: (Int64, Double) -> Void = { _, _ in }
    private var timer: Timer?
    private static let key = "storageMessageShown"

    func configure(_ on: Bool) {
        guard on != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard on else { return }
        let t = Timer(fire: Date().addingTimeInterval(60), interval: 1800, repeats: true) { [weak self] _ in
            Task { @MainActor in
                let space = await Task.detached { SystemStats.diskSpace() }.value
                self?.check(free: space.free, total: space.total)
            }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func check(free: Int64, total: Int64) {
        guard total > 0 else { return }
        let part = Double(free) / Double(total), shown = UserDefaults.standard.bool(forKey: Self.key)
        if part < 0.1, !shown {
            UserDefaults.standard.set(true, forKey: Self.key)
            onLow(free, 1 - part)
        } else if part > 0.12, shown { UserDefaults.standard.removeObject(forKey: Self.key) }
    }
}
