import Foundation

// MARK: - Devices and apps

/// A sound device. macOS gives it the same identifier each time it connects, so a rule can name one that isn't connected now.
public struct AudioDevice: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case builtIn, bluetooth, usb, display, airPlay, phone, virtual, other }
    public let id: String
    public var name: String
    public var kind: Kind
    public var output: Bool, input: Bool

    public init(id: String, name: String, kind: Kind, output: Bool = false, input: Bool = false) {
        self.id = id
        self.name = name
        self.kind = kind
        self.output = output
        self.input = input
    }

    /// Bluetooth headphones are two devices for macOS, "address:output" and "address:input".
    func isSameHeadset(as other: AudioDevice) -> Bool {
        guard kind == .bluetooth, other.kind == .bluetooth else { return false }
        return id.prefix { $0 != ":" } == other.id.prefix { $0 != ":" } || name == other.name
    }
}

/// An app that opened a connection to the sound system.
public struct AudioApp: Hashable, Identifiable, Sendable {
    /// The bundle identifier.
    public let id: String
    public var name: String
    public var playing: Bool, recording: Bool
    /// The devices it plays on now. Most apps follow the Mac, some have a setting of their own.
    public var outputs: [String] = []
    /// The numbers of its processes in Core Audio. Browsers play in a helper.
    public var processes: [UInt32] = []
    /// It has no window and no Dock icon, so it matters only while it uses sound.
    public var background = false
    public var inUse: Bool { playing || recording }

    public init(id: String, name: String, playing: Bool = false, recording: Bool = false) {
        self.id = id
        self.name = name
        self.playing = playing
        self.recording = recording
    }
}

/// Nil where the device has no such control, like most displays.
public struct AudioLevel: Equatable, Sendable {
    /// 0 to 100.
    public var volume: Int?
    public var muted: Bool?
    public init(volume: Int? = nil, muted: Bool? = nil) { self.volume = volume; self.muted = muted }
}

/// What the Mac's sound looks like at one moment.
public struct AudioState: Equatable, Sendable {
    /// The connected devices that can be chosen.
    public var devices: [AudioDevice] = []
    /// What macOS uses for every app that doesn't choose a device itself.
    public var output: String?, input: String?
    public var levels: [String: AudioLevel] = [:]
    /// Microphones that some app is listening to.
    public var listening: Set<String> = []
    public var apps: [AudioApp] = []
    /// False before macOS 14.2, which can't tell which app uses sound.
    public var seesApps = true
    public init() {}

    public func device(_ id: String?) -> AudioDevice? { id.flatMap { id in devices.first { $0.id == id } } }

    /// Bluetooth headphones that would be the output and the microphone at once. Their link has no room for both,
    /// so while the microphone is in use macOS plays everything in call quality (the HFP profile instead of A2DP).
    public func sharedHeadset(output: String?, input: String?, known: [AudioDevice] = []) -> AudioDevice? {
        func find(_ id: String?) -> AudioDevice? { device(id) ?? known.first { $0.id == id } }
        guard let out = find(output), let mic = find(input), out.isSameHeadset(as: mic) else { return nil }
        return out
    }
    public var sharedHeadset: AudioDevice? { sharedHeadset(output: output, input: input) }
    /// The headphones are in call quality now, not only when an app asks for the microphone.
    public var inCallQuality: Bool { sharedHeadset != nil && input.map(listening.contains) == true }

    /// The microphone to use instead of the one in Bluetooth headphones.
    public var betterMicrophone: AudioDevice? {
        let order: [AudioDevice.Kind] = [.builtIn, .usb, .display, .other, .phone]
        return order.lazy.compactMap { kind in devices.first { $0.input && $0.kind == kind } }.first
    }
}

// MARK: - Rules

/// What one app should use. Whatever is nil stays as it is.
public struct AudioRule: Codable, Equatable, Identifiable, Sendable {
    /// The bundle identifier of the app.
    public let id: String
    public var name: String
    public var on = true
    /// Identifiers of devices.
    public var output: String?, input: String?
    /// 0 to 100, where 100 is as loud as without a rule.
    public var volume: Int? { didSet { volume = volume.map { min(100, max(0, $0)) } } }
    public var muted = false

    public init(id: String, name: String) { self.id = id; self.name = name }
    public var isEmpty: Bool { input == nil && !changesSound }
    /// It says something about what the app plays, not only about the microphone.
    public var changesSound: Bool { output != nil || volume != nil || muted }
    var counts: Bool { on && !isEmpty }

    /// The first version saved the volume of the whole Mac as "volume". That is something else, so it isn't read any more.
    private enum CodingKeys: String, CodingKey { case id, name, on, output, input, volume = "appVolume", muted }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? true
        output = try c.decodeIfPresent(String.self, forKey: .output)
        input = try c.decodeIfPresent(String.self, forKey: .input)
        volume = try c.decodeIfPresent(Int.self, forKey: .volume).map { min(100, max(0, $0)) }
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
    }
}

/// The saved file: the rules, and the devices seen so far, so a rule can name headphones that aren't connected.
public struct AudioSettings: Codable, Equatable, Sendable {
    public var rules: [AudioRule] = []
    public var devices: [AudioDevice] = []
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rules = try c.decodeIfPresent([AudioRule].self, forKey: .rules) ?? []
        devices = (try? c.decodeIfPresent([AudioDevice].self, forKey: .devices)) ?? []
    }

    /// Keeps the newest name of every device that was ever connected. Returns whether something is new.
    public mutating func remember(_ connected: [AudioDevice]) -> Bool {
        let old = devices
        for device in connected {
            if let i = devices.firstIndex(where: { $0.id == device.id }) { devices[i] = device } else { devices.append(device) }
        }
        return devices != old
    }
}

// MARK: - Engine

public enum AudioControl: CaseIterable, Sendable { case output, input, volume, mute }
/// Whom a control reaches: nobody (the views leave it out), only the app of the rule, or the whole Mac while that app uses sound.
public enum AudioReach: Sendable { case none, app, mac }

public enum AudioRuleStatus: Equatable, Sendable {
    /// The app doesn't use sound now, or the rule is off.
    case idle
    case active
    /// The rule of another app counts now.
    case waiting(String)
    /// The user pressed Undo.
    case skipped
    /// macOS didn't let the sound be moved, so the app plays as if it had no rule.
    case failed
}

public enum AudioEvent: Equatable, Sendable {
    /// The app started to use sound and the engine changed something of the Mac for it.
    case applied(AudioRule)
    /// The app started to use sound, but these devices of its rule aren't connected.
    case missing(AudioRule, [String])
    /// The permission or the status of a rule is different now.
    case changed
}

/// Whether macOS lets the engine do its work.
public enum AudioAccess: String, Sendable {
    case allowed, notAsked, denied
    /// Allowed in System Settings while the app was running. It counts once the app was opened again.
    case afterReopening
}

/// Carries out the rules. The views, the saved rules and the messages know only this protocol, so the way sound is moved can be replaced without touching them.
///
/// - `DeviceProfileEngine` needs no permission and no driver, but macOS has one output and one input for all apps, so it changes them for the whole Mac while the app of a rule uses sound.
/// - `AppSoundEngine` takes the sound of one app with a Core Audio tap and plays it on any device at any volume. It needs the "System Audio Recording" permission.
///   A tap can't change the microphone of an app, so for that it uses the profiles.
/// - A virtual device (an `AudioServerPlugIn` driver) could later reach the microphone of one app too. It needs an installer and an administrator. `AudioRouter` is where it would be created.
@MainActor
public protocol AudioRoutingEngine: AnyObject {
    func reach(_ control: AudioControl) -> AudioReach
    /// Called with everything there is, each time a rule, a device or an app changes.
    func update(_ rules: [AudioRule], _ state: AudioState)
    func status(_ rule: AudioRule) -> AudioRuleStatus
    /// Leaves an app alone until it stops using sound.
    func skip(_ app: AudioRule.ID)
    /// Puts back what the engine changed. The feature was turned off, or the app quits.
    func stop()
    var onEvent: (AudioEvent) -> Void { get set }

    var access: AudioAccess { get }
    /// Shows the question of macOS, once.
    func askForAccess()
    /// Looks again, because the user may have changed it in System Settings.
    func checkAccess()
}

public extension AudioRoutingEngine {
    var access: AudioAccess { .allowed }
    func askForAccess() {}
    func checkAccess() {}
}

// MARK: - Routes

/// Where the sound of one app has to go, and how loud, so its rule holds.
public struct AudioRoute: Equatable, Sendable {
    public let processes: [UInt32]
    /// The device to play on.
    public let output: String
    /// What the sound is multiplied with. 1 leaves it as it is.
    public let gain: Float
    public let playing: Bool
    /// False when macOS does the same by itself, so nothing has to touch the sound.
    public let needed: Bool

    /// Nil when there is nowhere to play. An app that is closed has a route without processes.
    public init?(_ app: AudioApp, _ rule: AudioRule?, _ state: AudioState) {
        guard let standard = state.output else { return nil }
        let rule = rule?.on == true ? rule : nil
        // Headphones that aren't connected leave the app where it is, at the volume of its rule.
        let chosen = rule?.output.flatMap { state.device($0)?.output == true ? $0 : nil }
        // Meeting apps play on a device they make for themselves, which nobody else can see.
        let own = Set(app.outputs.isEmpty ? [standard] : app.outputs.map { state.device($0) == nil ? standard : $0 })
        processes = app.processes.sorted()
        output = chosen ?? (own.count == 1 ? own.first! : standard)
        gain = rule.map { $0.muted ? 0 : Self.gain($0.volume ?? 100) } ?? 1
        playing = app.playing
        needed = gain != 1 || chosen != nil && own != [output]
    }

    /// Half the volume has to sound half as loud, which takes a quarter of the signal.
    static func gain(_ volume: Int) -> Float { Float(volume * volume) / 10_000 }
}

// MARK: - Device profiles

/// Decides what the whole Mac should use: the devices of the app whose rule counts now, and afterwards what was there before.
/// It only thinks; `DeviceProfileEngine` does what it says.
public struct ProfilePlanner: Sendable {
    public enum Command: Equatable, Sendable {
        case output(String), input(String), volume(Int, on: String), mute(Bool, on: String)
    }
    public struct Plan: Equatable, Sendable { public var commands: [Command] = [], events: [AudioEvent] = [] }

    /// An app that is silent for a moment, like between two songs, keeps its rule.
    public static let pause: TimeInterval = 5
    /// For so long after something was connected, macOS picks devices by itself. Later it was the user.
    public static let settling: TimeInterval = 5
    /// Some devices round the volume.
    private static let rounding = 3

    private struct Moment { let start: Bool, devices: Set<String>, arrived: Set<String>, settling: Bool }
    /// The output or the input.
    private struct Choice {
        /// What the Mac used before a rule changed it.
        var before: String?
        /// Set by the rule. Nil when there is nothing to put back: not changed, unplugged, or the user picked another one.
        var set: String?
        /// macOS has confirmed the change.
        var seen = false

        /// Returns the device to switch to, or nil to leave everything as it is.
        mutating func move(to wanted: String?, from old: String?, now current: String?, _ moment: Moment) -> String? {
            guard let device = wanted, moment.devices.contains(device) else {
                // Nothing to use, so back to what was there, unless someone changed it since.
                defer { self = Choice() }
                guard let set, let before, before != set, moment.devices.contains(before), current == set || !seen && current == before else { return nil }
                return before
            }
            if moment.start || wanted != old || moment.arrived.contains(device) {
                if set == nil { before = current }
                set = device
                seen = current == device
                return seen ? nil : device
            }
            guard set != nil else { return nil }
            if current == device { seen = true } else if seen {
                // Headphones that connect take over the microphone too. That was macOS, not the user.
                seen = false
                if moment.settling { return device }
                self = Choice()
            }
            return nil
        }
    }
    private struct Level { let device: String; var volume: (before: Int, set: Int)?; var muted = false }

    public private(set) var active: AudioRule?
    private var output = Choice(), input = Choice(), level: Level?
    /// Apps with a rule: which ones use sound now, since when, and when they last did.
    private var using: Set<String> = [], started: [String: Date] = [:], last: [String: Date] = [:]
    private var skipped: Set<String> = []
    private var connected: Set<String>?, connectedAt = Date.distantPast

    public init() {}

    /// An app has just become silent, so `update` has to be called again soon even if nothing else changes.
    public var isWaiting: Bool { started.keys.contains { !using.contains($0) } }

    public mutating func update(_ rules: [AudioRule], _ state: AudioState, now: Date) -> Plan {
        let ids = Set(state.devices.map(\.id)), arrived = ids.subtracting(connected ?? ids)
        if let connected, connected != ids { connectedAt = now }
        connected = ids
        noteUse(state.apps, Set(rules.filter(\.counts).map(\.id)), now)

        var plan = Plan()
        let old = active, new = choose(rules, state), start = new?.id != old?.id, earlier = output.set
        active = new
        let moment = Moment(start: start, devices: ids, arrived: arrived, settling: now.timeIntervalSince(connectedAt) < Self.settling)
        let newOutput = output.move(to: new?.output, from: old?.output, now: state.output, moment)
        let newInput = input.move(to: new?.input, from: old?.input, now: state.input, moment)

        // The volume of the next device is set before it is used, and the one of the last device after it, so nothing gets loud.
        var after: [Command] = []
        if start || new?.volume != old?.volume || new?.muted != old?.muted || output.set != earlier {
            let target = newOutput ?? output.set ?? state.output
            // Picked by the user instead of the device of the rule, so its volume stays as it is.
            let lost = !start && new?.output != nil && output.set == nil && earlier != nil
            if new == nil || lost || level?.device != target { after = restoreLevel(state) }
            if let new, let target, !lost { plan.commands += setLevel(new, target, state) }
        }
        plan.commands += [newOutput.map(Command.output), newInput.map(Command.input)].compactMap { $0 } + after
        if start, let new {
            let missing = [new.output, new.input].compactMap { $0 }.filter { !ids.contains($0) }
            if !plan.commands.isEmpty { plan.events.append(.applied(new)) }
            if !missing.isEmpty { plan.events.append(.missing(new, missing)) }
        }
        return plan
    }

    public func status(_ rule: AudioRule) -> AudioRuleStatus {
        if active?.id == rule.id { return .active }
        if skipped.contains(rule.id) { return .skipped }
        return rule.counts && started[rule.id] != nil ? .waiting(active?.name ?? "") : .idle
    }

    public mutating func skip(_ app: String) { if started[app] != nil { skipped.insert(app) } }

    /// Everything goes back.
    public mutating func stop(_ state: AudioState) -> [Command] {
        let plan = update([], state, now: Date())
        self = ProfilePlanner()
        return plan.commands
    }

    // MARK: Which rule counts

    private mutating func noteUse(_ apps: [AudioApp], _ ruled: Set<String>, _ now: Date) {
        using = Set(apps.filter { $0.inUse && ruled.contains($0.id) }.map(\.id))
        for app in apps where using.contains(app.id) {
            if started[app.id] == nil { started[app.id] = now }
            last[app.id] = now
        }
        for (id, time) in last where now.timeIntervalSince(time) >= Self.pause {
            started[id] = nil
            last[id] = nil
            skipped.remove(id)
        }
    }

    /// A call comes before music. Otherwise the app that was first keeps its devices, so a short sound of another one doesn't move them.
    private func choose(_ rules: [AudioRule], _ state: AudioState) -> AudioRule? {
        let calls = Set(state.apps.filter(\.recording).map(\.id))
        return rules.filter { $0.counts && started[$0.id] != nil && !skipped.contains($0.id) }.min { a, b in
            if calls.contains(a.id) != calls.contains(b.id) { return calls.contains(a.id) }
            return (started[a.id]!, a.id) < (started[b.id]!, b.id)
        }
    }

    // MARK: Volume

    private mutating func setLevel(_ rule: AudioRule, _ device: String, _ state: AudioState) -> [Command] {
        let current = state.levels[device] ?? AudioLevel()
        var new = level?.device == device ? level! : Level(device: device), commands: [Command] = []
        if let volume = rule.volume, let now = current.volume {
            if new.volume?.set ?? now != volume { commands.append(.volume(volume, on: device)) }
            new.volume = (new.volume?.before ?? now, volume)
        } else if let old = new.volume {
            commands.append(.volume(old.before, on: device))
            new.volume = nil
        }
        if rule.muted, !new.muted, current.muted == false {
            commands.append(.mute(true, on: device))
            new.muted = true
        } else if !rule.muted, new.muted {
            commands.append(.mute(false, on: device))
            new.muted = false
        }
        level = new.volume != nil || new.muted ? new : nil
        return commands
    }

    private mutating func restoreLevel(_ state: AudioState) -> [Command] {
        guard let old = level else { return [] }
        level = nil
        guard let current = state.levels[old.device] else { return [] }
        var commands: [Command] = []
        if let volume = old.volume, let now = current.volume, abs(now - volume.set) <= Self.rounding, volume.before != volume.set { commands.append(.volume(volume.before, on: old.device)) }
        if old.muted, current.muted == true { commands.append(.mute(false, on: old.device)) }
        return commands
    }
}
