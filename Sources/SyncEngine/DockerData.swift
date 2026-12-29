import Foundation

/// Recognizes data written by containers without excluding mounted code or configuration.
enum DockerData {
    /// Files found only in the data folder of a database server.
    static let signatures: Set<String> = [
        "ibdata1", "mysql.ibd", "aria_log_control", "PG_VERSION", "WiredTiger", ".minio.sys", "appendonlydir",
    ]

    static func isComposeFile(_ name: String) -> Bool {
        (name.hasPrefix("docker-compose") || name.hasPrefix("compose"))
            && (name.hasSuffix(".yml") || name.hasSuffix(".yaml"))
    }

    static func isDataTarget(_ path: String) -> Bool {
        let exact: Set<String> = ["/data", "/cache", "/mosquitto/data", "/mosquitto/log", "/usr/share/elasticsearch/data"]
        return exact.contains(path) || ["/var/lib/", "/var/log/", "/bitnami/"].contains { path.hasPrefix($0) }
    }

    /// Absolute paths of local folders mounted read-write over data folders in a container.
    static func dataMounts(compose: String, directory: String) -> [String] {
        var result: [String] = []
        var pendingSource: String?
        func add(_ source: String, _ target: String) {
            guard source.hasPrefix("./") || source.hasPrefix("../") || source.hasPrefix("/"),
                  !source.contains("$"),
                  isDataTarget(target) else { return }
            let path = normalize(source.hasPrefix("/") ? source : directory + "/" + source)
            // Never exclude the project folder itself or one of its parents.
            guard path != directory, !directory.hasPrefix(path + "/") else { return }
            result.append(path)
        }
        for raw in compose.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("- ") { line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces) }
            if let c = line.range(of: " #") { line = String(line[..<c.lowerBound]) }
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if line.hasPrefix("source:") {
                pendingSource = value(line)
            } else if line.hasPrefix("target:") {
                if let s = pendingSource { add(s, value(line)) }
                pendingSource = nil
            } else {
                let parts = line.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 2 || parts.count == 3 else { continue }
                if parts.count == 3, parts[2].split(separator: ",").contains("ro") { continue }
                var target = parts[1]
                while target.count > 1, target.hasSuffix("/") { target.removeLast() }
                add(parts[0], target)
            }
        }
        return result
    }

    /// Resolves "." and ".." textually (URL.standardized would also strip /private).
    private static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return "/" + parts.joined(separator: "/")
    }

    private static func value(_ line: String) -> String {
        guard let i = line.firstIndex(of: ":") else { return "" }
        return line[line.index(after: i)...].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
    }
}
