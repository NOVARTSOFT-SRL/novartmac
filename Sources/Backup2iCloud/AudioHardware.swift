import AppKit
import CoreAudio
import SyncEngine

/// Reads and changes the sound devices of the Mac. The trial copies use a pretend one.
protocol AudioHardware: AnyObject, Sendable {
    @MainActor var onChange: (AudioState) -> Void { get set }
    func start()
    func stop()
    /// Reads everything again; the answer comes with `onChange`, also when nothing is different.
    func refresh()
    func perform(_ commands: [ProfilePlanner.Command])
    /// Waits until everything asked for is done.
    func finish()
}

/// The real one. macOS reports every change, so nothing is checked regularly. Core Audio can take its time, so all of it happens on its own queue.
final class CoreAudioHardware: AudioHardware, @unchecked Sendable {
    @MainActor var onChange: (AudioState) -> Void = { _ in }
    private let queue = DispatchQueue(label: "sound", qos: .userInitiated)

    // Used only on the queue.
    private struct Source: Hashable {
        let object: AudioObjectID, property: AudioObjectPropertySelector
        var scope = kAudioObjectPropertyScopeGlobal, element = kAudioObjectPropertyElementMain
        /// The volume or the mute of the output. It changes many times in a row, so only that is read again.
        var isLevel = false
        var address: AudioObjectPropertyAddress { CoreAudioObject.address(property, scope, element) }
    }
    private var listeners: [Source: AudioObjectPropertyListenerBlock] = [:]
    private var objects: [String: CoreAudioObject] = [:]
    private var last = AudioState()
    private var running = false, pending = false, restarted = false

    func start() { queue.async { self.running = true; self.read() } }
    func refresh() { queue.async { self.read() } }
    func stop() {
        queue.async {
            self.running = false
            self.listen(to: [])
        }
    }

    func finish() { queue.sync {} }

    func perform(_ commands: [ProfilePlanner.Command]) {
        guard !commands.isEmpty else { return }
        queue.async {
            for command in commands {
                switch command {
                case .output(let id): if let object = self.objects[id] { CoreAudioObject.system.set(kAudioHardwarePropertyDefaultOutputDevice, object.id) }
                case .input(let id): if let object = self.objects[id] { CoreAudioObject.system.set(kAudioHardwarePropertyDefaultInputDevice, object.id) }
                case .volume(let volume, let id): self.objects[id]?.volume = Float32(volume) / 100
                case .mute(let muted, let id): self.objects[id]?.set(kAudioDevicePropertyMute, UInt32(muted ? 1 : 0), kAudioObjectPropertyScopeOutput)
                }
            }
        }
    }

    // MARK: Reading

    /// Several things change together, for example when headphones connect.
    private func changed() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.05) {
            self.pending = false
            self.read()
        }
    }

    private func read() {
        guard running else { return }
        if restarted {
            // The sound system of macOS started again, and all numbers are new.
            restarted = false
            listen(to: [])
        }
        let system = CoreAudioObject.system
        var state = AudioState(), uids: [AudioObjectID: String] = [:]
        var sources = Set([kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyServiceRestarted]
            .map { Source(object: system.id, property: $0) })
        objects = [:]
        for object in system.list(kAudioHardwarePropertyDevices) {
            guard let device = object.device else { continue }
            objects[device.id] = object
            uids[object.id] = device.id
            state.devices.append(device)
            if device.output { state.levels[device.id] = object.level }
            if device.input, device.kind == .bluetooth {
                if object.number(kAudioDevicePropertyDeviceIsRunningSomewhere) == 1 { state.listening.insert(device.id) }
                sources.insert(Source(object: object.id, property: kAudioDevicePropertyDeviceIsRunningSomewhere))
            }
        }
        state.output = system.number(kAudioHardwarePropertyDefaultOutputDevice).flatMap { CoreAudioObject(id: $0).text(kAudioDevicePropertyDeviceUID) }
        state.input = system.number(kAudioHardwarePropertyDefaultInputDevice).flatMap { CoreAudioObject(id: $0).text(kAudioDevicePropertyDeviceUID) }
        if let output = state.output.flatMap({ objects[$0] }) {
            sources.formUnion(output.levelAddresses.map { Source(object: output.id, property: $0.mSelector, scope: $0.mScope, element: $0.mElement, isLevel: true) })
        }

        state.seesApps = system.has(kAudioHardwarePropertyProcessObjectList)
        var apps: [String: AudioApp] = [:]
        for process in system.list(kAudioHardwarePropertyProcessObjectList) {
            guard let pid = process.number(kAudioProcessPropertyPID).map(pid_t.init(bitPattern:)), pid != getpid(), let running = Self.app(pid), let id = running.bundleIdentifier else { continue }
            // "IsRunningOutput" and "IsRunningInput" can be read, but macOS never reports that they changed. These three it does.
            sources.formUnion([Source(object: process.id, property: kAudioProcessPropertyIsRunning), Source(object: process.id, property: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput),
                               Source(object: process.id, property: kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput)])
            var app = apps[id] ?? AudioApp(id: id, name: Self.name(running))
            app.background = running.activationPolicy != .regular
            app.processes.append(process.id)
            if process.number(kAudioProcessPropertyIsRunningInput) == 1 { app.recording = true }
            if process.number(kAudioProcessPropertyIsRunningOutput) == 1 {
                app.playing = true
                app.outputs = Set(app.outputs + process.list(kAudioProcessPropertyDevices, kAudioObjectPropertyScopeOutput).map { uids[$0.id] ?? "hidden" }).sorted()
            }
            // The background apps of macOS never matter.
            if !app.background || !id.hasPrefix("com.apple.") { apps[id] = app }
        }
        state.apps = apps.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        listen(to: sources)
        send(state)
    }

    private func readLevel() {
        guard running, let id = last.output, let object = objects[id] else { return }
        var state = last
        state.levels[id] = object.level
        send(state)
    }

    private func send(_ state: AudioState) {
        last = state
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onChange(state) } }
    }

    private func listen(to sources: Set<Source>) {
        for (source, block) in listeners where !sources.contains(source) {
            var address = source.address
            AudioObjectRemovePropertyListenerBlock(source.object, &address, queue, block)
            listeners[source] = nil
        }
        for source in sources where listeners[source] == nil {
            var address = source.address
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                if source.isLevel { self?.readLevel(); return }
                if source.property == kAudioHardwarePropertyServiceRestarted { self?.restarted = true }
                self?.changed()
            }
            if AudioObjectAddPropertyListenerBlock(source.object, &address, queue, block) == noErr { listeners[source] = block }
        }
    }

    // MARK: Apps

    /// Browsers play sound in a helper process. macOS knows which app is responsible for it, but has no public function that tells.
    private static let responsible: (@convention(c) (pid_t) -> pid_t)? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }

    private static func app(_ pid: pid_t) -> NSRunningApplication? {
        let owner = responsible?(pid) ?? pid
        guard owner != getpid(), let app = NSRunningApplication(processIdentifier: owner > 0 ? owner : pid), app.activationPolicy != .prohibited else { return nil }
        return app
    }

    /// Some names start with an invisible character.
    static func name(_ app: NSRunningApplication) -> String {
        (app.localizedName ?? app.bundleIdentifier ?? "").trimmingCharacters(in: .controlCharacters.union(.whitespaces))
    }
}

// MARK: - Core Audio

/// Core Audio describes devices and processes as objects with numbered properties.
struct CoreAudioObject {
    let id: AudioObjectID
    static let system = CoreAudioObject(id: AudioObjectID(kAudioObjectSystemObject))
    /// The devices this app makes for itself start with it.
    static let own = "local.backup2icloud.sound."

    static func device(_ uid: String) -> CoreAudioObject? {
        var address = address(kAudioHardwarePropertyTranslateUIDToDevice), name = uid as CFString, id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &name) { AudioObjectGetPropertyData(system.id, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &id) }
        return status == noErr && id != kAudioObjectUnknown ? CoreAudioObject(id: id) : nil
    }

    static func address(_ property: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ element: UInt32 = kAudioObjectPropertyElementMain) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: property, mScope: scope, mElement: element)
    }

    func has(_ property: AudioObjectPropertySelector) -> Bool {
        var address = Self.address(property)
        return AudioObjectHasProperty(id, &address)
    }

    /// A property of four bytes.
    private func value<T: Numeric & BitwiseCopyable>(_ address: AudioObjectPropertyAddress) -> T? {
        var address = address, value = T.zero, size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }
    func number(_ property: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? { value(Self.address(property, scope)) }

    private func object<T: AnyObject>(_ property: AudioObjectPropertySelector) -> T? {
        var address = Self.address(property), value: Unmanaged<T>?, size = UInt32(MemoryLayout<Unmanaged<T>?>.size)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue()
    }
    func text(_ property: AudioObjectPropertySelector) -> String? { object(property) as CFString? as String? }

    func numbers(_ property: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [UInt32] {
        var address = Self.address(property, scope), size = UInt32(0)
        guard AudioObjectHasProperty(id, &address), AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var numbers = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &numbers) == noErr else { return [] }
        return Array(numbers.prefix(Int(size) / MemoryLayout<UInt32>.size))
    }
    func list(_ property: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [CoreAudioObject] { numbers(property, scope).map(CoreAudioObject.init) }

    private func canSet(_ address: AudioObjectPropertyAddress) -> Bool {
        var address = address, can = DarwinBoolean(false)
        return AudioObjectHasProperty(id, &address) && AudioObjectIsPropertySettable(id, &address, &can) == noErr && can.boolValue
    }
    private func set<T: Numeric & BitwiseCopyable>(_ address: AudioObjectPropertyAddress, _ value: T) {
        var address = address, value = value
        guard canSet(address) else { return }
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }
    func set(_ property: AudioObjectPropertySelector, _ value: UInt32, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) { set(Self.address(property, scope), value) }

    // MARK: Devices

    /// Nil for devices that macOS doesn't let anyone choose, like the ones meeting apps make for themselves.
    var device: AudioDevice? {
        guard number(kAudioDevicePropertyIsHidden) != 1, let uid = text(kAudioDevicePropertyDeviceUID), !uid.hasPrefix(Self.own), let name = text(kAudioObjectPropertyName) else { return nil }
        let output = number(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 1
        let input = number(kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1
        return output || input ? AudioDevice(id: uid, name: name, kind: kind, output: output, input: input) : nil
    }

    private var kind: AudioDevice.Kind {
        switch number(kAudioDevicePropertyTransportType) ?? 0 {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return .display
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: return .phone
        case kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeUnknown: return .virtual
        default: return .other
        }
    }

    /// What a device is made of. One that combines others can't be inside another one, so its parts have to be used.
    var parts: (devices: [[String: Any]], main: String, stacked: Bool)? {
        guard let uid = text(kAudioDevicePropertyDeviceUID) else { return nil }
        guard let made = object(kAudioAggregateDevicePropertyComposition) as CFDictionary? as? [String: Any], let devices = made[kAudioAggregateDeviceSubDeviceListKey] as? [[String: Any]] else {
            return ([[kAudioSubDeviceUIDKey: uid]], uid, false)
        }
        let keys = [kAudioSubDeviceUIDKey, kAudioSubDeviceDriftCompensationKey], parts = devices.map { $0.filter { keys.contains($0.key) } }
        guard let main = made[kAudioAggregateDeviceMainSubDeviceKey] as? String ?? parts.first?[kAudioSubDeviceUIDKey] as? String else { return nil }
        return (parts, main, (made[kAudioAggregateDeviceIsStackedKey] as? NSNumber)?.boolValue ?? false)
    }

    private static let mute = address(kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
    var levelAddresses: [AudioObjectPropertyAddress] { volumes + [Self.mute].filter(canSet) }
    var level: AudioLevel {
        let mute = Self.mute
        let muted: UInt32? = canSet(mute) ? value(mute) : nil
        return AudioLevel(volume: volume.map { Int(($0 * 100).rounded()) }, muted: muted.map { $0 == 1 })
    }

    /// Most devices have one volume for all channels, some have one for the left and one for the right.
    private var volumes: [AudioObjectPropertyAddress] {
        let main = Self.address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput)
        return canSet(main) ? [main] : [1, 2].map { Self.address(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, $0) }.filter(canSet)
    }
    var volume: Float32? {
        get { volumes.compactMap(value).max() }
        nonmutating set { if let newValue { volumes.forEach { set($0, newValue) } } }
    }
}

extension AudioDevice {
    /// "Speakers" is enough for the ones of the Mac.
    var shortName: String { kind == .builtIn ? name.replacingOccurrences(of: #"^(MacBook( Pro| Air| Neo)?|iMac( Pro)?|Mac (mini|Studio|Pro)) "#, with: "", options: .regularExpression) : name }

    var symbol: String {
        let name = name.lowercased()
        if name.contains("airpods") { return name.contains("max") ? "airpodsmax" : name.contains("pro") ? "airpodspro" : "airpods" }
        if name.contains("beats") { return "beats.headphones" }
        if input, !output, kind != .bluetooth { return kind == .phone ? "iphone" : "mic.fill" }
        switch kind {
        case .bluetooth: return "headphones"
        case .builtIn: return name.contains("headphone") ? "headphones" : "laptopcomputer"
        case .display: return "display"
        case .airPlay: return "airplayaudio"
        case .phone: return "iphone"
        case .virtual: return "waveform"
        case .usb, .other: return "hifispeaker.fill"
        }
    }
}
