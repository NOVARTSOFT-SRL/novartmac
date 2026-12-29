import AppKit
import SyncEngine

/// The whole Mac switches to the devices of the app whose rule counts, and goes back afterwards.
@MainActor
final class DeviceProfileEngine: AudioRoutingEngine {
    var onEvent: (AudioEvent) -> Void = { _ in }
    private let hardware: AudioHardware
    private var planner = ProfilePlanner(), state = AudioState()
    private var waiting = false

    init(_ hardware: AudioHardware) { self.hardware = hardware }

    func reach(_ control: AudioControl) -> AudioReach { .mac }
    func status(_ rule: AudioRule) -> AudioRuleStatus { planner.status(rule) }

    func update(_ rules: [AudioRule], _ state: AudioState) {
        self.state = state
        let plan = planner.update(rules, state, now: Date())
        hardware.perform(plan.commands)
        plan.events.forEach(onEvent)
        guard planner.isWaiting, !waiting else { return }
        // The volumes are read again too: the user may have changed one meanwhile.
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.waiting = false
            self?.hardware.refresh()
        }
    }

    func skip(_ app: AudioRule.ID) {
        planner.skip(app)
        hardware.refresh()
    }

    func stop() { hardware.perform(planner.stop(state)) }
}

/// The devices, the apps that use sound and the rules. The views and the messages talk to this, and this talks to the engine.
@MainActor
final class AudioRouter: ObservableObject {
    @Published private(set) var state = AudioState()
    @Published private(set) var settings = AudioSettings()
    @Published private(set) var status: [AudioRule.ID: AudioRuleStatus] = [:]
    @Published private(set) var access: AudioAccess
    /// The app whose rule is open in the settings.
    @Published var opened: AudioRule.ID?

    var onApplied: (AudioRule) -> Void = { _ in }
    var onMissing: (AudioRule, [String]) -> Void = { _, _ in }
    /// The output changed by itself or in the system, not from here.
    var onOutput: (AudioDevice) -> Void = { _ in }
    /// Bluetooth headphones went to call quality, or came back.
    var onCallQuality: (AudioDevice?) -> Void = { _ in }

    let engine: AudioRoutingEngine
    private let hardware: AudioHardware
    private let path = Paths.state + "/audio.json"
    private var routing = false, watching = false
    private var saving: DispatchWorkItem?, checking: DispatchWorkItem?
    private var lastOutput: String?, told: String?, quietUntil = Date.distantPast

    /// Another engine, such as one with a virtual device, is given here.
    init(hardware: AudioHardware = CoreAudioHardware(), engine: AudioRoutingEngine? = nil) {
        self.hardware = hardware
        if let engine { self.engine = engine } else if #available(macOS 14.2, *) { self.engine = AppSoundEngine(hardware, mixer: TapMixer()) } else { self.engine = DeviceProfileEngine(hardware) }
        access = self.engine.access
        settings = FileManager.default.contents(atPath: path).flatMap { try? JSONDecoder().decode(AudioSettings.self, from: $0) } ?? AudioSettings()
        // This app plays nothing itself.
        settings.rules.removeAll { $0.id == Bundle.main.bundleIdentifier }
        self.engine.onEvent = { [weak self] in self?.heard($0) }
        hardware.onChange = { [weak self] in self?.changed($0) }
    }

    /// `routing`: the feature is on. `watching`: only the messages about the output are wanted.
    func configure(routing: Bool, watching: Bool) {
        guard routing != self.routing || watching != self.watching else { return }
        let was = self.routing || self.watching
        if self.routing, !routing { engine.stop() }
        self.routing = routing
        self.watching = watching
        if routing || watching { if was { hardware.refresh() } else { hardware.start() } } else {
            hardware.stop()
            state = AudioState()
            lastOutput = nil
        }
        if !routing { status = [:] }
    }

    /// The app quits: everything goes back to what it was.
    func quit() {
        if routing { engine.stop() }
        hardware.finish()
        if saving != nil { write() }
    }

    // MARK: Changes

    private func changed(_ new: AudioState) {
        guard routing || watching else { return }
        if new != state { state = new }
        if settings.remember(new.devices) { save() }
        if routing { update() }
        check()
    }

    private func update() {
        engine.update(settings.rules, state)
        readStatus()
    }
    private func readStatus() {
        let new = Dictionary(settings.rules.map { ($0.id, engine.status($0)) }, uniquingKeysWith: { $1 })
        if new != status { status = new }
    }

    private func heard(_ event: AudioEvent) {
        switch event {
        case .applied(let rule):
            quiet()
            onApplied(rule)
        case .missing(let rule, let ids): onMissing(rule, ids.map { device($0)?.name ?? "The device" })
        case .changed:
            if access != engine.access {
                access = engine.access
                if routing { update() }
            } else { readStatus() }
        }
    }

    /// What is worth a message, a moment later: Bluetooth goes back and forth while it connects, and a rule may already change it.
    private func check() {
        let quality = state.inCallQuality ? state.output : nil
        if quality == nil, told != nil {
            told = nil
            onCallQuality(nil)
        }
        guard lastOutput != state.output || told != quality else { return }
        guard lastOutput != nil else { return lastOutput = state.output }
        checking?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.lastOutput != self.state.output {
                self.lastOutput = self.state.output
                // Devices that apps make for themselves are nothing anybody plugged in.
                if Date() > self.quietUntil, let device = self.state.device(self.state.output), device.kind != .virtual { self.onOutput(device) }
            }
            if self.routing, self.state.inCallQuality, self.told == nil, let device = self.state.sharedHeadset {
                self.told = self.state.output
                self.onCallQuality(device)
            }
        }
        checking = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// The change comes from here, so it needs no message.
    private func quiet() { quietUntil = Date().addingTimeInterval(3) }

    // MARK: Devices

    /// Also finds devices that aren't connected now.
    func device(_ id: String?) -> AudioDevice? { state.device(id) ?? id.flatMap { id in settings.devices.first { $0.id == id } } }
    func isConnected(_ id: String) -> Bool { state.device(id) != nil }
    var outputs: [AudioDevice] { sorted(state.devices.filter(\.output)) }
    var inputs: [AudioDevice] { sorted(state.devices.filter(\.input)) }
    /// For the rules: devices that were connected before can be chosen as well.
    var knownOutputs: [AudioDevice] { outputs + settings.devices.filter { $0.output && !isConnected($0.id) } }
    var knownInputs: [AudioDevice] { inputs + settings.devices.filter { $0.input && !isConnected($0.id) } }
    /// The ones of the Mac first, then what was plugged in, then the ones of other apps.
    private func sorted(_ devices: [AudioDevice]) -> [AudioDevice] {
        func rank(_ device: AudioDevice) -> Int { device.kind == .builtIn ? 0 : device.kind == .virtual ? 2 : 1 }
        return devices.sorted { (rank($0), $0.name, $0.id) < (rank($1), $1.name, $1.id) }
    }

    func use(output id: String) {
        quiet()
        hardware.perform([.output(id)])
    }
    func use(input id: String) { hardware.perform([.input(id)]) }

    /// The volume of the Mac itself. Nil when its output has none, like most displays.
    var level: (volume: Int, muted: Bool)? { state.output.flatMap { state.levels[$0] }.flatMap { level in level.volume.map { ($0, level.muted == true) } } }
    func set(volume: Int) {
        guard let output = state.output, let level else { return }
        hardware.perform([.volume(volume, on: output)] + (level.muted ? [.mute(false, on: output)] : []))
    }
    func toggleMute() {
        guard let output = state.output, let level else { return }
        hardware.perform([.mute(!level.muted, on: output)])
    }

    /// Headphones that a rule would use as output and microphone at once, together with what it leaves as it is.
    func sharedHeadset(_ rule: AudioRule) -> AudioDevice? {
        state.sharedHeadset(output: rule.output ?? state.output, input: rule.input ?? state.input, known: settings.devices)
    }

    /// Where the volume of a new rule starts: what its device has now.
    func level(_ rule: AudioRule) -> Int { (rule.output ?? state.output).flatMap { state.levels[$0]?.volume } ?? 50 }

    /// The device of a rule, when it is connected and has no volume of its own, like most displays.
    func withoutVolume(_ rule: AudioRule) -> AudioDevice? {
        state.device(rule.output ?? state.output).flatMap { state.levels[$0.id]?.volume == nil ? $0 : nil }
    }

    // MARK: Apps and rules

    /// Apps that use sound now, then those with a rule, then the others that can use it.
    var apps: [AudioApp] {
        let running = Set(state.apps.map(\.id))
        return sorted(openApps + settings.rules.filter { !running.contains($0.id) }.map { AudioApp(id: $0.id, name: $0.name) })
    }
    /// For the notch, where a closed app would only take up room.
    var openApps: [AudioApp] { sorted(state.apps.filter { !$0.background || $0.inUse || rule($0.id) != nil }) }
    private func sorted(_ apps: [AudioApp]) -> [AudioApp] {
        func rank(_ app: AudioApp) -> Int { app.inUse ? 0 : rule(app.id) != nil ? 1 : 2 }
        return apps.sorted { a, b in rank(a) != rank(b) ? rank(a) < rank(b) : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
    }
    var shape: AudioShape { AudioShape(devices: max(outputs.count, inputs.count), apps: openApps.count, notes: (state.sharedHeadset != nil ? 1 : 0) + (needsAccess ? 1 : 0)) }
    func rule(_ app: AudioApp.ID) -> AudioRule? { settings.rules.first { $0.id == app } }

    /// A rule waits for the permission.
    var needsAccess: Bool { access != .allowed && settings.rules.contains { $0.on && $0.changesSound } }
    /// Someone looks at the rules, maybe after a change in System Settings.
    func checkAccess() { engine.checkAccess() }
    func askForAccess() { engine.askForAccess() }

    /// Makes the rule when there is none yet.
    func change(_ app: AudioApp, _ edit: (inout AudioRule) -> Void) {
        var rule = rule(app.id) ?? AudioRule(id: app.id, name: app.name)
        edit(&rule)
        store(rule)
    }
    /// From the notch: a rule comes with the first change, and goes when nothing is left of it.
    func adjust(_ app: AudioApp, _ edit: (inout AudioRule) -> Void) {
        var rule = rule(app.id) ?? AudioRule(id: app.id, name: app.name)
        edit(&rule)
        rule.on = true
        if rule.isEmpty { remove(app.id) } else { store(rule) }
    }
    private func store(_ rule: AudioRule) {
        if let i = settings.rules.firstIndex(where: { $0.id == rule.id }) { settings.rules[i] = rule } else { settings.rules.append(rule) }
        save()
        // The question of macOS comes with the first change that needs it, never by itself.
        if rule.on, rule.changesSound { engine.askForAccess() }
        if routing { update() }
    }
    func remove(_ app: AudioApp.ID) {
        settings.rules.removeAll { $0.id == app }
        save()
        if routing { update() }
    }
    /// Until the app stops using sound.
    func undo(_ rule: AudioRule) {
        quiet()
        engine.skip(rule.id)
    }

    /// What a rule does, in a few words.
    func summary(_ rule: AudioRule) -> String {
        [rule.output.map { device($0)?.name ?? "Unknown device" }, rule.input.flatMap { id in device(id).map { rule.output == nil ? $0.name : "mic: " + $0.name } },
         rule.muted ? "muted" : rule.volume.map { "\($0)%" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// The same for what really changed: devices that aren't connected are left out.
    func applied(_ rule: AudioRule) -> String {
        var done = rule
        if let id = rule.output, !isConnected(id) { done.output = nil }
        if let id = rule.input, !isConnected(id) { done.input = nil }
        return summary(done)
    }

    // MARK: Saving

    /// A slider changes many times in a second, so the file is written once it rests.
    private func save() {
        saving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.write() }
        saving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    private func write() {
        saving?.cancel()
        saving = nil
        try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(settings).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
