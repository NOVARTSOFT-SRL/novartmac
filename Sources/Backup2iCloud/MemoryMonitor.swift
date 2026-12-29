import AppKit
import SwiftUI
import SyncEngine

/// What uses the memory. Reads only while its list is visible.
@MainActor
final class MemoryMonitor: ObservableObject {
    enum Place { case island, window }
    /// Quitting takes two clicks, because some apps take a lot of work with them.
    enum Step: Equatable { case sure, quitting, waiting, failed(String) }

    @Published private(set) var apps: [AppMemory] = []
    /// The ones that can be quit from here.
    @Published private(set) var quittable: Set<String> = []
    @Published private(set) var isShort = false
    @Published private(set) var steps: [String: Step] = [:]
    /// Smaller ones make no difference.
    static let least: UInt64 = 50 * 1_048_576

    /// What it asks of macOS. Trials use their own, so they never quit an app of the user.
    struct Programs {
        var read: @Sendable () -> (apps: [AppMemory], isShort: Bool) = { (AppMemory.read(), AppMemory.isShort()) }
        var canQuit: @MainActor (AppMemory) -> Bool = { !running($0).isEmpty }
        /// The app may ask to save something first, or refuse.
        var quit: @MainActor (AppMemory) -> Void = { running($0).forEach { $0.terminate() } }
        var show: @MainActor (AppMemory) -> Void = { running($0).first?.activate() }

        @MainActor private static func running(_ app: AppMemory) -> [NSRunningApplication] {
            // Parts of macOS start again by themselves.
            guard !app.path.hasPrefix("/System/Library/") else { return [] }
            return NSWorkspace.shared.runningApplications.filter {
                guard app.pids.contains($0.processIdentifier), $0.processIdentifier != getpid(), !$0.isTerminated, let path = $0.bundleURL?.path else { return false }
                // The app itself, not one of the helpers inside: without those its windows would break before it can ask to save.
                return EnergySampler.app(path + "/") == path && ($0.activationPolicy == .regular || $0.activationPolicy == .accessory && !app.path.hasPrefix("/System/"))
            }
        }
    }
    var programs = Programs()
    /// Docker has its own way to stop everything in order. Nil for every other app; the function returns what went wrong.
    var closeDocker: (AppMemory) -> (@MainActor () async -> String?)? = { _ in nil }

    private var places: Set<Place> = [], timer: Timer?, reading = false
    private var ending: [String: DispatchWorkItem] = [:]

    func set(_ place: Place, visible: Bool) {
        if visible { places.insert(place) } else { places.remove(place) }
        if places.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            t.tolerance = 0.3
            RunLoop.main.add(t, forMode: .common)
            timer = t
            look()
        }
    }

    private func look() {
        guard !reading else { return }
        reading = true
        Task {
            let read = programs.read, new = await Task.detached { read() }.value
            reading = false
            var list = new.apps.filter { $0.bytes >= Self.least }
            // Between the two clicks nothing changes places.
            if !steps.isEmpty {
                let places = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($1.path, $0) })
                list = list.enumerated().sorted { (places[$0.element.path] ?? .max, $0.offset) < (places[$1.element.path] ?? .max, $1.offset) }.map(\.element)
            }
            let able = Set(list.filter(programs.canQuit).map(\.path))
            withAnimation(IslandMotion.reduced || apps.isEmpty ? nil : .snappy(duration: 0.3)) {
                if apps != list { apps = list }
                if quittable != able { quittable = able }
                if isShort != new.isShort { isShort = new.isShort }
            }
        }
    }

    // MARK: Quitting

    /// The first click asks, the second one quits.
    func quit(_ app: AppMemory) {
        switch steps[app.path] {
        case nil, .failed: set(.sure, app, until: 5)
        case .sure: end(app)
        case .waiting: programs.show(app)
        case .quitting: break
        }
    }

    private func set(_ step: Step?, _ app: AppMemory, until seconds: Double? = nil) {
        ending[app.path]?.cancel()
        ending[app.path] = nil
        withAnimation(IslandMotion.reduced ? nil : .snappy(duration: 0.25)) { steps[app.path] = step }
        guard let seconds else { return }
        let work = DispatchWorkItem { [weak self] in self?.set(nil, app) }
        ending[app.path] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func end(_ app: AppMemory) {
        set(.quitting, app)
        Task {
            if let close = closeDocker(app) {
                let problem = await close()
                look()
                return problem.map { set(.failed($0), app, until: 8) } ?? set(nil, app)
            }
            programs.quit(app)
            // Most are gone in a second. One that stays is probably asking something behind the other windows.
            for i in 0..<240 {
                try? await Task.sleep(for: .milliseconds(500))
                guard programs.canQuit(app) else { break }
                if i == 9 { set(.waiting, app) }
            }
            look()
            set(nil, app)
        }
    }
}

// MARK: - Text

extension AppMemory {
    var name: String { Self.name(path) }
    private var runsContainers: Bool { ["Docker.app", "OrbStack.app"].contains((path as NSString).lastPathComponent) }

    /// The large things inside that the name doesn't tell.
    var contents: String? {
        let large = parts.filter { $0.bytes >= 100 * 1_048_576 }.prefix(2).map { "\($0.name) \(memory($0.bytes))" }
        return large.isEmpty ? nil : "With " + large.joined(separator: " and ")
    }
    /// What else is lost with it.
    func consequence(containers: Int) -> String {
        // Without the Dev Services feature nobody counts them.
        if runsContainers { return containers == 0 ? "This stops everything that runs in it" : containers == 1 ? "This stops a running container" : "This stops \(containers) running containers" }
        let names = parts.filter { $0.bytes >= 10 * 1_048_576 }.prefix(3).map(\.name)
        return names.isEmpty ? "This closes all its windows" : "This also ends " + ListFormatter.localizedString(byJoining: names)
    }
    var hint: String {
        runsContainers ? "\(name) can keep memory that its containers no longer use. You can lower the limit in its settings, under Resources." : ""
    }
}

/// The line under the name and the button, the same in the island and in the settings.
private struct MemoryState {
    let detail: String?, button: String?, alarm: Bool

    @MainActor init(_ app: AppMemory, _ list: MemoryMonitor, containers: Int) {
        let able = list.quittable.contains(app.path)
        switch list.steps[app.path] {
        case nil: (detail, button, alarm) = (app.contents, able ? "Quit" : nil, false)
        case .sure: (detail, button, alarm) = (app.consequence(containers: containers), "Quit Now", true)
        case .quitting: (detail, button, alarm) = ("Quitting…", nil, false)
        case .waiting: (detail, button, alarm) = ("Still open. It may be asking something", "Show", false)
        case .failed(let problem): (detail, button, alarm) = (problem, "Quit", false)
        }
    }
}

// MARK: - Island

/// Takes the place of the home page after a click on RAM or Swap.
struct MemoryPage: View {
    @EnvironmentObject var list: MemoryMonitor
    @EnvironmentObject var monitor: SystemMonitor
    let back: () -> Void

    static let row: CGFloat = 42, header: CGFloat = 44
    /// Half a row shows that there is more below.
    static let height: CGFloat = 10 + header + 10 + 1 + 6 + row * 5.5

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Button(action: back) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .frame(width: 32, height: 32).background(.white.opacity(0.14), in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).help("Back to Home").accessibilityLabel("Back to Home")
                VStack(alignment: .leading, spacing: 2) {
                    Text("What Uses the Memory").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text(list.isShort ? "Your Mac is short of memory, so it can be slow" : summary).font(.system(size: 11)).foregroundStyle(list.isShort ? .orange : .white.opacity(0.6)).monospacedDigit()
                }
                .lineLimit(1)
                Spacer(minLength: 6)
                Text(percent(monitor.memoryFraction)).font(.system(size: 24, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(.white).contentTransition(.numericText())
                    .help(summary).accessibilityLabel("\(percent(monitor.memoryFraction)) in use")
            }
            .frame(height: Self.header).padding(.bottom, 10)
            Divider().overlay(.white.opacity(0.12)).padding(.bottom, 6)
            if list.apps.isEmpty {
                Text("Measuring…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5)).frame(maxWidth: .infinity, minHeight: 60)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(list.apps) { MemoryRow(app: $0).transition(.opacity) } }.padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.92), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            }
        }
        .padding(.horizontal, 22).padding(.top, 10).frame(maxHeight: .infinity, alignment: .top)
    }

    private var summary: String {
        "\(memory(monitor.memoryUsed)) of \(memory(monitor.memoryTotal)) in use" + (monitor.swap.used > 0 ? " · \(memory(monitor.swap.used)) moved to the SSD" : "")
    }
}

private struct MemoryRow: View {
    @EnvironmentObject var list: MemoryMonitor
    @EnvironmentObject var monitor: SystemMonitor
    @EnvironmentObject var dev: DevMonitor
    let app: AppMemory
    private static let columns: (bar: CGFloat, number: CGFloat, button: CGFloat) = (120, 58, 78)

    var body: some View {
        let state = MemoryState(app, list, containers: dev.containersRunning)
        // Compared with the memory of the Mac, unless one app has even more.
        let most = max(monitor.memoryTotal, list.apps.first?.bytes ?? 0), part = most > 0 ? Double(app.bytes) / Double(most) : 0
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
                if let detail = state.detail { Text(detail).font(.system(size: 11)).foregroundStyle(state.alarm ? .orange : .white.opacity(0.55)).monospacedDigit().id(detail).transition(.opacity) }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Capsule().fill(.purple.opacity(0.22)).frame(width: Self.columns.bar, height: 6)
                .overlay(alignment: .leading) { Capsule().fill(LinearGradient(colors: [.purple, .pink], startPoint: .leading, endPoint: .trailing)).frame(width: max(6, Self.columns.bar * part)) }
                .accessibilityHidden(true)
            Text(memory(app.bytes)).font(.system(size: 12.5, weight: .semibold, design: .rounded)).foregroundStyle(.white).monospacedDigit().contentTransition(.numericText())
                .lineLimit(1).frame(width: Self.columns.number, alignment: .trailing)
            // Without a button the column stays, so the bars are all in one line.
            ZStack(alignment: .trailing) {
                Color.clear.frame(height: 1)
                if list.steps[app.path] == .quitting { ProgressView().controlSize(.small) }
                else if let title = state.button {
                    Button(title) { list.quit(app) }.buttonStyle(QuitStyle(alarm: state.alarm)).accessibilityLabel("\(title) \(app.name)")
                }
            }
            .frame(width: Self.columns.button)
        }
        .frame(height: MemoryPage.row).help(app.hint).accessibilityElement(children: .contain)
    }
}

private struct QuitStyle: ButtonStyle {
    let alarm: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
            .padding(.horizontal, 11).frame(height: 25).background(alarm ? .red.opacity(configuration.isPressed ? 1 : 0.85) : .white.opacity(configuration.isPressed ? 0.3 : 0.16), in: Capsule()).contentShape(Capsule())
    }
}

// MARK: - Settings

/// In the System page of the settings.
struct MemorySection: View {
    @EnvironmentObject var list: MemoryMonitor
    @EnvironmentObject var dev: DevMonitor

    var body: some View {
        Section {
            if list.apps.isEmpty { Text("Measuring…").foregroundStyle(.secondary) }
            ForEach(list.apps.prefix(6)) { row($0) }
        } header: { Text("Using the Most Memory") } footer: {
            Footnote("Each app with everything it started, also what was moved to the storage. macOS doesn’t share the numbers of its system processes.")
        }
    }

    private func row(_ app: AppMemory) -> some View {
        let state = MemoryState(app, list, containers: dev.containersRunning)
        return HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name)
                if let detail = state.detail { Text(detail).font(.subheadline).foregroundStyle(state.alarm ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)) }
            }
            .lineLimit(1)
            Spacer()
            Text(memory(app.bytes)).foregroundStyle(.secondary)
            if list.steps[app.path] == .quitting { ProgressView().controlSize(.small) }
            else if let title = state.button { Button(title) { list.quit(app) }.tint(state.alarm ? .red : nil).accessibilityLabel("\(title) \(app.name)") }
            // Keeps the numbers in one line.
            else { Button("Quit") {}.hidden() }
        }
        .help(app.hint)
    }
}
