import Foundation

public struct SyncError: LocalizedError {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public struct SyncJob: Sendable {
    public let source: String
    /// Root of the destination (iCloud Drive). Must already exist.
    public let cloudRoot: String
    /// Path relative to the destination root, e.g. "Mac Backup/Projects".
    public let destinationName: String
    /// Internal app data (manifest, temporary files).
    public let stateDirectory: String
    public let id: String
    public let rules: RuleSet

    public init(id: String, source: String, cloudRoot: String, destinationName: String, stateDirectory: String, rules: RuleSet) {
        self.id = id
        self.source = Self.resolve(source)
        self.cloudRoot = Self.resolve(cloudRoot)
        self.destinationName = destinationName
        self.stateDirectory = stateDirectory
        self.rules = rules
    }

    private static func resolve(_ path: String) -> String {
        guard let p = realpath(path, nil) else { return path }
        defer { free(p) }
        return String(cString: p)
    }

    public var destination: String { cloudRoot + "/" + destinationName }
    var manifestPath: String { stateDirectory + "/manifest-\(id).json" }
    // The app's first name. Never change it: existing backups are recognized by this file.
    static let marker = ".backup2icloud"
}

public struct Plan: Sendable {
    public internal(set) var copies: [String] = []
    public internal(set) var directories: [String] = []
    public internal(set) var deletions: [String] = []
    public internal(set) var deletedFileCount = 0
    public internal(set) var destinationFileCount = 0
    public internal(set) var copyBytes: Int64 = 0
    public internal(set) var totalFiles = 0
    public internal(set) var totalBytes: Int64 = 0
    public internal(set) var skipped: [Skipped] = []
    public internal(set) var issues: [Issue] = []
    /// Included size per top-level folder, largest first.
    public internal(set) var topFolders: [(name: String, bytes: Int64)] = []
    var source: [String: Entry] = [:]

    public var isEmpty: Bool { copies.isEmpty && directories.isEmpty && deletions.isEmpty }
    /// Unusually many deletions require explicit confirmation.
    public var needsDeleteConfirmation: Bool {
        deletedFileCount >= 50 && Double(deletedFileCount) > Double(destinationFileCount) * 0.1
    }
}

public struct Progress: Sendable {
    public let done: Int, total: Int
    public let bytes: Int64, totalBytes: Int64
    public let current: String
}

public struct SyncResult: Sendable {
    public var copied = 0
    public var copiedBytes: Int64 = 0
    public var deleted = 0
    public var issues: [Issue] = []
}

public enum Syncer {
    struct Signature: Codable, Equatable { var size: Int64; var mtime: Double }

    /// Works out what would change. Writes nothing to disk.
    public static func plan(_ job: SyncJob, isCancelled: () -> Bool = { false }) throws -> Plan {
        try validate(job)
        let src = try scan(root: job.source, rules: job.rules, isCancelled: isCancelled)
        guard src.entries.values.contains(where: { $0.kind != .directory }) else {
            throw SyncError("The source folder is empty. The backup was not changed.")
        }

        var dst = ScanResult()
        if FileManager.default.fileExists(atPath: job.destination) {
            dst = try scan(root: job.destination, rules: nil, isCancelled: isCancelled)
            if let issue = dst.issues.first {
                throw SyncError("The backup in iCloud can’t be read: \(issue.path) (\(issue.message))")
            }
            let hasMarker = dst.entries.removeValue(forKey: SyncJob.marker) != nil
            dst.entries = dst.entries.filter { ($0.key as NSString).lastPathComponent != ".DS_Store" }
            guard hasMarker || dst.entries.isEmpty else {
                throw SyncError("“\(job.destinationName)” already exists in iCloud Drive and wasn’t created by this app. Choose another location.")
            }
        }
        let manifest = loadManifest(job)

        var plan = Plan()
        plan.source = src.entries
        plan.skipped = src.skipped.sorted { $0.path < $1.path }
        plan.issues = src.issues
        var top: [String: Int64] = [:]
        for (rel, e) in src.entries {
            let old = dst.entries[rel]
            if e.kind == .directory {
                if old?.kind != .directory { plan.directories.append(rel) }
                continue
            }
            plan.totalFiles += 1
            plan.totalBytes += e.size
            top[rel.contains("/") ? String(rel.prefix { $0 != "/" }) : "(Files)", default: 0] += e.size
            if !isCurrent(source: e, destination: old, recorded: manifest[rel]) {
                plan.copies.append(rel)
                plan.copyBytes += e.size
            }
        }
        plan.directories.sort { depth($0) < depth($1) }
        plan.copies.sort()
        plan.topFolders = top.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }

        var removed: Set<String> = []
        for (rel, old) in dst.entries.sorted(by: { depth($0.key) < depth($1.key) }) {
            if old.kind != .directory { plan.destinationFileCount += 1 }
            let inRemoved = removed.contains((rel as NSString).deletingLastPathComponent)
            if !inRemoved {
                if let new = src.entries[rel], (new.kind == .directory) == (old.kind == .directory) { continue }
                if isProtected(rel, src.unreadable) { continue }
                plan.deletions.append(rel)
            }
            removed.insert(rel)
            if old.kind != .directory { plan.deletedFileCount += 1 }
        }
        return plan
    }

    public static func run(_ job: SyncJob, plan: Plan, allowMassDeletion: Bool = false,
                           isCancelled: () -> Bool = { false },
                           progress: (Progress) -> Void = { _ in }) throws -> SyncResult {
        try validate(job)
        if plan.needsDeleteConfirmation && !allowMassDeletion {
            throw SyncError("\(plan.deletedFileCount) files would be deleted from the backup. Open the preview to review and confirm.")
        }
        let fm = FileManager.default
        let staging = job.stateDirectory + "/staging-\(job.id)"
        try? fm.removeItem(atPath: staging)
        try fm.createDirectory(atPath: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: staging) }
        try fm.createDirectory(atPath: job.destination, withIntermediateDirectories: true)
        let marker = job.destination + "/" + SyncJob.marker
        if !fm.fileExists(atPath: marker) {
            try Data("Backup created by NovartMac. Do not delete this file.\n".utf8).write(to: URL(fileURLWithPath: marker))
        }

        var result = SyncResult(issues: plan.issues)
        var manifest = loadManifest(job)
        // Also saved when stopped, so the next run continues where this one left off.
        defer { saveManifest(manifest, job) }

        for rel in plan.deletions {
            if isCancelled() { throw CancelledError() }
            do {
                try fm.removeItem(atPath: job.destination + "/" + rel)
                result.deleted += 1
            } catch { result.issues.append(Issue(path: rel, message: error.localizedDescription)) }
        }
        for rel in plan.directories {
            do { try fm.createDirectory(atPath: job.destination + "/" + rel, withIntermediateDirectories: true) }
            catch { result.issues.append(Issue(path: rel, message: error.localizedDescription)) }
        }

        let temp = staging + "/item"
        var bytes: Int64 = 0
        var lastReport = Date.distantPast
        for (index, rel) in plan.copies.enumerated() {
            if isCancelled() { throw CancelledError() }
            if Date().timeIntervalSince(lastReport) > 0.2 {
                lastReport = Date()
                progress(Progress(done: index, total: plan.copies.count, bytes: bytes, totalBytes: plan.copyBytes, current: rel))
            }
            let from = job.source + "/" + rel
            do {
                guard case .success(let before?) = lstatEntry(from) else { continue } // vanished in the meantime
                try? fm.removeItem(atPath: temp)
                // On the same APFS volume this is a clone and takes no extra space.
                try fm.copyItem(atPath: from, toPath: temp)
                guard rename(temp, job.destination + "/" + rel) == 0 else {
                    throw SyncError(posixMessage())
                }
                manifest[rel] = Signature(size: before.size, mtime: before.mtime)
                result.copied += 1
                result.copiedBytes += before.size
                bytes += before.size
            } catch {
                manifest[rel] = nil
                result.issues.append(Issue(path: rel, message: error.localizedDescription))
            }
        }
        manifest = manifest.filter { plan.source[$0.key] != nil }
        return result
    }

    // MARK: - Helpers

    static func isCurrent(source: Entry, destination: Entry?, recorded: Signature?) -> Bool {
        guard let destination, destination.kind == source.kind else { return false }
        if source.kind == .symlink { return source.link == destination.link }
        guard source.size == destination.size else { return false }
        // The manifest covers the case where iCloud changes the date of the copy.
        return abs(source.mtime - destination.mtime) < 0.001
            || recorded == Signature(size: source.size, mtime: source.mtime)
    }

    static func validate(_ job: SyncJob) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: job.source, isDirectory: &isDir), isDir.boolValue else {
            throw SyncError("The source folder doesn’t exist: \(job.source)")
        }
        guard FileManager.default.fileExists(atPath: job.cloudRoot, isDirectory: &isDir), isDir.boolValue else {
            throw SyncError("iCloud Drive isn’t available on this Mac.")
        }
        let parts = job.destinationName.split(separator: "/", omittingEmptySubsequences: false)
        guard !job.destinationName.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw SyncError("The iCloud Drive folder name isn’t valid.")
        }
        let s = job.source + "/", d = job.destination + "/"
        guard !s.hasPrefix(d), !d.hasPrefix(s) else {
            throw SyncError("The source and the destination can’t be inside each other.")
        }
    }

    private static func depth(_ s: String) -> Int { s.utf8.reduce(0) { $0 + ($1 == 47 ? 1 : 0) } }

    private static func isProtected(_ rel: String, _ unreadable: Set<String>) -> Bool {
        unreadable.contains { rel == $0 || rel.hasPrefix($0 + "/") || $0.hasPrefix(rel + "/") }
    }

    private static func loadManifest(_ job: SyncJob) -> [String: Signature] {
        guard let data = FileManager.default.contents(atPath: job.manifestPath) else { return [:] }
        return (try? JSONDecoder().decode([String: Signature].self, from: data)) ?? [:]
    }

    private static func saveManifest(_ manifest: [String: Signature], _ job: SyncJob) {
        try? JSONEncoder().encode(manifest).write(to: URL(fileURLWithPath: job.manifestPath), options: .atomic)
    }
}
