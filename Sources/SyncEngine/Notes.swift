import Foundation

/// Something written down quickly.
public struct Note: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var text: String
    public let created: Date
    public var done: Bool
    public var pinned: Bool

    public init(id: UUID = UUID(), text: String, created: Date = Date(), done: Bool = false, pinned: Bool = false) {
        self.id = id
        self.text = text
        self.created = created
        self.done = done
        self.pinned = pinned
    }
    // Only the text is required, so a file from another version still opens.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }
}

/// The notes and the text that is not saved yet.
public struct NoteList: Codable, Equatable, Sendable {
    /// Newest first.
    public private(set) var notes: [Note] = []
    public var draft = ""
    /// The last ones that were deleted, with their places, until something else is deleted.
    private var removed: [Removed] = []
    private struct Removed: Equatable, Sendable { let place: Int, note: Note }
    private enum CodingKeys: String, CodingKey { case notes, draft }

    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notes = try c.decode([Note].self, forKey: .notes)
        draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? ""
    }

    /// As they are listed: pinned, then the newest, and what is done at the end.
    public var ordered: [Note] { pinned + notes.filter { !$0.done && !$0.pinned } + notes.filter(\.done) }
    /// The ones for the home page. A note that is done leaves it, and returns if it is opened again.
    public var pinned: [Note] { notes.filter { $0.pinned && !$0.done } }
    public var hasDone: Bool { notes.contains(where: \.done) }
    public var canUndo: Bool { !removed.isEmpty }
    public var removedCount: Int { removed.count }
    public subscript(_ id: UUID?) -> Note? { notes.first { $0.id == id } }

    /// Nil when there is nothing but spaces.
    @discardableResult public mutating func add(_ text: String, at date: Date = Date()) -> Note? {
        guard let text = Self.clean(text) else { return nil }
        let note = Note(text: text, created: date)
        notes.insert(note, at: 0)
        return note
    }
    /// A note without text is deleted, and can be brought back like any other.
    public mutating func edit(_ id: UUID, _ text: String) {
        guard let text = Self.clean(text) else { return remove(id) }
        change(id) { $0.text = text }
    }
    public mutating func toggleDone(_ id: UUID) { change(id) { $0.done.toggle() } }
    public mutating func togglePin(_ id: UUID) { change(id) { $0.pinned.toggle() } }
    public mutating func remove(_ id: UUID) { remove { $0.id == id } }
    public mutating func clearDone() { remove(where: \.done) }
    public mutating func undo() {
        for item in removed { notes.insert(item.note, at: min(item.place, notes.count)) }
        removed = []
    }
    public mutating func forgetRemoved() { removed = [] }

    private mutating func change(_ id: UUID, _ edit: (inout Note) -> Void) {
        if let i = notes.firstIndex(where: { $0.id == id }) { edit(&notes[i]) }
    }
    private mutating func remove(where doomed: (Note) -> Bool) {
        let gone = notes.enumerated().filter { doomed($0.element) }.map { Removed(place: $0.offset, note: $0.element) }
        guard !gone.isEmpty else { return }
        removed = gone
        notes.removeAll(where: doomed)
    }
    /// Without the empty lines around it; spaces at the start of the first line stay, for pieces of code.
    private static func clean(_ text: String) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var lines = text.components(separatedBy: "\n")
        func empty(_ line: String?) -> Bool { line?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true }
        while empty(lines.first) { lines.removeFirst() }
        while empty(lines.last) { lines.removeLast() }
        lines[lines.count - 1] = lines[lines.count - 1].replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return lines.joined(separator: "\n")
    }
}

/// The notes on disk.
public enum NoteFile {
    public enum Loaded: Equatable {
        case notes(NoteList)
        /// The file was there but not readable. It was kept under another name.
        case damaged(kept: String)
    }

    /// Never loses anything: a file that can't be read is moved aside, so saving doesn't replace it.
    public static func load(_ path: String, now: Date = Date()) throws -> Loaded {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return .notes(NoteList()) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = fm.contents(atPath: path), let list = try? decoder.decode(NoteList.self, from: data) { return .notes(list) }
        let stem = (path as NSString).deletingPathExtension + "-damaged-\(Int(now.timeIntervalSince1970))"
        var kept = stem + ".json", n = 2
        while fm.fileExists(atPath: kept) { kept = stem + "-\(n).json"; n += 1 }
        try fm.moveItem(atPath: path, toPath: kept)
        return .damaged(kept: kept)
    }

    /// Only the user can read the file.
    public static func save(_ list: NoteList, to path: String) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let fm = FileManager.default
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try encoder.encode(list).write(to: URL(fileURLWithPath: path), options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
}
