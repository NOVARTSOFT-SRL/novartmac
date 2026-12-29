import SwiftUI

/// Everything the app can do, each with its own switch. Off means it does no work and disappears from the menu, the notch and the settings.
enum Feature: String, CaseIterable, Identifiable {
    case awake = "Keep Awake", backup = "Backup", battery = "Battery & Power", services = "Dev Services", audio = "Audio Router"
    case stats = "System Usage", temperature = "Temperature", claude = "Claude Usage", clipboard = "Clipboard History", notes = "Notes", calendar = "Calendar"
    var id: Self { self }

    var key: WritableKeyPath<Appearance.Settings, Bool> {
        switch self {
        case .awake: return \.awake
        case .backup: return \.backup
        case .battery: return \.power
        case .services: return \.services
        case .audio: return \.audio
        case .stats: return \.stats
        case .temperature: return \.temperature
        case .claude: return \.claude
        case .clipboard: return \.clipboard
        case .notes: return \.notes
        case .calendar: return \.calendar
        }
    }
    var detail: String {
        switch self {
        case .awake: return "Stops your Mac from going to sleep"
        case .backup: return "Copies your folders to iCloud Drive every day"
        case .battery: return "Real charging watts, battery health and energy alerts"
        case .services: return "Switches for Docker projects and Homebrew services"
        case .audio: return "Speakers, microphone and volume for each app"
        case .stats: return "Processor, graphics, memory, swap, storage and network"
        case .temperature: return "How hot the processor is"
        case .claude: return "Plan limits and reset times"
        case .clipboard: return "The last things you copied, in the Dynamic Island"
        case .notes: return "Write something down from any app and find it again"
        case .calendar: return "Your next meeting, with a button to join it"
        }
    }
    var symbol: String {
        switch self {
        case .awake: return Pane.awake.symbol
        case .backup: return "icloud.and.arrow.up.fill"
        case .battery: return Pane.battery.symbol
        case .services: return Pane.services.symbol
        case .audio: return Pane.audio.symbol
        case .stats: return Pane.system.symbol
        case .temperature: return "thermometer.medium"
        case .claude: return Pane.claude.symbol
        case .clipboard: return "doc.on.clipboard.fill"
        case .notes: return Pane.notes.symbol
        case .calendar: return Pane.calendar.symbol
        }
    }
    var color: Color {
        switch self {
        case .awake: return Pane.awake.color
        case .backup: return .blue
        case .battery: return Pane.battery.color
        case .services: return Pane.services.color
        case .audio: return Pane.audio.color
        case .stats: return Pane.system.color
        case .temperature: return .red
        case .claude: return Pane.claude.color
        case .clipboard: return .purple
        case .notes: return Pane.notes.color
        case .calendar: return Pane.calendar.color
        }
    }
}

extension Pane {
    /// The feature a pane belongs to; the other panes always show.
    var feature: Feature? {
        switch self {
        case .folders, .exclusions, .schedule: return .backup
        case .awake: return .awake
        case .battery: return .battery
        case .services: return .services
        case .audio: return .audio
        case .system: return .stats
        case .claude: return .claude
        case .notes: return .notes
        case .calendar: return .calendar
        case .features, .notices, .appearance, .shortcuts, .about: return nil
        }
    }
    func isOn(_ settings: Appearance.Settings) -> Bool { feature.map { settings[keyPath: $0.key] } ?? true }
}

extension ShortcutAction {
    func isOn(_ settings: Appearance.Settings) -> Bool {
        switch self {
        case .awake: return settings.awake
        case .clipboard: return settings.clipboard
        case .backup: return settings.backup
        case .battery: return settings.power
        case .services: return settings.services
        case .audio: return settings.audio
        case .note: return settings.notes
        case .meeting: return settings.calendar
        case .notch, .settings: return true
        }
    }
}

struct FeaturesPane: View {
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Form {
            Section {
                ForEach(Feature.allCases) { feature in
                    Toggle(isOn: appearance.binding(feature.key)) {
                        HStack(spacing: 10) {
                            SettingsIcon(symbol: feature.symbol, color: feature.color, size: 26)
                            RowLabel(feature.rawValue, feature.detail)
                        }
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if !appearance.settings.backup {
                        Label("Backup is off. Your folders are not copied, not even once a day.", systemImage: "exclamationmark.triangle.fill").font(.subheadline).foregroundStyle(.orange)
                    }
                    Footnote("A feature you turn off stops working and disappears from the menu, the Dynamic Island and this window. Its settings are kept for when you turn it on again.")
                }
            }
        }
        .formStyle(.grouped)
    }
}
