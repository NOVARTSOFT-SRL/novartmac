import Foundation

public struct Entry: Equatable, Sendable {
    public enum Kind: Sendable { case directory, file, symlink }
    public var kind: Kind
    public var size: Int64
    public var mtime: Double
    public var link: String?
}

public struct Skipped: Sendable, Identifiable {
    public var id: String { path }
    public let path: String
    public let reason: String
}

public struct Issue: Sendable, Identifiable {
    public var id: String { path + message }
    public let path: String
    public let message: String
}

public struct CancelledError: LocalizedError {
    public init() {}
    public var errorDescription: String? { "Stopped." }
}

struct ScanResult {
    var entries: [String: Entry] = [:]
    var skipped: [Skipped] = []
    var issues: [Issue] = []
    /// Paths that could not be read; their copies are never deleted.
    var unreadable: Set<String> = []
}

func posixMessage(_ code: Int32 = errno) -> String { String(cString: strerror(code)) }

func lstatEntry(_ path: String) -> Result<Entry?, POSIXError> {
    var st = stat()
    guard lstat(path, &st) == 0 else { return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)) }
    let mtime = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
    switch st.st_mode & S_IFMT {
    case S_IFDIR: return .success(Entry(kind: .directory, size: 0, mtime: mtime))
    case S_IFREG: return .success(Entry(kind: .file, size: Int64(st.st_size), mtime: mtime))
    case S_IFLNK:
        let link = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        return .success(Entry(kind: .symlink, size: 0, mtime: mtime, link: link))
    default: return .success(nil)
    }
}

func listDirectory(_ path: String) throws -> [String] {
    guard let dir = opendir(path) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { closedir(dir) }
    var names: [String] = []
    while true {
        errno = 0
        guard let e = readdir(dir) else {
            // A partial listing would look like a deletion, so it is an error.
            if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            return names
        }
        let name = withUnsafePointer(to: &e.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
        }
        if name != "." && name != ".." { names.append(name) }
    }
}

/// `rules == nil` scans the destination (everything is included).
func scan(root: String, rules: RuleSet?, isCancelled: () -> Bool) throws -> ScanResult {
    var result = ScanResult()
    var dockerPaths: Set<String> = []
    var stack = [""]

    if let rules, rules.skipDockerData {
        dockerPaths = try composeMounts(root: root, rules: rules, isCancelled: isCancelled)
    }

    while let rel = stack.popLast() {
        if isCancelled() { throw CancelledError() }
        let dir = rel.isEmpty ? root : root + "/" + rel
        let names: [String]
        do { names = try listDirectory(dir) } catch {
            if rel.isEmpty { throw error }
            result.issues.append(Issue(path: rel, message: error.localizedDescription))
            result.unreadable.insert(rel)
            continue
        }
        if let rules, rules.skipDockerData, !rel.isEmpty, names.contains(where: DockerData.signatures.contains) {
            result.entries[rel] = nil
            result.skipped.append(Skipped(path: rel, reason: "Docker database"))
            continue
        }
        for name in names {
            let childRel = rel.isEmpty ? name : rel + "/" + name
            let entry: Entry
            switch lstatEntry(root + "/" + childRel) {
            case .failure(let e):
                if e.code == .ENOENT { continue }
                result.issues.append(Issue(path: childRel, message: e.localizedDescription))
                result.unreadable.insert(childRel)
                continue
            case .success(nil): continue // sockets, pipes and so on
            case .success(let e?): entry = e
            }
            if let rules {
                if let reason = rules.exclusion(rel: childRel, name: name, isDirectory: entry.kind == .directory) {
                    result.skipped.append(Skipped(path: childRel, reason: reason))
                    continue
                }
                if dockerPaths.contains(root + "/" + childRel) {
                    result.skipped.append(Skipped(path: childRel, reason: "Docker volume"))
                    continue
                }
                if let max = rules.maxFileSize, entry.size > max {
                    result.skipped.append(Skipped(path: childRel, reason: "Too large"))
                    continue
                }
            }
            result.entries[childRel] = entry
            if entry.kind == .directory { stack.append(childRel) }
        }
    }
    return result
}

private func composeMounts(root: String, rules: RuleSet, isCancelled: () -> Bool) throws -> Set<String> {
    var found: Set<String> = []
    var stack = [""]
    while let rel = stack.popLast() {
        if isCancelled() { throw CancelledError() }
        let dir = rel.isEmpty ? root : root + "/" + rel
        for name in (try? listDirectory(dir)) ?? [] {
            let childRel = rel.isEmpty ? name : rel + "/" + name
            guard case .success(let entry?) = lstatEntry(root + "/" + childRel) else { continue }
            if entry.kind == .directory {
                if rules.exclusion(rel: childRel, name: name, isDirectory: true) == nil { stack.append(childRel) }
            } else if entry.kind == .file, DockerData.isComposeFile(name),
                      let text = try? String(contentsOfFile: root + "/" + childRel, encoding: .utf8) {
                found.formUnion(DockerData.dataMounts(compose: text, directory: dir))
            }
        }
    }
    return found
}
