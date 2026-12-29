import AppKit
import SwiftUI

/// Where the app shows up on screen.
@MainActor
final class Appearance: ObservableObject {
    enum PowerInNotch: String, Codable, CaseIterable { case always, plugged, never }
    struct Settings: Codable, Equatable {
        var menuBar = true
        var island = true
        var islandAlways = false
        /// Pointing to the notch does nothing; a click opens it.
        var islandOnClick = false
        // One switch for every feature.
        var backup = true
        var awake = true
        var stats = true
        var temperature = true
        var claude = true
        var clipboard = true
        var notes = true
        var calendar = true
        /// Calendars that are left out. New ones count until they are turned off.
        var calendarsHidden: Set<String> = []
        /// Minutes before a meeting when the message appears.
        var meetingLead = 5
        /// The list of shortcuts, while ⌃ ⌥ ⌘ are held.
        var shortcutHelp = true
        var power = true
        var services = true
        var audio = true
        var powerInNotch = PowerInNotch.always
        var usageInNotch = true
        var temperatureInNotch = true
        var energyAlert = true
        /// Watts an app may use on battery before the alert.
        var energyLimit = 3.0
        var quitDocker = true
        /// Projects and containers that the home page leaves out.
        var homeHidden: Set<String> = []
        /// Messages under the notch that the user turned off.
        var noticesOff: Set<String> = []
        /// A short message under the notch after each copy.
        var clipboardMessage = true
        var clipboardLimit = 20

        init() {}
        // Missing fields fall back to defaults, so future options never break saved settings.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            menuBar = try c.decodeIfPresent(Bool.self, forKey: .menuBar) ?? true
            island = try c.decodeIfPresent(Bool.self, forKey: .island) ?? true
            islandAlways = try c.decodeIfPresent(Bool.self, forKey: .islandAlways) ?? false
            islandOnClick = try c.decodeIfPresent(Bool.self, forKey: .islandOnClick) ?? false
            backup = try c.decodeIfPresent(Bool.self, forKey: .backup) ?? true
            awake = try c.decodeIfPresent(Bool.self, forKey: .awake) ?? true
            power = try c.decodeIfPresent(Bool.self, forKey: .power) ?? true
            services = try c.decodeIfPresent(Bool.self, forKey: .services) ?? true
            audio = try c.decodeIfPresent(Bool.self, forKey: .audio) ?? true
            powerInNotch = (try? c.decodeIfPresent(PowerInNotch.self, forKey: .powerInNotch)) ?? .always
            energyAlert = try c.decodeIfPresent(Bool.self, forKey: .energyAlert) ?? true
            energyLimit = try c.decodeIfPresent(Double.self, forKey: .energyLimit) ?? 3
            quitDocker = try c.decodeIfPresent(Bool.self, forKey: .quitDocker) ?? true
            homeHidden = try c.decodeIfPresent(Set<String>.self, forKey: .homeHidden) ?? []
            stats = try c.decodeIfPresent(Bool.self, forKey: .stats) ?? true
            temperature = try c.decodeIfPresent(Bool.self, forKey: .temperature) ?? true
            usageInNotch = try c.decodeIfPresent(Bool.self, forKey: .usageInNotch) ?? true
            temperatureInNotch = try c.decodeIfPresent(Bool.self, forKey: .temperatureInNotch) ?? true
            claude = try c.decodeIfPresent(Bool.self, forKey: .claude) ?? true
            calendar = try c.decodeIfPresent(Bool.self, forKey: .calendar) ?? true
            calendarsHidden = try c.decodeIfPresent(Set<String>.self, forKey: .calendarsHidden) ?? []
            meetingLead = try c.decodeIfPresent(Int.self, forKey: .meetingLead) ?? 5
            shortcutHelp = try c.decodeIfPresent(Bool.self, forKey: .shortcutHelp) ?? true
            notes = try c.decodeIfPresent(Bool.self, forKey: .notes) ?? true
            clipboard = try c.decodeIfPresent(Bool.self, forKey: .clipboard) ?? true
            noticesOff = try c.decodeIfPresent(Set<String>.self, forKey: .noticesOff) ?? []
            clipboardMessage = try c.decodeIfPresent(Bool.self, forKey: .clipboardMessage) ?? true
            clipboardLimit = try c.decodeIfPresent(Int.self, forKey: .clipboardLimit) ?? 20
        }
    }

    @Published private(set) var settings: Settings
    @Published private(set) var hasNotch = false
    private let path = Paths.state + "/appearance.json"

    init() {
        settings = FileManager.default.contents(atPath: path)
            .flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
        refreshScreens()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreens() }
        }
    }

    static var notchScreen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 && $0.auxiliaryTopLeftArea != nil && $0.auxiliaryTopRightArea != nil }
    }

    private func refreshScreens() { hasNotch = Self.notchScreen != nil }

    var showsIsland: Bool { settings.island && hasNotch }
    /// Without a notch (external display only) the menu bar icon returns, so the app stays reachable.
    var showsMenuBar: Bool { settings.menuBar || !showsIsland }

    func change(_ edit: (inout Settings) -> Void) {
        var new = settings
        edit(&new)
        // At least one place always stays on.
        if !new.menuBar && !new.island {
            if settings.menuBar { new.island = true } else { new.menuBar = true }
        }
        guard new != settings else { return }
        settings = new
        try? FileManager.default.createDirectory(atPath: Paths.state, withIntermediateDirectories: true)
        try? JSONEncoder().encode(new).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    func binding<T>(_ key: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding { self.settings[keyPath: key] } set: { value in self.change { $0[keyPath: key] = value } }
    }
}
