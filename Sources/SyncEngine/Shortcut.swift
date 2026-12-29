import AppKit
import Carbon.HIToolbox

/// A key with modifiers that works in every app.
public struct Shortcut: Codable, Equatable, Sendable {
    public let key: UInt16
    /// Raw NSEvent.ModifierFlags, only ⌃ ⌥ ⇧ ⌘.
    public let modifiers: UInt

    public init(key: Int, _ modifiers: NSEvent.ModifierFlags) {
        self.key = UInt16(key)
        self.modifiers = modifiers.intersection([.control, .option, .shift, .command]).rawValue
    }

    public var flags: NSEvent.ModifierFlags { .init(rawValue: modifiers) }

    /// Letters need ⌘, ⌃ or ⌥, otherwise normal typing would trigger them. Function keys work alone.
    public var isUsable: Bool { !flags.isDisjoint(with: [.command, .control, .option]) || Self.functionKeys[Int(key)] != nil }

    public var carbonModifiers: UInt32 {
        var m = 0
        if flags.contains(.command) { m |= cmdKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.shift) { m |= shiftKey }
        return UInt32(m)
    }

    /// One symbol per key, in the order macOS uses.
    public var symbols: [String] {
        [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { flags.contains($0.0) }.map(\.1) + [keyName]
    }

    /// The character for a menu item, nil for keys without one.
    public var menuKey: String? {
        Self.functionKeys[Int(key)] == nil && Self.named[Int(key)] == nil ? keyName.lowercased() : nil
    }

    private var keyName: String { Self.functionKeys[Int(key)] ?? Self.named[Int(key)] ?? Self.character(key) ?? "Key \(key)" }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    private static let named: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_ANSI_KeypadEnter: "⌤",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]

    /// What the key types on the current keyboard layout.
    private static func character(_ key: UInt16) -> String? {
        for source in [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()] {
            guard let source = source?.takeRetainedValue(), let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { continue }
            let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
            var dead: UInt32 = 0, length = 0, chars = [UniChar](repeating: 0, count: 4)
            let status = data.withUnsafeBytes {
                UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, key, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &chars)
            }
            let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            if status == noErr, !text.isEmpty { return text.uppercased() }
        }
        return nil
    }
}
