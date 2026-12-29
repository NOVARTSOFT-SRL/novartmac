import AppKit
import SwiftUI
import SyncEngine

/// Docker projects and Homebrew services, switched with the official `docker` and `brew` tools. Reads only while something shows it.
@MainActor
final class DevMonitor: ObservableObject {
    /// The home page shows only containers, so there Homebrew, which is slower, isn’t asked.
    enum Place { case home, island, window }
    enum Engine { case missing, off, starting, stopping, running }

    @Published private(set) var engine = Engine.off
    @Published private(set) var groups: [DevGroup] = []
    /// Groups being switched now, with the state they are going to.
    @Published private(set) var switching: [String: Bool] = [:]
    /// What the whole panel is doing, for example "Stopping…".
    @Published private(set) var working: String?
    @Published var error: String?
    @Published private(set) var stopped = StoppedServices()
    /// Shows only what matches. Also typed straight from the keyboard in the island.
    @Published var filter = ""
    /// Projects the user opened or closed; the others are open while they run.
    @Published private var opened: [String: Bool] = [:]
    @Published private(set) var refreshing = false
    var open: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @Published private(set) var loaded = false
    var quitDocker = true
    /// From the settings: what the home page leaves out.
    @Published var homeHidden: Set<String> = []

    enum Trouble { case stopped, restarting, unhealthy }
    /// A container has a problem; the text says why.
    var onTrouble: (DevService, Trouble, String) -> Void = { _, _, _ in }
    /// Many at once are one message.
    var onManyStopped: ([DevService]) -> Void = { _ in }
    /// Container id.
    var onSolved: (String) -> Void = { _ in }
    private var watching = false, watchTimer: Timer?, stream: LineStream?, watch = ContainerWatch()
    private var crashed: [String] = [], unhealthy: Set<String> = [], settling = false
    private var containers: [DevService] = [], brews: [DevService] = []
    private var places: Set<Place> = []
    private var timer: Timer?
    private var reading = false, brewDate = Date.distantPast
    private let docker: String?, brew: String?
    let hasDesktop: Bool
    private let path = Paths.state + "/services.json"
    private struct Saved: Codable { var containers: [DevService] = []; var stopped = StoppedServices(); var opened: [String: Bool] = [:] }

    init() {
        let files = FileManager.default
        func first(_ list: [String]) -> String? { list.first { files.isExecutableFile(atPath: $0) } }
        if let tools = Paths.env["B2I_TOOLS"] {
            docker = first([tools + "/docker"])
            brew = first([tools + "/brew"])
            hasDesktop = docker != nil
        } else {
            let app = "/Applications/Docker.app"
            docker = first(["/usr/local/bin/docker", "/opt/homebrew/bin/docker", Paths.home + "/.docker/bin/docker", Paths.home + "/.orbstack/bin/docker", app + "/Contents/Resources/bin/docker"])
            brew = first(["/opt/homebrew/bin/brew", "/usr/local/bin/brew"])
            hasDesktop = docker != nil && files.fileExists(atPath: app)
        }
        // The last known projects stay visible while Docker is off, so one click can start Docker and the project.
        if let saved = files.contents(atPath: path).flatMap({ try? JSONDecoder().decode(Saved.self, from: $0) }) {
            containers = saved.containers
            stopped = saved.stopped
            opened = saved.opened
        }
        if docker == nil { engine = .missing }
        regroup()
    }

    // MARK: Reading

    func set(_ place: Place, visible: Bool) {
        let new = visible && !places.contains(place)
        if visible { places.insert(place) } else { places.remove(place) }
        if places.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            timer = t
            poll()
        } else if new { poll() }
    }

    private func poll() {
        guard !reading else { return }
        reading = true
        Task {
            await readDocker()
            if places != [.home], Date().timeIntervalSince(brewDate) > 30 { await readBrew() }
            reading = false
        }
    }

    func refresh() {
        guard !refreshing else { return }
        refreshing = true
        error = nil
        Task {
            await reload()
            // Long enough to see that something happened.
            try? await Task.sleep(for: .milliseconds(300))
            refreshing = false
        }
    }

    private func readDocker() async {
        guard docker != nil else { return }
        let list = await docker(DevServices.listCommand, timeout: 15)
        guard list.ok else {
            if engine != .starting, engine != .stopping { set(engine: isOpening ? .starting : .off) }
            return regroup()
        }
        var temporary: Set<String> = []
        let ids = DevServices.containers(list.text, temporary: []).filter(\.running).map(\.id)
        if !ids.isEmpty {
            // One of them may be gone by now; the others are still listed.
            temporary = Set(await docker(DevServices.temporaryCommand(ids), timeout: 15).text.split(whereSeparator: \.isWhitespace).map(String.init))
        }
        let new = DevServices.containers(list.text, temporary: temporary)
        if engine != .stopping { set(engine: .running) }
        if new != containers {
            containers = new
            save()
        }
        regroup()
    }

    /// Opened a moment ago by the user, so it isn't simply off.
    private var isOpening: Bool {
        guard Paths.env["B2I_TOOLS"] == nil else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.docker.docker").contains { Date().timeIntervalSince($0.launchDate ?? .distantPast) < 120 }
    }

    private func readBrew() async {
        guard let brew else { return }
        brewDate = Date()
        let result = await Task.detached { Tool.run(brew, ["services", "list", "--json"], timeout: 40) }.value
        guard result.ok else { return }
        brews = DevServices.homebrew(result.data)
        regroup()
    }

    private func set(engine new: Engine) { if engine != new { engine = new } }

    private func regroup() {
        var list = containers
        if engine != .running, engine != .stopping {
            for i in list.indices { list[i].running = false; list[i].state = ""; list[i].status = "Off"; list[i].detail = list[i].image }
            list.removeAll(where: \.temporary)
        }
        let new = DevServices.groups(list + brews)
        if new != groups { groups = new }
        if !loaded, engine != .off || brewDate != .distantPast { loaded = true }
    }

    private func save() {
        try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
        try? JSONEncoder().encode(Saved(containers: containers, stopped: stopped, opened: opened)).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    private func docker(_ arguments: [String], timeout: Double = 180) async -> Tool.Result {
        guard let docker else { return Tool.Result(ok: false, data: Data(), error: "Docker isn’t installed") }
        return await Task.detached { Tool.run(docker, arguments, timeout: timeout) }.value
    }
    private func brew(_ verb: String, _ name: String) async -> Tool.Result {
        guard let brew else { return Tool.Result(ok: false, data: Data(), error: "Homebrew isn’t installed") }
        return await Task.detached { Tool.run(brew, ["services", verb, name], timeout: 60) }.value
    }

    /// Keeps the useful last line of a failed command.
    @discardableResult private func check(_ result: Tool.Result) -> Bool {
        if !result.ok { error = result.error.split(separator: "\n").last.map(String.init) ?? "The command didn’t finish" }
        return result.ok
    }

    // MARK: Watching

    /// Notices containers that crash or become unhealthy while nothing is open.
    func configureWatch(_ on: Bool) {
        guard on != watching, docker != nil else { return }
        watching = on
        watchTimer?.invalidate()
        watchTimer = nil
        stopListening()
        guard on else { return }
        let t = Timer(timeInterval: 120, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
        // Not in the first busy seconds after login.
        DispatchQueue.main.asyncAfter(deadline: .now() + (Paths.env["B2I_TOOLS"] == nil ? 5 : 1)) { [weak self] in self?.look() }
    }

    func stopListening() {
        stream?.stop()
        stream = nil
        crashed = []
        unhealthy = []
    }

    /// Listens only while a container runs, so Docker can rest when nothing does.
    private func look() {
        let desktop = !hasDesktop || Paths.env["B2I_TOOLS"] != nil || !NSRunningApplication.runningApplications(withBundleIdentifier: "com.docker.docker").isEmpty
        guard watching, stream == nil, desktop, let tool = docker else { return }
        let line: @MainActor (String) -> Void = { [weak self] in self?.heard($0) }, end: @MainActor () -> Void = { [weak self] in self?.stopListening() }
        Task {
            let list = await docker(["ps", "--quiet"], timeout: 15)
            guard watching, stream == nil, list.ok, !list.text.allSatisfy(\.isWhitespace) else { return }
            watch = ContainerWatch()
            stream = LineStream(tool, ContainerWatch.command, line: line, end: end)
        }
    }

    private func heard(_ line: String) {
        guard let event = ContainerWatch.parse(line), let news = watch.handle(event, now: Date()) else { return }
        switch news {
        case .crashed(let id):
            if !crashed.contains(id) { crashed.append(id) }
            settle()
        case .ended: settle()
        case .unhealthy(let id):
            unhealthy.insert(id)
            Task {
                await readDocker()
                if unhealthy.contains(id), let service = containers.first(where: { $0.id == id }), service.running { onTrouble(service, .unhealthy, "its health check fails") }
            }
        case .healthy(let id), .removed(let id):
            unhealthy.remove(id)
            onSolved(id)
        case .started(let id):
            unhealthy.remove(id)
            // After a crash it has to stay up for a while before the problem counts as solved.
            let start = Date()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, !self.unhealthy.contains(id), self.watch.crashCount(id, since: start, now: Date()) == 0 else { return }
                self.onSolved(id)
            }
        }
    }

    /// Containers often end together, and a restart policy starts them again at once. So look a moment later.
    private func settle() {
        guard !settling else { return }
        settling = true
        Task {
            try? await Task.sleep(for: .seconds(3))
            settling = false
            let ids = crashed
            crashed = []
            await readDocker()
            // When Docker itself quits there is nothing to tell.
            guard watching, engine == .running else { return }
            let found = ids.compactMap { id in containers.first { $0.id == id } }.filter { !$0.temporary }
            let down = found.filter { !$0.running }
            if down.count > 2 { onManyStopped(down) } else { down.forEach { onTrouble($0, .stopped, watch.reason($0.id)) } }
            for service in found where service.running && watch.crashCount(service.id, now: Date()) >= 3 { onTrouble(service, .restarting, watch.reason(service.id)) }
            if !containers.contains(where: \.running) { stopListening() }
        }
    }

    // MARK: State

    /// For the home page.
    var runningContainers: [DevService] { DevServices.running(groups, hidden: homeHidden) }
    var containersRunning: Int { DevServices.running(groups).count }
    var hiddenRunning: Int { containersRunning - runningContainers.count }
    var runningCount: Int { groups.filter(\.running).count }
    private var running: [DevService] { groups.flatMap(\.services).filter(\.running) }
    private var plan: StoppedServices {
        // Quitting Docker would delete temporary containers, so it stays open for them.
        StoppedServices(running, docker: quitDocker && hasDesktop && engine == .running && !running.contains(where: \.temporary))
    }
    var canStop: Bool { !plan.isEmpty }
    var canStartAgain: Bool { !canStop && !stopped.isEmpty }
    var idle: Bool { working == nil && switching.isEmpty && engine != .starting && engine != .stopping }
    func isOn(_ group: DevGroup) -> Bool { switching[group.id] ?? group.running }
    func isOn(_ service: DevService) -> Bool { switching[service.id] ?? service.running }
    var engineOn: Bool { engine == .running || engine == .starting }

    var summary: String {
        if let working { return working }
        if !loaded { return "Checking…" }
        let count = runningCount
        if count > 0 { return "\(count) running" }
        return engine == .running ? "Nothing runs, but Docker is open" : "Everything is off"
    }
    // MARK: Rows

    enum Row: Identifiable {
        case docker, project(DevGroup), container(DevService), homebrew(DevGroup)
        var id: String {
            switch self {
            case .docker: return "docker"
            case .project(let g), .homebrew(let g): return g.id
            case .container(let s): return "row/" + s.id
            }
        }
    }
    private var search: String { filter.trimmingCharacters(in: .whitespaces) }
    /// A search opens every project it finds something in.
    func isOpen(_ group: DevGroup) -> Bool { search.isEmpty ? opened[group.id] ?? group.running : true }
    func setOpen(_ group: DevGroup, _ open: Bool) {
        guard search.isEmpty else { return }
        opened[group.id] = open
        save()
    }
    func found(_ group: DevGroup) -> [DevService] { search.isEmpty ? group.services : group.services.filter { $0.matches(search) } }
    var foundGroups: [DevGroup] { groups.filter { !found($0).isEmpty } }

    var rows: [Row] {
        (hasDesktop && search.isEmpty ? [.docker] : []) + foundGroups.flatMap { group -> [Row] in
            if group.kind == .homebrew { return [.homebrew(group)] }
            guard group.project != nil else { return [.container(group.services[0])] }
            return [.project(group)] + (isOpen(group) ? found(group).map { .container($0) } : [])
        }
    }

    // MARK: Containers

    func restart(_ service: DevService, done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        run(service.id, true) { me in
            let good = me.check(await me.docker(["restart", service.id]))
            done(good)
            return good
        }
    }

    /// Follows the log in Terminal. A small script file does it without asking for permission to control Terminal.
    func openLogs(_ service: DevService) {
        guard let docker, service.id.allSatisfy({ $0.isLetter || $0.isNumber }) else { return }
        let folder = NSTemporaryDirectory() + "NovartMac"
        let name = service.fullName.filter { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        let file = "\(folder)/\(name) logs.command"
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try "#!/bin/sh\nrm -f \"$0\"\nclear\nexec '\(docker)' logs --follow --tail 200 \(service.id)\n".write(toFile: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file)
            open(URL(fileURLWithPath: file))
        } catch { self.error = "The log couldn’t be opened" }
    }

    func open(_ link: DevService.Web) { open(link.url) }
    /// Return in the search field opens the first address found.
    func openFirst() {
        guard !search.isEmpty, let link = foundGroups.flatMap(found).first(where: { $0.running && !$0.links.isEmpty })?.links.first else { return }
        open(link)
    }

    // MARK: Switches

    func toggle(_ group: DevGroup) {
        let on = !group.running
        run(group.id, on) { me in
            if group.kind == .homebrew { return me.check(await me.brew(on ? "start" : "stop", group.services[0].id)) }
            if on { guard await me.openDocker() else { return false } }
            if let project = group.project { return me.check(await me.docker(on ? DevServices.composeStart(project) : DevServices.composeStop(project))) }
            return me.check(await me.docker([on ? "start" : "stop", group.services[0].id]))
        }
    }

    /// One container inside a project.
    func toggle(_ service: DevService) {
        let on = !service.running
        run(service.id, on) { me in
            if on { guard await me.openDocker() else { return false } }
            if on, let project = service.project, let name = service.service { return me.check(await me.docker(DevServices.composeStart(project, [name]))) }
            return me.check(await me.docker([on ? "start" : "stop", service.id]))
        }
    }

    private func run(_ id: String, _ on: Bool, _ work: @escaping @MainActor (DevMonitor) async -> Bool) {
        guard switching[id] == nil, working == nil else { return }
        error = nil
        switching[id] = on
        Task {
            _ = await work(self)
            await reload()
            switching[id] = nil
        }
    }

    private func reload() async {
        await readDocker()
        await readBrew()
    }

    func toggleDocker() {
        guard idle else { return }
        error = nil
        Task {
            if engine == .running {
                if running.contains(where: \.temporary) {
                    error = "A temporary container is running. Docker would delete it"
                    return
                }
                await closeDocker()
            } else { _ = await openDocker() }
            await reload()
        }
    }

    /// For the list of what uses the memory. Returns why it stays open.
    func quitDesktop() async -> String? {
        guard idle else { return "Docker is busy. Try again in a moment" }
        error = nil
        await readDocker()
        if running.contains(where: \.temporary) { return "A temporary container is running. Docker would delete it" }
        await closeDocker()
        let problem = error
        await reload()
        return problem
    }

    /// Waits until Docker answers.
    private func openDocker() async -> Bool {
        if await docker(["ps", "--quiet"], timeout: 15).ok { set(engine: .running); return true }
        guard hasDesktop else { error = "Docker isn’t running"; return false }
        set(engine: .starting)
        let result = await docker(["desktop", "start"], timeout: 180)
        for _ in 0..<30 {
            if await docker(["ps", "--quiet"], timeout: 15).ok { set(engine: .running); return true }
            guard result.ok else { break }
            try? await Task.sleep(for: .seconds(2))
        }
        set(engine: .off)
        if result.ok { error = "Docker didn’t start in time" } else { check(result) }
        return false
    }

    private func closeDocker() async {
        set(engine: .stopping)
        let done = check(await docker(["desktop", "stop"], timeout: 120))
        set(engine: done ? .off : .running)
    }

    /// Turns off everything that can be started again.
    func stopAll() {
        let plan = plan
        guard idle, !plan.isEmpty else { return }
        error = nil
        working = "Stopping…"
        stopped = plan
        save()
        let targets = groups.filter { g in g.services.contains { $0.running && !$0.temporary } }
        Task {
            var good = true
            for group in targets where group.project != nil { good = check(await docker(DevServices.composeStop(group.project!))) && good }
            let single = targets.filter { $0.kind == .container && $0.project == nil }.map(\.services[0].id)
            if !single.isEmpty { good = check(await docker(["stop"] + single)) && good }
            for name in plan.homebrew { good = check(await brew("stop", name)) && good }
            if plan.docker, good { await closeDocker() }
            await reload()
            working = nil
        }
    }

    /// Starts exactly what "Stop Dev Services" turned off.
    func startAgain() {
        guard idle, !stopped.isEmpty else { return }
        error = nil
        working = "Starting…"
        Task {
            defer { working = nil }
            var plan = stopped
            if plan.docker || !plan.containers.isEmpty {
                guard await openDocker() else { return }
                await readDocker()
                // Something may have been removed or recreated in the meantime.
                plan.containers.removeAll { c in !containers.contains { $0.id == c.id || (c.project != nil && c.service != nil && $0.project == c.project && $0.service == c.service) } }
            }
            for command in plan.startCommands { check(await docker(command)) }
            for name in plan.homebrew { check(await brew("start", name)) }
            stopped = StoppedServices()
            save()
            await reload()
        }
    }
}

// MARK: - Views

private extension DevService {
    var color: Color {
        if !running { return .gray.opacity(0.6) }
        if unhealthy { return .red }
        return state == "restarting" ? .orange : state == "paused" ? .yellow : .green
    }
    var stateText: String { !running ? "Off" : unhealthy ? "Not healthy" : state.capitalized }
}

/// A container, the same in the island and in the settings: state, name, addresses, ports and actions.
struct ContainerRow: View {
    @EnvironmentObject var dev: DevMonitor
    let service: DevService

    var body: some View {
        let busy = dev.switching[service.id] != nil
        HStack(spacing: 9) {
            Circle().fill(service.color).frame(width: 8, height: 8).frame(width: 14).accessibilityLabel(service.stateText)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(service.name).font(.system(size: 12.5, weight: .medium)).layoutPriority(1)
                    Text(service.image).font(.system(size: 11)).foregroundStyle(.secondary).truncationMode(.middle)
                }
                .help(service.fullName)
                HStack(spacing: 8) {
                    if service.running, service.detail != service.image { Text(service.detail).foregroundStyle(service.color) }
                    ForEach(service.links.prefix(2), id: \.self) { link in
                        if service.running {
                            Button { dev.open(link) } label: { Text(link.title).foregroundStyle(Color(nsColor: .linkColor)).contentShape(Rectangle()) }
                                .buttonStyle(.plain).help("Open \(link.url.absoluteString)")
                        } else { Text(link.title).foregroundStyle(.tertiary) }
                    }
                    if service.links.count > 2 { Text("+\(service.links.count - 2)").foregroundStyle(.secondary).help(service.links.map(\.title).joined(separator: "\n")) }
                    if !service.running { Text(service.status) }
                    else if !service.ports.isEmpty { Text(service.ports.prefix(3).map(\.text).joined(separator: "  ")).monospacedDigit().help(service.ports.map(\.text).joined(separator: "\n")) }
                    else if service.links.isEmpty, service.detail == service.image { Text(service.status) }
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini).frame(width: 24) }
                if service.temporary { Text("Temporary").font(.system(size: 11)).foregroundStyle(.secondary).help("Docker deletes it when it stops") } else {
                    if service.running { action("arrow.clockwise", "Restart") { dev.restart(service) } }
                    action(service.running ? "stop.fill" : "play.fill", service.running ? "Stop" : "Start") { dev.toggle(service) }
                }
                if dev.engine == .running { action("text.alignleft", "Open Logs in Terminal") { dev.openLogs(service) } }
            }
            .disabled(busy || dev.working != nil)
        }
    }

    private func action(_ symbol: String, _ title: String, _ work: @escaping () -> Void) -> some View {
        Button(action: work) { Image(systemName: symbol) }.buttonStyle(RoundButton()).help(title).accessibilityLabel("\(title), \(service.name)")
    }
}

private struct RoundButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10, weight: .semibold)).foregroundStyle(.primary.opacity(enabled ? 0.85 : 0.35))
            .frame(width: 24, height: 24).background(.primary.opacity(configuration.isPressed ? 0.24 : 0.1), in: Circle()).contentShape(Circle())
    }
}

/// A switch that keeps its color in a window without focus.
private struct IslandSwitch: View {
    let on: Bool, busy: Bool, label: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 7) {
            if busy { ProgressView().controlSize(.mini) }
            Capsule().fill(on ? Color.green : .white.opacity(0.22)).frame(width: 32, height: 19)
                .overlay(alignment: on ? .trailing : .leading) { Circle().fill(.white).padding(2) }
                .opacity(busy ? 0.6 : 1)
                .animation(IslandMotion.reduced ? nil : .snappy(duration: 0.2), value: on)
        }
        .contentShape(Rectangle())
        .onTapGesture { if !busy { action() } }
        .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(on ? "On" : "Off").accessibilityAddTraits([.isButton, .isToggle])
        .accessibilityAction { if !busy { action() } }
    }
}

/// The home page: what runs in Docker now, as tiles that open their page.
struct ContainerStrip: View {
    @EnvironmentObject var dev: DevMonitor
    let showAll: () -> Void

    var body: some View {
        let list = dev.runningContainers
        // The project is worth a line only when there is more than one.
        let mixed = Set(list.map(\.project)).count > 1
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("Docker · \(list.count) running" + (dev.hiddenRunning > 0 ? ", \(dev.hiddenRunning) hidden" : ""))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
            }
            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).frame(height: 14)
            .contentShape(Rectangle()).onTapGesture(perform: showAll).accessibilityAddTraits(.isButton)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: IslandState.containerGap), count: IslandState.containerColumns), spacing: IslandState.containerGap) {
                    ForEach(list) { service in
                        ContainerTile(service: service, project: mixed ? service.project : nil) { service.links.first.map(dev.open) ?? showAll() }
                            .frame(height: IslandState.containerTile)
                    }
                }
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
        }
    }
}

private struct ContainerTile: View {
    let service: DevService
    let project: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let problem = service.unhealthy || service.state != "running", opens = !service.links.isEmpty
        Button(action: action) {
            HStack(spacing: 9) {
                IconTile(symbol: service.role.symbol, color: service.role.color, size: 26)
                    .overlay(alignment: .bottomTrailing) {
                        Circle().fill(service.color).frame(width: 6.5, height: 6.5).padding(1.5).background(.black, in: Circle()).offset(x: 3, y: 3)
                    }
                VStack(alignment: .leading, spacing: 0) {
                    Text(service.name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white).minimumScaleFactor(0.75)
                    if problem { Text(service.stateText).foregroundStyle(service.color) }
                    else if let project { Text(project).foregroundStyle(.white.opacity(0.5)) }
                }
                .font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.8)
                // The arrow sits above a single name, but beside the first of two lines.
                .padding(.trailing, opens && (problem || project != nil) ? 7 : 0)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
                if opens { Image(systemName: "arrow.up.right").font(.system(size: 7, weight: .bold)).foregroundStyle(.white.opacity(hovering ? 0.9 : 0.3)).padding(7) }
            }
        }
        .buttonStyle(TileStyle(tint: problem ? service.color : nil, radius: 12))
        .onHover { hovering = $0 }
        .help(opens ? "Open " + service.links.map(\.title).joined(separator: "\nAlso: ") : ([service.fullName] + service.ports.map(\.text) + [service.status]).joined(separator: "\n"))
        .accessibilityLabel("\(service.name), \(service.stateText)").accessibilityHint(opens ? "Opens \(service.links[0].title)" : "Opens Dev Services")
    }
}

private extension DevService.Role {
    var symbol: String {
        switch self {
        case .data: return "tablecells.fill"
        case .database: return "cylinder.split.1x2.fill"
        case .cache: return "memorychip.fill"
        case .proxy: return "arrow.triangle.branch"
        case .mail: return "envelope.fill"
        case .logs: return "text.alignleft"
        case .docker, .other: return "shippingbox.fill"
        case .documents: return "doc.richtext.fill"
        case .dashboard: return "square.grid.2x2.fill"
        case .tools: return "wrench.and.screwdriver.fill"
        case .search: return "magnifyingglass"
        case .queue: return "tray.full.fill"
        case .storage: return "externaldrive.fill"
        case .metrics: return "chart.xyaxis.line"
        case .ai: return "sparkles"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .website: return "globe"
        }
    }
    var color: Color {
        switch self {
        case .database, .search: return .blue
        case .data, .queue: return .indigo
        case .cache, .documents: return .pink
        case .proxy, .storage: return .teal
        case .mail, .code: return .orange
        case .logs, .ai: return .purple
        case .dashboard, .metrics: return .mint
        case .tools: return .yellow
        case .docker, .website: return .cyan
        case .other: return .gray
        }
    }
}

/// The Dev Services tab of the island.
struct DevTab: View {
    @EnvironmentObject var dev: DevMonitor
    @EnvironmentObject var model: Model
    @EnvironmentObject var state: IslandState

    var body: some View {
        VStack(spacing: 8) {
            IslandRow(symbol: "shippingbox.fill", color: dev.runningCount > 0 ? .cyan : .gray, title: "Dev Services", detail: dev.error ?? dev.summary) {
                if dev.canStartAgain { Button("Start Again") { dev.startAgain() }.disabled(!dev.idle) }
                else if dev.canStop { Button("Stop Dev Services") { dev.stopAll() }.disabled(!dev.idle) }
                Button { model.pane = .services; model.openMain() } label: { Image(systemName: "gearshape.fill") }.accessibilityLabel("Settings")
            }
            .frame(height: 48)
            HStack(spacing: 8) {
                search
                Button { dev.refresh() } label: { RefreshIcon(spinning: dev.refreshing) }.help("Refresh").accessibilityLabel("Refresh")
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(dev.rows) { row in
                        Group {
                            switch row {
                            case .docker:
                                line("Docker Desktop", dev.engine.detail, symbol: "externaldrive.fill") {
                                    IslandSwitch(on: dev.engineOn, busy: dev.engine == .starting || dev.engine == .stopping, label: "Docker Desktop") { dev.toggleDocker() }
                                }
                            case .project(let group): project(group)
                            case .container(let service): ContainerRow(service: service).padding(.leading, service.project == nil ? 5 : 19)
                            case .homebrew(let group):
                                line(group.name, group.detail, symbol: "mug.fill") {
                                    IslandSwitch(on: dev.isOn(group), busy: dev.switching[group.id] != nil, label: group.name) { dev.toggle(group) }
                                }
                            }
                        }
                        .frame(height: IslandState.serviceRow)
                    }
                    if dev.rows.isEmpty {
                        Text(!dev.filter.isEmpty ? "Nothing found" : dev.loaded || dev.engine == .missing ? "No Docker or Homebrew services on this Mac" : "Checking…")
                            .font(.system(size: 12)).foregroundStyle(.secondary).frame(height: IslandState.serviceRow)
                    }
                }
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.top)
        }
        .buttonStyle(IslandButton())
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
    }

    /// The island never takes the keyboard from the app in front, so what is typed arrives through its own key window.
    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            if dev.filter.isEmpty {
                if state.keyboard { Caret() }
                Text(state.keyboard ? "Type to search" : "Search name, project, address or port").foregroundStyle(.tertiary)
            } else {
                HStack(spacing: 1) { Text(dev.filter).foregroundStyle(.primary); if state.keyboard { Caret() } }
            }
            Spacer(minLength: 0)
            if !dev.filter.isEmpty {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).contentShape(Rectangle()).onTapGesture { dev.filter = "" }
                    .accessibilityLabel("Clear").accessibilityAddTraits(.isButton)
            }
        }
        .lineLimit(1).font(.system(size: 12)).padding(.horizontal, 10).frame(height: 28)
        .background(.white.opacity(0.1), in: Capsule())
        .contentShape(Capsule()).onTapGesture { state.type() }
        .accessibilityElement(children: .contain).accessibilityLabel("Search")
    }

    private func project(_ group: DevGroup) -> some View {
        let open = dev.isOpen(group)
        return HStack(spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary).rotationEffect(.degrees(open ? 90 : 0)).frame(width: 14)
                Text(group.name).font(.system(size: 13, weight: .semibold))
                Text(group.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer(minLength: 6)
            }
            .lineLimit(1).frame(maxHeight: .infinity).contentShape(Rectangle())
            .onTapGesture { withAnimation(IslandMotion.reduced ? nil : IslandMotion.tab) { dev.setOpen(group, !open) } }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityValue(open ? "Expanded" : "Collapsed")
            IslandSwitch(on: dev.isOn(group), busy: dev.switching[group.id] != nil, label: group.name) { dev.toggle(group) }
        }
    }

    private func line<S: View>(_ title: String, _ detail: String, symbol: String, @ViewBuilder control: () -> S) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 14)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            control()
        }
        .lineLimit(1)
    }
}

private struct RefreshIcon: View {
    let spinning: Bool
    var body: some View {
        Image(systemName: "arrow.clockwise").rotationEffect(.degrees(spinning ? 360 : 0))
            .animation(spinning && !IslandMotion.reduced ? .linear(duration: 0.8).repeatForever(autoreverses: false) : nil, value: spinning)
    }
}

private struct Caret: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.55)) { time in
            Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 14).opacity(Int(time.date.timeIntervalSinceReferenceDate / 0.55) % 2 == 0 ? 1 : 0)
        }
    }
}

private extension DevMonitor.Engine {
    var detail: String {
        switch self {
        case .missing: return "Not installed"
        case .off: return "Off"
        case .starting: return "Starting, this can take a minute…"
        case .stopping: return "Quitting…"
        case .running: return "Running"
        }
    }
}

/// Chooses the containers for the home page of the island. New ones are shown until they are turned off here.
private struct HomeContainers: View {
    @EnvironmentObject var dev: DevMonitor
    @EnvironmentObject var appearance: Appearance
    @State private var open = false

    var body: some View {
        let groups = dev.groups.filter { $0.kind == .container }
        Section {
            DisclosureGroup(isExpanded: $open) {
                if groups.isEmpty { Text("Your containers appear here after Docker has run once.").foregroundStyle(.secondary) }
                ForEach(groups) { group in
                    if group.project != nil {
                        DisclosureGroup {
                            ForEach(group.services) { service in
                                Toggle(isOn: shown(service.homeKey, within: group.homeKey)) {
                                    HStack(spacing: 6) {
                                        Text(service.name)
                                        if let link = service.links.first { Text(link.title).font(.subheadline).foregroundStyle(.secondary) }
                                    }
                                    .lineLimit(1).padding(.leading, 30)
                                }
                                .disabled(hidden.contains(group.homeKey))
                            }
                        } label: { Toggle(isOn: shown(group.homeKey)) { RowLabel(group.name, summary(group)) } }
                    } else { Toggle(isOn: shown(group.homeKey)) { RowLabel(group.name, "Container without a project").padding(.leading, 13) } }
                }
            } label: { RowLabel("Show on Home", summary(groups)) }
        } footer: {
            Footnote("The first page of the Dynamic Island lists the containers that run now. Turn off a whole project or only some of its containers. This never stops them.")
        }
    }

    private var hidden: Set<String> { appearance.settings.homeHidden }

    private func shown(_ key: String, within project: String? = nil) -> Binding<Bool> {
        Binding { !hidden.contains(key) && !(project.map(hidden.contains) ?? false) } set: { on in
            appearance.change { if on { $0.homeHidden.remove(key) } else { $0.homeHidden.insert(key) } }
        }
    }

    private func summary(_ group: DevGroup) -> String {
        if hidden.contains(group.homeKey) { return "Hidden" }
        let off = group.services.filter { hidden.contains($0.homeKey) }.count, all = group.services.count
        return off == 0 ? (all == 1 ? "1 container" : "All \(all) containers") : "\(all - off) of \(all) containers"
    }

    private func summary(_ groups: [DevGroup]) -> String {
        let all = groups.reduce(0) { $0 + $1.services.count }
        let on = groups.filter { !hidden.contains($0.homeKey) }.flatMap(\.services).filter { !hidden.contains($0.homeKey) }.count
        return on == all ? "All containers, while they run" : on == 0 ? "No containers" : "\(on) of \(all) containers, while they run"
    }
}

struct DevPane: View {
    @EnvironmentObject var dev: DevMonitor
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    HStack {
                        if !dev.idle { ProgressView().controlSize(.small) }
                        if dev.canStartAgain { Button("Start Again") { dev.startAgain() }.disabled(!dev.idle) }
                        else { Button("Stop Dev Services") { dev.stopAll() }.disabled(!dev.idle || !dev.canStop) }
                    }
                } label: { RowLabel("Dev services", dev.summary) }
                if let error = dev.error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                if dev.hasDesktop {
                    Toggle("Also quit Docker Desktop", isOn: appearance.binding(\.quitDocker))
                }
            } footer: {
                Footnote("Stops everything below with one click. **Start Again** then turns on exactly what was running. Containers and their data are never deleted. Quitting Docker Desktop frees the memory it keeps even when no container runs.")
            }
            if appearance.showsIsland { HomeContainers() }
            Section {
                HStack {
                    TextField("Search", text: $dev.filter, prompt: Text("Search name, project, address or port")).labelsHidden().textFieldStyle(.roundedBorder).onSubmit { dev.openFirst() }
                    Button { dev.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.disabled(dev.refreshing)
                }
            }
            if dev.engine != .missing {
                Section("Docker") {
                    if dev.hasDesktop {
                        toggle("Docker Desktop", dev.engine.detail, on: dev.engineOn, busy: dev.engine == .starting || dev.engine == .stopping) { dev.toggleDocker() }
                    }
                    let list = dev.foundGroups.filter { $0.kind == .container }
                    if list.isEmpty { Text(!dev.filter.isEmpty ? "Nothing found." : dev.engine == .running ? "No containers yet." : "Turn on Docker to see your projects.").foregroundStyle(.secondary) }
                    ForEach(list) { group in
                        if group.project != nil {
                            DisclosureGroup(isExpanded: Binding(get: { dev.isOpen(group) }, set: { dev.setOpen(group, $0) })) {
                                ForEach(dev.found(group)) { ContainerRow(service: $0) }
                            } label: { row(group) }
                        } else { ContainerRow(service: group.services[0]) }
                    }
                }
            }
            Section {
                let list = dev.foundGroups.filter { $0.kind == .homebrew }
                if list.isEmpty { Text(dev.filter.isEmpty ? "No Homebrew services found." : "Nothing found.").foregroundStyle(.secondary) }
                ForEach(list) { row($0) }
            } header: { Text("Homebrew") } footer: {
                Footnote("PostgreSQL, MySQL, Redis, Nginx and others installed with Homebrew appear here by themselves. A service you turn on also starts when you log in, until you turn it off.")
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ group: DevGroup) -> some View {
        toggle(group.name, group.detail, on: dev.isOn(group), busy: dev.switching[group.id] != nil) { dev.toggle(group) }
    }

    private func toggle(_ title: String, _ detail: String, on: Bool, busy: Bool, _ action: @escaping () -> Void) -> some View {
        LabeledContent {
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Toggle(title, isOn: Binding(get: { on }, set: { _ in action() })).labelsHidden().toggleStyle(.switch).disabled(busy || dev.working != nil)
            }
        } label: { RowLabel(title, detail) }
    }
}
