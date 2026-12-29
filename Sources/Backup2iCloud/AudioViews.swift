import SwiftUI
import SyncEngine
import UniformTypeIdentifiers

/// The icon of an app, also of one that isn't running.
struct AppIcon: View {
    let id: String, size: CGFloat
    @MainActor private static var icons: [String: NSImage] = [:]

    var body: some View { Image(nsImage: image).resizable().frame(width: size, height: size).accessibilityHidden(true) }

    private var image: NSImage {
        if let icon = Self.icons[id] { return icon }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .applicationBundle)
        Self.icons[id] = icon
        return icon
    }
}

private extension AudioApp {
    /// Orange and green, like the signs of macOS.
    var color: Color { recording ? .orange : playing ? .green : .gray }
    var use: String { recording ? playing ? "Playing and listening" : "Uses the microphone" : playing ? "Playing" : "Silent" }
}

private func qualityText(now: Bool) -> String {
    now ? "Everything plays in call quality now, because an app uses the microphone."
        : "Bluetooth has no room for both, so everything plays in call quality while an app uses the microphone."
}

private extension AudioAccess {
    /// What is missing, and the button for it.
    var note: (title: String, detail: String, button: String) {
        switch self {
        case .allowed, .notAsked: return ("Volume and output of apps need your permission", "macOS calls it System Audio Recording. Nothing is recorded or saved.", "Allow…")
        case .denied: return ("Volume and output of apps need your permission", "Turn on NovartMac under System Audio Recording Only.", "Open Settings")
        case .afterReopening: return ("Allowed. One more step", "The changes start when NovartMac is opened again.", "Reopen")
        }
    }
}

private extension AudioRouter {
    func solveAccess() {
        switch access {
        case .allowed, .notAsked: askForAccess()
        case .denied: NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture")!)
        case .afterReopening:
            // The new one waits until this one is gone, so the shortcuts are free again.
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", "while kill -0 $0 2>/dev/null; do sleep 0.1; done; open \"$1\"", "\(getpid())", Bundle.main.bundlePath]
            if (try? process.run()) != nil { NSApp.terminate(nil) }
        }
    }
}

// MARK: - Settings

struct AudioPane: View {
    @EnvironmentObject var audio: AudioRouter

    var body: some View {
        let single = audio.engine.reach(.output) == .app
        Form {
            if audio.needsAccess {
                let note = audio.access.note
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "hand.raised.fill").font(.title3).foregroundStyle(.pink)
                        RowLabel(note.title, note.detail)
                        Spacer()
                        Button(note.button) { audio.solveAccess() }
                    }
                }
            }
            if let headset = audio.state.sharedHeadset {
                Section {
                    QualityWarning(title: "\(headset.name) is both the output and the microphone", detail: qualityText(now: audio.state.inCallQuality)) { audio.use(input: $0.id) }
                }
            }
            Section("This Mac") {
                device("Output", audio.outputs, audio.state.output) { audio.use(output: $0) }
                device("Microphone", audio.inputs, audio.state.input) { audio.use(input: $0) }
            }
            Section {
                ForEach(audio.apps) { app in
                    AudioAppRow(app: app)
                    if audio.opened == app.id { AudioRuleEditor(app: app).padding(.leading, 36) }
                }
                if audio.apps.isEmpty { Text("No open app can use sound now").foregroundStyle(.secondary) }
                AddAppMenu()
            } header: { Text("Apps") } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !audio.state.seesApps { Label("Rules need macOS 14.2 or later, which can tell which app uses sound.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange) }
                    if single {
                        Footnote("Output, volume and mute reach only that app. Its sound passes through NovartMac while it plays, and macOS may show its recording dot for it. Nothing is recorded or saved.")
                        Footnote("macOS has one microphone for all apps. While an app with a microphone in its rule listens, the whole Mac uses that one; five seconds after it stops, everything goes back. Apps with a microphone setting of their own, like Zoom, follow only when “Same as System” is chosen there.")
                    } else {
                        Footnote("macOS has one output and one microphone for all apps. While an app with a rule uses sound, the whole Mac takes its devices and volume; five seconds after it stops, everything goes back. A call comes before music.")
                        Footnote("Apps with sound settings of their own, like Zoom, follow a rule only when “Same as System” is chosen there.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { audio.checkAccess() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in audio.checkAccess() }
    }

    private func device(_ title: String, _ devices: [AudioDevice], _ selected: String?, _ use: @escaping (String) -> Void) -> some View {
        Picker(title, selection: Binding { selected } set: { if let id = $0 { use(id) } }) {
            if devices.isEmpty || selected == nil { Text("None").tag(String?.none) }
            ForEach(devices) { Label($0.name, systemImage: $0.symbol).tag(Optional($0.id)) }
        }
    }
}

private struct QualityWarning: View {
    @EnvironmentObject var audio: AudioRouter
    let title: String, detail: String
    let use: (AudioDevice) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title3).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                if let better = audio.state.betterMicrophone { Button("Use \(better.name)") { use(better) } }
            }
        }
        .accessibilityElement(children: .contain)
        .help("macOS switches Bluetooth headphones from the A2DP to the HFP profile when their microphone is used")
    }
}

private struct AudioAppRow: View {
    @EnvironmentObject var audio: AudioRouter
    let app: AudioApp
    private var open: Bool { audio.opened == app.id }

    var body: some View {
        let rule = audio.rule(app.id)
        HStack(spacing: 10) {
            AppIcon(id: app.id, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                HStack(spacing: 5) {
                    if app.inUse { Circle().fill(app.color).frame(width: 6, height: 6) }
                    Text(status(rule))
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 12)
            if let rule {
                Text(rule.isEmpty ? "Nothing chosen" : audio.summary(rule)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Toggle("Use the rule", isOn: Binding { rule.on } set: { on in audio.change(app) { $0.on = on } }).labelsHidden().toggleStyle(.switch).controlSize(.mini)
            }
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.snappy(duration: 0.25)) { audio.opened = open ? nil : app.id } }
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isButton).accessibilityHint(open ? "Hides its rule" : "Shows its rule")
    }

    private func status(_ rule: AudioRule?) -> String {
        guard rule != nil, let status = audio.status[app.id] else { return app.use }
        switch status {
        case .idle: return app.use
        case .active: return app.use + " · Rule in use"
        case .waiting(let other): return app.use + " · Waits for \(other)"
        case .skipped: return app.use + " · Undone until it stops"
        case .failed: return "macOS doesn’t let it be changed now, so it plays as usual"
        }
    }
}

/// The rule of one app. What the engine can't do is left out.
private struct AudioRuleEditor: View {
    @EnvironmentObject var audio: AudioRouter
    let app: AudioApp

    var body: some View {
        let rule = audio.rule(app.id) ?? AudioRule(id: app.id, name: app.name), engine = audio.engine
        if engine.reach(.output) != .none { device("Output", audio.knownOutputs, rule.output, \.output, none: engine.reach(.output) == .app ? "Same as Mac" : "Don’t change") }
        if engine.reach(.input) != .none { device("Microphone", audio.knownInputs, rule.input, \.input, none: engine.reach(.input) == .app ? "Same as Mac" : "Don’t change") }
        if let headset = audio.sharedHeadset(rule) {
            QualityWarning(title: "\(headset.name) would be both the output and the microphone", detail: qualityText(now: false)) { better in audio.change(app) { $0.input = better.id } }
        }
        switch engine.reach(.volume) {
        case .none: EmptyView()
        // For one app, 100% is as loud as without a rule.
        case .app: volume(rule.volume ?? 100, rule) { $0 == 100 ? nil : $0 }
        case .mac:
            Toggle("Set the Volume", isOn: Binding { rule.volume != nil } set: { on in audio.change(app) { $0.volume = on ? audio.level(rule) : nil } })
            if let value = rule.volume { volume(value, rule) { $0 } }
        }
        if engine.reach(.mute) != .none { Toggle("Mute", isOn: Binding { rule.muted } set: { on in audio.change(app) { $0.muted = on } }) }
        if engine.reach(.volume) == .mac, rule.volume != nil || rule.muted, let device = audio.withoutVolume(rule) {
            Label("\(device.name) has no volume that apps can change, so this has no effect there.", systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
        }
        if audio.rule(app.id) != nil { HStack { Spacer(); Button("Remove Rule", role: .destructive) { withAnimation { audio.remove(app.id) } } } }
    }

    private func volume(_ value: Int, _ rule: AudioRule, _ stored: @escaping (Int) -> Int?) -> some View {
        LabeledContent("Volume") {
            HStack(spacing: 8) {
                Slider(value: Binding { Double(value) } set: { new in audio.change(app) { $0.volume = stored(Int(new.rounded())) } }, in: 0...100) { Text("Volume") } minimumValueLabel: {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .labelsHidden().frame(width: 220)
                Text("\(value)%").monospacedDigit().foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
            }
        }
        .disabled(rule.muted)
    }

    private func device(_ title: String, _ devices: [AudioDevice], _ selected: String?, _ key: WritableKeyPath<AudioRule, String?>, none: String) -> some View {
        Picker(title, selection: Binding { selected } set: { new in audio.change(app) { $0[keyPath: key] = new } }) {
            Text(none).tag(String?.none)
            Divider()
            ForEach(devices) { device in
                Label(audio.isConnected(device.id) ? device.name : device.name + " (not connected)", systemImage: device.symbol).tag(Optional(device.id))
            }
            if let selected, !devices.contains(where: { $0.id == selected }) { Text("Unknown device").tag(Optional(selected)) }
        }
    }
}

/// For apps that haven't used sound yet: the open ones, or any other from the disk.
private struct AddAppMenu: View {
    @EnvironmentObject var audio: AudioRouter

    var body: some View {
        let listed = Set(audio.apps.map(\.id))
        Menu("Add App") {
            let others = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() && !listed.contains($0.bundleIdentifier ?? "") }
            ForEach(others, id: \.processIdentifier) { app in
                Button(CoreAudioHardware.name(app)) { if let id = app.bundleIdentifier { add(AudioApp(id: id, name: CoreAudioHardware.name(app))) } }
            }
            if !others.isEmpty { Divider() }
            Button("Choose…", action: choose)
        }
        .fixedSize()
    }

    private func add(_ app: AudioApp) {
        audio.change(app) { _ in }
        withAnimation { audio.opened = app.id }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        add(AudioApp(id: id, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")))
    }
}

// MARK: - Notch

/// How much the tab shows, which decides its height.
struct AudioShape: Equatable {
    var devices = 1, apps = 0, notes = 0
    static let device: CGFloat = 32, app: CGFloat = 36, gap: CGFloat = 6, note: CGFloat = 44, mostDevices = 5, mostApps = 4

    var list: CGFloat { CGFloat(min(Self.mostDevices, max(1, devices))) * (Self.device + Self.gap) - Self.gap }
    /// Half a row shows that there is more below.
    var rows: CGFloat { (apps > Self.mostApps ? CGFloat(Self.mostApps) + 0.5 : CGFloat(max(1, apps))) * (Self.app + Self.gap) - Self.gap }
    var height: CGFloat { 10 + 44 + CGFloat(notes) * (Self.note + 10) + 10 + 20 + list + 21 + 14 + 8 + rows + 18 }
}

/// The Audio tab of the island: where the sound goes and how loud, for the whole Mac and for each app.
struct AudioTab: View {
    @EnvironmentObject var audio: AudioRouter
    @EnvironmentObject var state: IslandState
    let openSettings: (AudioApp.ID?) -> Void
    /// The rows stay in place while the tab is open, also when an app starts or stops playing.
    @State private var order: [AudioApp.ID] = []

    private var apps: [AudioApp] {
        let open = audio.openApps
        return order.compactMap { id in open.first { $0.id == id } } + open.filter { !order.contains($0.id) }
    }

    var body: some View {
        let output = audio.state.device(audio.state.output), input = audio.state.device(audio.state.input), apps = apps
        VStack(spacing: 10) {
            HStack(spacing: GaugeRow.gap) {
                IslandRow(symbol: output?.symbol ?? "speaker.slash.fill", color: .pink, title: output?.name ?? "No output", detail: "Microphone: " + (input?.name ?? "none")) { EmptyView() }
                    .frame(maxWidth: .infinity)
                HStack(spacing: GaugeRow.gap) {
                    if let level = audio.level { VolumeBar(name: "this Mac", volume: level.volume, muted: level.muted) { audio.set(volume: $0) } mute: { audio.toggleMute() } } else { Spacer(minLength: 0) }
                    Button { openSettings(nil) } label: { Image(systemName: "gearshape.fill") }.accessibilityLabel("Settings")
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: 44)
            if let headset = audio.state.sharedHeadset {
                note("exclamationmark.triangle.fill", .orange, "\(headset.name) is the microphone too", audio.state.inCallQuality ? "Everything plays in call quality now" : "Calls will play in call quality",
                     audio.state.betterMicrophone.map { "Use \($0.name)" }) { if let better = audio.state.betterMicrophone { audio.use(input: better.id) } }
            }
            HStack(alignment: .top, spacing: GaugeRow.gap) {
                devices("Output", audio.outputs, audio.state.output) { audio.use(output: $0) }
                devices("Microphone", audio.inputs, audio.state.input) { audio.use(input: $0) }
            }
            Divider().overlay(.white.opacity(0.12))
            if audio.needsAccess {
                let text = audio.access.note
                note("hand.raised.fill", .pink, text.title, text.detail, text.button) { audio.solveAccess() }
            }
            let column = GaugeRow.column(state.openWidth - 44)
            VStack(spacing: 8) {
                HStack(spacing: GaugeRow.gap) {
                    title("Apps").frame(width: column)
                    title("Volume")
                    title("Plays On").frame(width: column)
                }
                if apps.isEmpty { Text("No open app can use sound now").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).frame(maxWidth: .infinity, maxHeight: .infinity) } else {
                    ScrollView {
                        VStack(spacing: AudioShape.gap) { ForEach(apps) { app in AppSoundRow(app: app, column: column) { openSettings(app.id) } } }
                    }
                    .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .buttonStyle(IslandButton())
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 18)
        .onAppear {
            order = audio.openApps.map(\.id)
            audio.checkAccess()
        }
        .onChange(of: apps.map(\.id)) { _, ids in order += ids.filter { !order.contains($0) } }
    }

    private func title(_ text: String) -> some View { Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).frame(maxWidth: .infinity, alignment: .leading).frame(height: 14) }

    private func note(_ symbol: String, _ color: Color, _ title: String, _ detail: String, _ button: String?, _ action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                Text(detail).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.6))
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            if let button { Button(button, action: action) }
        }
        .padding(.horizontal, 12).frame(height: AudioShape.note)
        .background(color.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func devices(_ name: String, _ list: [AudioDevice], _ selected: String?, _ use: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            title(name)
            ScrollView {
                VStack(spacing: AudioShape.gap) {
                    ForEach(list) { device in
                        let on = device.id == selected
                        Button { use(device.id) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: device.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? .pink : .white.opacity(0.7)).frame(width: 20)
                                Text(device.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if on { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.pink) }
                            }
                            .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .buttonStyle(TileStyle(tint: on ? .pink : nil, radius: 10)).frame(height: AudioShape.device)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                    if list.isEmpty { Text("None").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.5)).frame(height: AudioShape.device) }
                }
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).frame(height: state.audio.list)
        }
        .frame(maxWidth: .infinity)
    }
}

/// One app: who it is, how loud and where. All of it can be changed right here.
private struct AppSoundRow: View {
    @EnvironmentObject var audio: AudioRouter
    let app: AudioApp, column: CGFloat
    let openSettings: () -> Void

    var body: some View {
        let rule = audio.rule(app.id), failed = audio.status[app.id] == .failed
        HStack(spacing: GaugeRow.gap) {
            Button(action: openSettings) {
                HStack(spacing: 8) {
                    AppIcon(id: app.id, size: 26)
                        .overlay(alignment: .bottomTrailing) {
                            if app.inUse { Circle().fill(app.color).frame(width: 6.5, height: 6.5).padding(1.5).background(.black, in: Circle()).offset(x: 2, y: 2) }
                        }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(app.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white)
                        Text(failed ? "Can’t be changed" : rule?.on == false ? "Rule is off" : app.use).font(.system(size: 10)).foregroundStyle(failed ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.55)))
                    }
                    .lineLimit(1).minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).frame(width: column)
            .help(failed ? "macOS doesn’t let the sound of \(app.name) be changed now, so it plays as usual" : app.name).accessibilityHint("Opens its rule in the settings")
            VolumeBar(name: app.name, volume: rule?.volume ?? 100, muted: rule?.muted ?? false) { new in
                audio.adjust(app) {
                    $0.volume = new == 100 ? nil : new
                    $0.muted = false
                }
            } mute: { audio.adjust(app) { $0.muted.toggle() } }
            output(rule).frame(width: column, height: VolumeBar.height)
        }
        .frame(height: AudioShape.app)
        // The rule waits as it is; the first change turns it on again.
        .opacity(rule?.on == false ? 0.5 : 1)
    }

    private func output(_ rule: AudioRule?) -> some View {
        let chosen = rule?.output, connected = chosen.map(audio.isConnected) ?? true
        // Some apps have an output of their own in their settings.
        let own = chosen == nil && app.playing ? app.outputs.first { $0 != audio.state.output }.flatMap(audio.state.device) : nil
        return Menu {
            Picker("Output", selection: Binding { chosen } set: { new in audio.adjust(app) { $0.output = new } }) {
                Text("Same as Mac").tag(String?.none)
                Divider()
                ForEach(audio.knownOutputs) { device in
                    Label(audio.isConnected(device.id) ? device.name : device.name + " (not connected)", systemImage: device.symbol).tag(Optional(device.id))
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(chosen.map { audio.device($0)?.shortName ?? "Unknown device" } ?? own?.shortName ?? "Same as Mac")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(connected ? chosen == nil ? 0.75 : 1 : 0.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 11).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(TileStyle(tint: chosen == nil ? nil : .pink, radius: VolumeBar.height / 2))
        .help(connected ? "Where \(app.name) plays" : "Not connected, so \(app.name) plays like the Mac")
        .accessibilityLabel("Output of \(app.name)")
    }
}

/// A volume like in Control Center: press or drag anywhere on it, and press the speaker to mute. Its color goes from red when quiet to green when full.
struct VolumeBar: View {
    let name: String, volume: Int, muted: Bool
    let set: (Int) -> Void, mute: () -> Void
    static let height: CGFloat = 28

    /// What the pointer chose. The real value follows a moment later.
    @State private var chosen: Int?
    @State private var dragging = false
    @State private var hovering = false

    var body: some View {
        let value = chosen ?? volume, silent = muted && chosen == nil
        GeometryReader { space in
            let length = space.size.width - Self.height
            let fill = Capsule().frame(width: Self.height + length * CGFloat(value) / 100).frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(hovering || dragging ? 0.15 : 0.1))
                content(value, silent).foregroundStyle(.white.opacity(silent ? 0.55 : 0.95))
                if silent { fill.foregroundStyle(.white.opacity(0.1)) } else {
                    // White can't be read on yellow and green, so what stands on the color is dark.
                    fill.foregroundStyle(Self.color(value))
                    content(value, silent).foregroundStyle(.black.opacity(0.8)).mask(fill)
                }
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                // A press on the speaker is for the mute, until it moves.
                guard dragging || drag.startLocation.x > Self.height || abs(drag.translation.width) > 3 else { return }
                dragging = true
                let new = Int((min(1, max(0, (drag.location.x - Self.height / 2) / length)) * 100).rounded())
                guard new != chosen else { return }
                chosen = new
                set(new)
            }.onEnded { _ in
                if !dragging { mute() }
                dragging = false
                let last = chosen
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !dragging, chosen == last { chosen = nil } }
            })
        }
        .frame(height: Self.height).onHover { hovering = $0 }
        .accessibilityElement().accessibilityLabel("Volume of \(name)").accessibilityValue(silent ? "Muted" : "\(value)%")
        .accessibilityAdjustableAction { set(min(100, max(0, volume + ($0 == .increment ? 5 : -5)))) }
        .accessibilityAction(named: muted ? "Unmute" : "Mute", mute)
    }

    private func content(_ value: Int, _ silent: Bool) -> some View {
        HStack(spacing: 0) {
            Image(systemName: silent ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(value) / 100).frame(width: Self.height + 6)
            Spacer(minLength: 0)
            Text(silent ? "Muted" : "\(value)%").monospacedDigit().padding(.trailing, 11)
        }
        .font(.system(size: 11, weight: .semibold)).frame(maxHeight: .infinity)
    }

    /// From the red to the green of macOS, through orange and yellow.
    private static func color(_ value: Int) -> Color {
        let part = Double(value) / 100
        return Color(hue: 0.01 + 0.35 * pow(part, 1.3), saturation: 0.77, brightness: 1 - 0.16 * part)
    }
}
