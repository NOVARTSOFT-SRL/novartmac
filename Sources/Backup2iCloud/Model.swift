import AppKit
import ServiceManagement
import SwiftUI
import SyncEngine

struct Folder: Codable, Identifiable, Equatable {
    var id = UUID().uuidString
    var source: String
    var destinationName: String
    var exclusions = ""
    var enabled = true
    /// Scheduled runs start only after a first backup approved from the preview.
    var approved = false
    var lastSuccess: Date?
    var lastAttempt: Date?
    var lastSummary: String?
    var lastError: String?
}

struct Config: Codable, Equatable {
    var folders: [Folder] = []
    var exclusions = RuleSet.defaults.joined(separator: "\n")
    var skipDockerData = true
    var limitSize = false
    var maxSizeMB = 500
    var scheduled = false
    var hour = 20
    var minute = 0
}

enum Paths {
    // Environment variables allow testing without touching iCloud or the real settings.
    static let env = ProcessInfo.processInfo.environment
    static let home = NSHomeDirectory()
    // Named after the app's first name, so settings survived the rename.
    static let state = env["B2I_STATE"] ?? home + "/Library/Application Support/Backup2iCloud"
    static let cloud = env["B2I_CLOUD"] ?? home + "/Library/Mobile Documents/com~apple~CloudDocs"
    /// Where Claude Code keeps its state; only the saved usage is read.
    static let claude = env["B2I_CLAUDE"] ?? home + "/.claude.json"
    /// Its conversations. Only the dates of the files are read, to know whether Claude is being used now.
    static let claudeProjects = env["B2I_CLAUDE"].map { ($0 as NSString).deletingLastPathComponent + "/projects" } ?? home + "/.claude/projects"
    static var config: String { state + "/config.json" }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

struct Preview: Identifiable {
    let id = UUID()
    let folder: Folder
    let config: Config
    let plan: Plan
}

@MainActor
final class Model: ObservableObject {
    enum Activity: Equatable { case idle, scanning(String), syncing(String) }

    @Published var config: Config { didSet { if config != oldValue { save() } } }
    @Published var activity: Activity = .idle
    @Published var progress: SyncEngine.Progress?
    @Published var preview: Preview?
    @Published var alert: String?
    var openMain: () -> Void = {}
    /// The pane selected in the settings window.
    @Published var pane = Pane.folders { didSet { paneChanged() } }
    var paneChanged: () -> Void = {}
    /// True for a few seconds after a successful backup, for the confirmation checkmark.
    @Published var recentlyDone = false
    struct Finished { var folders: [Folder] = [], copied = 0, bytes: Int64 = 0, deleted = 0, error: String? }
    /// After all folders, unless the user stopped it.
    var onFinish: (Finished) -> Void = { _ in }
    var onStart: () -> Void = {}
    private var cancel = CancelFlag()
    private var timer: Timer?
    private let configUnreadable: Bool

    /// The Backup feature is on. Off means no backup at all, not even the daily one.
    @Published var enabled: Bool { didSet { if !enabled, busy { stop() } } }

    init(enabled: Bool) {
        self.enabled = enabled
        let data = FileManager.default.contents(atPath: Paths.config)
        let loaded = data.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
        var initial = loaded ?? Config()
        // Summaries saved by versions with a Romanian interface.
        for i in initial.folders.indices {
            initial.folders[i].lastSummary = initial.folders[i].lastSummary?
                .replacingOccurrences(of: "copiate", with: "copied").replacingOccurrences(of: "șterse", with: "deleted")
                .replacingOccurrences(of: "byți", with: "bytes")
        }
        // The app was renamed; keep its own bundle out of the backup.
        initial.exclusions = initial.exclusions.replacingOccurrences(of: "Backup2iCloud.app/", with: "NovartMac.app/")
        config = initial
        configUnreadable = data != nil && loaded == nil
        if configUnreadable { alert = "The settings couldn’t be read. The old file will be kept as config.json.old." }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.runIfDue() }
        }
        Task { @MainActor in self.runIfDue() }
    }

    var busy: Bool { activity != .idle }
    var hasError: Bool { enabled && config.folders.contains { $0.enabled && $0.lastError != nil } }
    var lastSuccess: Date? { config.folders.compactMap(\.lastSuccess).max() }
    var waiting: Bool { config.folders.contains { $0.enabled && !$0.approved } }
    var statusTitle: String {
        switch activity {
        case .scanning: return "Checking Files…"
        case .syncing: return "Backing Up…"
        case .idle:
            if hasError { return "Backup Needs Attention" }
            if lastSuccess == nil { return "Not Backed Up Yet" }
            return waiting ? "A Folder Is Waiting for Review" : "Backed Up"
        }
    }
    var statusDetail: String {
        if busy {
            guard let p = progress, p.total > 0 else { return "This may take a few seconds" }
            return "\(p.done.formatted()) of \(p.total.formatted()) files"
        }
        guard let lastSuccess else { return scheduleText }
        return "Last backup: \(lastSuccess.formatted(.relative(presentation: .named))) · \(scheduleText)"
    }
    /// 0...1 while files are being copied.
    var fraction: Double? { progress.flatMap { $0.total > 0 ? Double($0.done) / Double($0.total) : nil } }
    var canSync: Bool { enabled && !busy && config.folders.contains { $0.enabled && $0.approved } }
    var scheduleText: String {
        guard config.scheduled else { return "Automatic backup is off" }
        let time = Calendar.current.date(bySettingHour: config.hour, minute: config.minute, second: 0, of: Date()) ?? Date()
        return "Every day at \(time.formatted(date: .omitted, time: .shortened))"
    }
    var icon: String {
        if busy { return "arrow.triangle.2.circlepath.icloud" }
        if hasError { return "exclamationmark.icloud" }
        return lastSuccess == nil ? "icloud" : "checkmark.icloud"
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
            if configUnreadable, !FileManager.default.fileExists(atPath: Paths.config + ".old") {
                try FileManager.default.copyItem(atPath: Paths.config, toPath: Paths.config + ".old")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(config).write(to: URL(fileURLWithPath: Paths.config), options: .atomic)
        } catch { alert = "The settings couldn’t be saved: \(error.localizedDescription)" }
    }

    nonisolated static func job(_ f: Folder, _ c: Config) -> SyncJob {
        let lines = (c.exclusions + "\n" + f.exclusions).components(separatedBy: .newlines)
        return SyncJob(id: f.id, source: f.source, cloudRoot: Paths.cloud, destinationName: f.destinationName,
                       stateDirectory: Paths.state,
                       rules: RuleSet(lines: lines, maxFileSize: c.limitSize ? Int64(c.maxSizeMB) * 1_000_000 : nil,
                                      skipDockerData: c.skipDockerData))
    }

    // MARK: Folders

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        add(url)
    }

    /// Also used when a folder is dragged in from the Finder.
    func add(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            alert = "“\(url.lastPathComponent)” isn’t a folder."
            return
        }
        let path = url.path
        if let other = config.folders.first(where: { (path + "/").hasPrefix($0.source + "/") || ($0.source + "/").hasPrefix(path + "/") }) {
            alert = "This folder overlaps “\(other.source)”, which is already in the list."
            return
        }
        let base = "Mac Backup/" + url.lastPathComponent
        var name = base, n = 2
        while config.folders.contains(where: { $0.destinationName.lowercased() == name.lowercased() }) { name = "\(base) \(n)"; n += 1 }
        config.folders.append(Folder(source: path, destinationName: name))
    }

    /// Chooses the iCloud Drive folder for the backup. An existing backup stays where it was.
    func chooseDestination(_ f: Folder) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: Paths.cloud, isDirectory: true)
        panel.prompt = "Choose"
        let name = (f.source as NSString).lastPathComponent
        panel.message = "Choose a folder in iCloud Drive. The backup will be created inside it as “\(name)”."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setDestination(f, parent: url)
    }

    func setDestination(_ f: Folder, parent: URL) {
        let root = URL(fileURLWithPath: Paths.cloud).resolvingSymlinksInPath().path
        let path = parent.resolvingSymlinksInPath().path
        guard path == root || path.hasPrefix(root + "/") else {
            alert = "Choose a folder in iCloud Drive."
            return
        }
        let relative = path == root ? "" : String(path.dropFirst(root.count + 1)) + "/"
        let destination = relative + (f.source as NSString).lastPathComponent
        guard destination != f.destinationName else { return }
        // A backup inside another one would be deleted as an unknown item.
        let new = destination.lowercased() + "/"
        if let other = config.folders.first(where: {
            let old = $0.destinationName.lowercased() + "/"
            return $0.id != f.id && (new.hasPrefix(old) || old.hasPrefix(new))
        }) {
            alert = "This location overlaps the backup “\(other.destinationName)”. Choose another folder."
            return
        }
        if (relative.lowercased()).hasPrefix(f.destinationName.lowercased() + "/") {
            alert = "Choose a folder outside the current backup."
            return
        }
        update(f.id) {
            $0.destinationName = destination
            $0.approved = false // a new location needs a new preview
            $0.lastSuccess = nil
            $0.lastSummary = nil
            $0.lastError = nil
        }
    }

    func destinationExists(_ f: Folder) -> Bool {
        FileManager.default.fileExists(atPath: Paths.cloud + "/" + f.destinationName)
    }

    func showInFinder(_ f: Folder) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: Paths.cloud + "/" + f.destinationName)])
    }

    /// Removes the folder from the app only. The backup in iCloud is left alone.
    func remove(_ f: Folder) { config.folders.removeAll { $0.id == f.id } }

    private func update(_ id: String, _ change: (inout Folder) -> Void) {
        if let i = config.folders.firstIndex(where: { $0.id == id }) { change(&config.folders[i]) }
    }

    // MARK: Backup

    func stop() { cancel.set() }

    func makePreview(_ f: Folder) {
        guard !busy else { return }
        let c = config, flag = CancelFlag()
        cancel = flag
        activity = .scanning(f.source)
        Task {
            let result = await Task.detached { Result { try Syncer.plan(Self.job(f, c), isCancelled: { flag.isSet }) } }.value
            activity = .idle
            switch result {
            case .success(let plan): preview = Preview(folder: f, config: c, plan: plan)
            case .failure(let e): if !(e is CancelledError) { alert = e.localizedDescription }
            }
        }
    }

    func approve(_ p: Preview) {
        preview = nil
        guard !busy else { return }
        guard let now = config.folders.first(where: { $0.id == p.folder.id }),
              now.source == p.folder.source, now.destinationName == p.folder.destinationName,
              now.exclusions == p.folder.exclusions, config.exclusions == p.config.exclusions,
              config.skipDockerData == p.config.skipDockerData, config.limitSize == p.config.limitSize,
              config.maxSizeMB == p.config.maxSizeMB else {
            alert = "The settings changed after this preview. Create a new one."
            return
        }
        update(p.folder.id) { $0.approved = true }
        run([p.folder], plan: p.plan)
    }

    func syncAll() {
        guard enabled else { return }
        run(config.folders.filter { $0.enabled && $0.approved })
    }

    private func runIfDue() {
        guard enabled, config.scheduled, !busy, preview == nil else { return }
        run(config.folders.filter {
            $0.enabled && $0.approved && Schedule.shouldRun(hour: config.hour, minute: config.minute,
                lastSuccess: $0.lastSuccess, lastAttempt: $0.lastAttempt, now: Date())
        })
    }

    /// `plan`: the preview the user approved.
    private func run(_ folders: [Folder], plan: Plan? = nil) {
        guard !busy, !folders.isEmpty else { return }
        onStart()
        Task {
            var all = Finished()
            for f in folders {
                await sync(f, plan: plan, confirmed: plan != nil, into: &all)
                if cancel.isSet { return }
            }
            if !all.folders.isEmpty { onFinish(all) }
        }
    }

    private func sync(_ f: Folder, plan: Plan?, confirmed: Bool, into all: inout Finished) async {
        guard !busy else { return }
        let c = config, flag = CancelFlag(), started = Date()
        cancel = flag
        activity = .syncing(f.source)
        progress = nil
        update(f.id) { $0.lastAttempt = started }
        let sleepGuard = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Backup to iCloud")
        let result = await Task.detached { [weak self] in
            Result {
                let job = Self.job(f, c)
                let plan = try plan ?? Syncer.plan(job, isCancelled: { flag.isSet })
                return try Syncer.run(job, plan: plan, allowMassDeletion: confirmed, isCancelled: { flag.isSet }) { p in
                    Task { @MainActor in self?.progress = p }
                }
            }
        }.value
        ProcessInfo.processInfo.endActivity(sleepGuard)
        activity = .idle
        progress = nil
        update(f.id) {
            switch result {
            case .success(let r):
                $0.lastSummary = "\(r.copied) copied (\(bytes(r.copiedBytes))), \(r.deleted) deleted"
                if let first = r.issues.first {
                    $0.lastError = "\(r.issues.count) problems. First: \(first.path): \(first.message)"
                } else {
                    $0.lastError = nil
                    $0.lastSuccess = started
                }
            case .failure(let e): $0.lastError = e.localizedDescription
            }
        }
        all.folders.append(f)
        if case .success(let r) = result { all.copied += r.copied; all.bytes += r.copiedBytes; all.deleted += r.deleted }
        if all.error == nil { all.error = config.folders.first { $0.id == f.id }?.lastError }
        if case .success(let r) = result, r.issues.isEmpty {
            recentlyDone = true
            Task { try? await Task.sleep(for: .seconds(4)); recentlyDone = false }
        }
    }

    // MARK: Open at login

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do { try newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            catch { alert = "The login item couldn’t be changed: \(error.localizedDescription)" }
        }
    }
}
