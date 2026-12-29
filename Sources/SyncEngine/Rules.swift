import Foundation

/// An exclusion rule, with .gitignore-like syntax:
///   node_modules/   folders with this name, anywhere
///   *.mp4           files by extension, anywhere
///   /plex/media     exact path inside the source folder
///   !important.log  exception (the last matching rule wins)
public struct Rule: Sendable {
    public let text: String
    let pattern: String
    let negated: Bool
    let directoryOnly: Bool
    let anchored: Bool
    let isGlob: Bool
    let flags: Int32

    public init?(_ line: String) {
        var p = line.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !p.hasPrefix("#") else { return nil }
        text = p
        negated = p.hasPrefix("!")
        if negated { p.removeFirst() }
        directoryOnly = p.hasSuffix("/")
        while p.hasSuffix("/") { p.removeLast() }
        anchored = p.contains("/")
        while p.hasPrefix("/") { p.removeFirst() }
        guard !p.isEmpty else { return nil }
        pattern = p
        isGlob = p.contains { "*?[".contains($0) }
        flags = p.hasPrefix("*.") ? FNM_CASEFOLD : 0
    }

    func matches(rel: String, name: String, isDirectory: Bool) -> Bool {
        if directoryOnly && !isDirectory { return false }
        let subject = anchored ? rel : name
        return isGlob ? fnmatch(pattern, subject, flags) == 0 : subject == pattern
    }
}

public struct RuleSet: Sendable {
    public static let defaults = [
        "node_modules/", ".next/", ".nuxt/", ".output/", ".turbo/", ".cache/",
        ".venv/", "venv/", "__pycache__/", ".gradle/", "DerivedData/", "Pods/",
        ".build/", ".swiftpm/", "NovartMac.app/", ".DS_Store",
    ]

    let rules: [Rule]
    public let maxFileSize: Int64?
    public let skipDockerData: Bool

    public init(lines: [String], maxFileSize: Int64? = nil, skipDockerData: Bool = true) {
        rules = lines.compactMap(Rule.init)
        self.maxFileSize = maxFileSize
        self.skipDockerData = skipDockerData
    }

    /// Returns the rule that excludes the item, or nil when it is included.
    func exclusion(rel: String, name: String, isDirectory: Bool) -> String? {
        if name == ".git" { return ".git" } // always excluded, cannot be overridden
        for rule in rules.reversed() where rule.matches(rel: rel, name: name, isDirectory: isDirectory) {
            return rule.negated ? nil : rule.text
        }
        return nil
    }
}
