import AppKit
import AppSound
import CoreAudio
import SyncEngine

// MARK: - Engine

/// Moves the sound of single apps and leaves the rest of the Mac alone.
/// Nobody can choose the microphone of one app this way, so for that the whole Mac still switches, but only while the app listens.
@MainActor
final class AppSoundEngine: AudioRoutingEngine {
    var onEvent: (AudioEvent) -> Void = { _ in }
    private(set) var access: AudioAccess { didSet { if access != oldValue { onEvent(.changed) } } }
    private let microphones: DeviceProfileEngine, mixer: SoundMixer, permission: SoundPermission
    private var state = AudioState(), failed: Set<AudioRule.ID> = []
    /// Apps that were told once that their headphones aren't connected.
    private var told: Set<AudioRule.ID> = []
    private var asking = false, checking = false

    init(_ hardware: AudioHardware, mixer: SoundMixer, permission: SoundPermission = .system) {
        microphones = DeviceProfileEngine(hardware)
        self.mixer = mixer
        self.permission = permission
        access = permission.check()
        microphones.onEvent = { [weak self] in self?.onEvent($0) }
        mixer.onFailed = { [weak self] in
            self?.failed = $0
            self?.onEvent(.changed)
        }
    }

    func reach(_ control: AudioControl) -> AudioReach { control == .input ? .mac : .app }

    func update(_ rules: [AudioRule], _ state: AudioState) {
        self.state = state
        var listening = state
        for i in listening.apps.indices { listening.apps[i].playing = false }
        microphones.update(rules.map {
            var rule = AudioRule(id: $0.id, name: $0.name)
            rule.on = $0.on
            rule.input = $0.input
            return rule
        }, listening)

        // Without the permission an app would be taken over and then be silent.
        guard access == .allowed else { return mixer.apply([:]) }
        let rules = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        // An app with a rule keeps its route while it is closed, so the rule already holds when it comes back.
        let closed = rules.values.filter { rule in !state.apps.contains { $0.id == rule.id } }.map { AudioApp(id: $0.id, name: $0.name) }
        mixer.apply(Dictionary((state.apps + closed).compactMap { app in AudioRoute(app, rules[app.id], state).map { (app.id, $0) } }, uniquingKeysWith: { $1 }))

        told = told.filter { rules[$0]?.output.map { state.device($0) == nil } ?? false }
        for app in state.apps where app.playing && !told.contains(app.id) {
            guard let rule = rules[app.id], rule.on, let output = rule.output, state.device(output) == nil else { continue }
            told.insert(app.id)
            onEvent(.missing(rule, [output]))
        }
    }

    func status(_ rule: AudioRule) -> AudioRuleStatus {
        let microphone = microphones.status(rule)
        guard rule.on, rule.changesSound, access == .allowed, microphone == .idle else { return microphone }
        return failed.contains(rule.id) ? .failed : state.apps.contains { $0.id == rule.id && $0.playing } ? .active : .idle
    }

    func skip(_ app: AudioRule.ID) { microphones.skip(app) }

    func stop() {
        microphones.stop()
        mixer.apply([:])
        mixer.finish()
    }

    // MARK: Permission

    func askForAccess() {
        guard access == .notAsked, !asking else { return }
        asking = true
        permission.ask { allowed in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.asking = false
                    self.access = allowed ? .allowed : .denied
                }
            }
        }
    }

    func checkAccess() {
        guard access == .denied, !checking else { return }
        checking = true
        let check = permission.checkAgain
        Task {
            let new = await Task.detached { check() }.value
            checking = false
            if new != .denied { access = new == .allowed ? .afterReopening : new }
        }
    }
}

/// The permission "System Audio Recording". macOS has no public way to see it or to ask for it, so the functions are looked up while running.
/// If a future version removes them the answer is no, and every app simply plays as usual.
struct SoundPermission: Sendable {
    var check: @Sendable () -> AudioAccess
    var ask: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
    /// macOS answers a running app from memory. Only a new process learns what was changed in System Settings.
    var checkAgain: @Sendable () -> AudioAccess

    static let argument = "--sound-access"
    static let system = SoundPermission(check: {
        typealias Check = @convention(c) (CFString, CFDictionary?) -> Int
        switch find("TCCAccessPreflight", as: Check.self)?(service as CFString, nil) {
        case 0: return .allowed
        case 2: return .notAsked
        default: return .denied
        }
    }, ask: { answer in
        typealias Ask = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        if let ask = find("TCCAccessRequest", as: Ask.self) { ask(service as CFString, nil, answer) } else { answer(false) }
    }, checkAgain: {
        let process = Process(), pipe = Pipe()
        process.executableURL = Bundle.main.executableURL
        process.arguments = [argument]
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return .denied }
        let answer = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: answer, encoding: .utf8).flatMap(AudioAccess.init) ?? .denied
    })

    private static let service = "kTCCServiceAudioCapture"
    private static func find<T>(_ name: String, as type: T.Type) -> T? {
        // Without the explanation in its Info.plist, macOS ends an app that asks.
        guard Bundle.main.object(forInfoDictionaryKey: "NSAudioCaptureUsageDescription") != nil,
              let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW), let symbol = dlsym(library, name) else { return nil }
        return unsafeBitCast(symbol, to: type)
    }
}

// MARK: - Mixer

/// Moves the sound of apps. The trial copies use a pretend one.
protocol SoundMixer: AnyObject, Sendable {
    /// Apps whose sound can't be moved, so they play as if they had no rule.
    @MainActor var onFailed: (Set<String>) -> Void { get set }
    /// A route for every app that could play. Apps that are left out play as usual again.
    func apply(_ routes: [String: AudioRoute])
    /// Waits until everything asked for is done.
    func finish()
}

/// The real one, with Core Audio taps. If the app quits or crashes, macOS removes them and every app plays as usual.
@available(macOS 14.2, *)
final class TapMixer: SoundMixer, @unchecked Sendable {
    @MainActor var onFailed: (Set<String>) -> Void = { _ in }
    private let queue = DispatchQueue(label: "sound of apps", qos: .userInitiated)

    // Used only on the queue.
    private var routes: [String: AudioRoute] = [:], taps: [String: AppTap] = [:]
    /// What didn't work. It is tried again once something about it changes.
    private var failed: [String: AudioRoute] = [:]
    private var looking = false

    init() {
        var address = CoreAudioObject.address(kAudioHardwarePropertyServiceRestarted)
        AudioObjectAddPropertyListenerBlock(CoreAudioObject.system.id, &address, queue) { [weak self] _, _ in
            // The sound system of macOS started again and has forgotten everything.
            guard let self else { return }
            self.taps.values.forEach { $0.end() }
            self.taps = [:]
            self.failed = [:]
            self.queue.asyncAfter(deadline: .now() + 1) { self.carryOut() }
        }
    }

    func finish() { queue.sync {} }

    func apply(_ routes: [String: AudioRoute]) {
        queue.async {
            self.routes = routes
            self.carryOut()
        }
    }

    private func carryOut() {
        let before = Set(failed.keys)
        failed = failed.filter { id, old in routes[id].map { $0.output == old.output && $0.gain == old.gain && $0.processes == old.processes } ?? false }
        for (id, tap) in taps where routes[id].map({ $0.processes.isEmpty && !tap.comesBack }) ?? true {
            tap.end()
            taps[id] = nil
        }
        for (id, route) in routes {
            if let tap = taps[id] {
                if !tap.change(to: route) { fail(id) }
            } else if route.needed, !route.processes.isEmpty, failed[id] == nil {
                taps[id] = AppTap(id, route)
                if taps[id] == nil { fail(id) }
            }
        }
        tell(before)
        look()
    }

    private func fail(_ id: String) {
        taps[id]?.end()
        taps[id] = nil
        failed[id] = routes[id]
    }

    private func tell(_ before: Set<String>) {
        let now = Set(failed.keys)
        if now != before { DispatchQueue.main.async { MainActor.assumeIsolated { self.onFailed(now) } } }
    }

    /// Nothing reports a device that has stopped asking for sound, so a route is looked at while its app plays, and shortly after.
    private func look() {
        guard !looking, taps.values.contains(where: \.needsCare) else { return }
        looking = true
        queue.asyncAfter(deadline: .now() + AppTap.settling) {
            self.looking = false
            let before = Set(self.failed.keys)
            for (id, tap) in self.taps {
                switch tap.look() {
                case .fine: break
                case .done:
                    tap.end()
                    self.taps[id] = nil
                case .broken: self.fail(id)
                }
            }
            self.tell(before)
            self.look()
        }
    }
}

/// The sound of one app: a tap that takes it from macOS, and a device that plays it.
@available(macOS 14.2, *)
private final class AppTap {
    enum Health { case fine, done, broken }
    static let settling: TimeInterval = 2

    /// The tap finds the sound process of the app by itself when that starts again.
    let comesBack: Bool
    private var route: AudioRoute, changed = DispatchTime.now()
    private let description: CATapDescription
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown), proc: AudioDeviceIOProcID?, sound: AppSoundRef?
    /// How much was moved until the device last rested, and until the last look.
    private var rested: UInt64 = 0, seen: UInt64 = 0
    private var stuck = false

    init?(_ id: String, _ route: AudioRoute) {
        self.route = route
        description = CATapDescription(stereoMixdownOfProcesses: route.processes)
        description.uuid = UUID()
        description.name = "NovartMac"
        description.isPrivate = true
        // From the first moment, so the app is never heard outside its rule.
        description.muteBehavior = .muted
        // The helper of Safari belongs to other apps as well, so only processes named after the app can come back by name.
        let named = route.processes.allSatisfy { CoreAudioObject(id: $0).text(kAudioProcessPropertyBundleID)?.hasPrefix(id) == true }
        if #available(macOS 26, *), named {
            description.isProcessRestoreEnabled = true
            comesBack = true
        } else { comesBack = false }
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return nil }
        guard route.gain == 0 || connect() else {
            end()
            return nil
        }
    }

    /// Returns whether it worked.
    func change(to new: AudioRoute) -> Bool {
        let old = route
        guard new != old else { return true }
        route = new
        changed = .now()
        if new.processes != old.processes, !new.processes.isEmpty {
            description.processes = new.processes
            var address = CoreAudioObject.address(kAudioTapPropertyDescription), value = description
            let status = withUnsafePointer(to: &value) { AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0) }
            guard status == noErr else { return false }
        }
        if new.output != old.output { disconnect() }
        if let sound { AppSoundSetGain(sound, new.gain) }
        return new.gain == 0 || sound != nil || connect()
    }

    func end() {
        disconnect()
        AudioHardwareDestroyProcessTap(tap)
    }

    // MARK: Device

    /// A device only this app can see: the output, with the tap in front of it.
    private func connect() -> Bool {
        guard let output = CoreAudioObject.device(route.output), let parts = output.parts else { return false }
        let made: [String: Any] = [
            kAudioAggregateDeviceUIDKey: CoreAudioObject.own + UUID().uuidString, kAudioAggregateDeviceNameKey: "NovartMac", kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceMainSubDeviceKey: parts.main, kAudioAggregateDeviceIsStackedKey: parts.stacked, kAudioAggregateDeviceSubDeviceListKey: parts.devices,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
            // It waits for the first sound of the app, so nothing runs while the app is silent and nothing is lost when it starts.
            kAudioAggregateDeviceTapAutoStartKey: true,
        ]
        guard AudioHardwareCreateAggregateDevice(made as CFDictionary, &device) == noErr else { return false }
        let stereo = output.numbers(kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput), object = CoreAudioObject(id: device)
        let sound = AppSoundCreate(0, stereo.count == 2 && stereo[0] > 0 ? stereo[0] - 1 : 0, stereo.count == 2 && stereo[1] > 0 ? stereo[1] - 1 : 1)
        AppSoundSetGain(sound, route.gain)
        self.sound = sound
        rested = 0
        seen = 0
        guard !object.list(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput).isEmpty,
              AudioDeviceCreateIOProcID(device, AppSoundMove, UnsafeMutableRawPointer(sound), &proc) == noErr, let proc else {
            disconnect()
            return false
        }
        object.useOnlyLastInput(proc)
        guard AudioDeviceStart(device, proc) == noErr else {
            disconnect()
            return false
        }
        return true
    }

    private func disconnect() {
        if device != kAudioObjectUnknown {
            if let proc {
                AudioDeviceStop(device, proc)
                AudioDeviceDestroyIOProcID(device, proc)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        // The sound thread may still be in its last piece.
        if let sound { DispatchQueue.global().asyncAfter(deadline: .now() + 1) { AppSoundRelease(sound) } }
        device = AudioObjectID(kAudioObjectUnknown)
        proc = nil
        sound = nil
    }

    // MARK: Care

    /// The device woke up for the app and doesn't stop by itself.
    private var isAwake: Bool { sound.map { AppSoundCount($0) != rested } ?? false }
    var needsCare: Bool { !route.needed || isAwake || sound != nil && (route.playing || route.gain == 0) }

    func look() -> Health {
        let settled = changed + Self.settling * 0.9 <= .now()
        if !route.needed, settled || !route.playing { return .done }
        guard settled, let sound else { return .fine }
        guard route.gain > 0 else {
            // The tap alone keeps it silent.
            disconnect()
            return .fine
        }
        let count = AppSoundCount(sound), moves = count != seen
        seen = count
        if route.playing {
            if moves { stuck = false; return .fine }
            // Once more from the beginning. After that the app is better off without its rule than silent.
            if stuck { return .broken }
            stuck = true
            disconnect()
            return connect() ? .fine : .broken
        }
        if count != rested, let proc {
            AudioDeviceStop(device, proc)
            rested = AppSoundCount(sound)
            guard AudioDeviceStart(device, proc) == noErr else { return .broken }
        }
        return .fine
    }
}

private extension CoreAudioObject {
    /// The output may have microphones of its own. Nobody listens to them here, so they stay off.
    func useOnlyLastInput(_ proc: AudioDeviceIOProcID) {
        let count = list(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).count
        guard count > 1 else { return }
        // The function, the number of streams, and a switch for each.
        let size = 12 + 4 * count, usage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { usage.deallocate() }
        usage.storeBytes(of: unsafeBitCast(proc, to: UnsafeRawPointer.self), as: UnsafeRawPointer.self)
        usage.storeBytes(of: UInt32(count), toByteOffset: 8, as: UInt32.self)
        for i in 0..<count { usage.storeBytes(of: i == count - 1 ? 1 : 0, toByteOffset: 12 + 4 * i, as: UInt32.self) }
        var address = Self.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(size), usage)
    }
}
