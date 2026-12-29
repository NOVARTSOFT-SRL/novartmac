import Charts
import SwiftUI
import SyncEngine

// MARK: - Window

enum Pane: String, CaseIterable, Identifiable {
    case folders = "Folders", exclusions = "Exclusions", schedule = "Schedule"
    case awake = "Keep Awake", battery = "Battery", services = "Dev Services", audio = "Audio Router", notes = "Notes", calendar = "Calendar", system = "System", claude = "Claude Usage"
    case features = "Features", notices = "Notifications", appearance = "Appearance", shortcuts = "Shortcuts", about = "About"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .folders: return "folder.fill"
        case .exclusions: return "minus.circle.fill"
        case .schedule: return "clock.fill"
        case .awake: return "cup.and.saucer.fill"
        case .battery: return "bolt.fill"
        case .services: return "shippingbox.fill"
        case .audio: return "headphones"
        case .notes: return "note.text"
        case .calendar: return "calendar"
        case .features: return "switch.2"
        case .system: return "gauge.with.dots.needle.50percent"
        case .claude: return "sparkle"
        case .notices: return "bell.badge.fill"
        case .appearance: return "macbook"
        case .shortcuts: return "command"
        case .about: return "info"
        }
    }
    var color: Color {
        switch self {
        case .folders: return .blue
        case .exclusions: return .red
        case .schedule: return .indigo
        case .awake: return .orange
        case .battery: return .green
        case .services: return .cyan
        case .audio: return .pink
        case .notes: return .yellow
        case .calendar: return .red
        case .features: return .gray
        case .system: return .teal
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .notices: return .red
        case .appearance: return .black
        case .shortcuts: return .purple
        case .about: return .gray
        }
    }
    static let backup: [Pane] = [.folders, .exclusions, .schedule]
    static let tools: [Pane] = [.awake, .battery, .services, .audio, .notes, .calendar, .system, .claude]
    static let app: [Pane] = [.features, .notices, .appearance, .shortcuts, .about]
}

struct MainView: View {
    @EnvironmentObject var model: Model
    @EnvironmentObject var appearance: Appearance
    @AppStorage("sidebarShowsBackup") private var showsBackup = true

    private func rows(_ panes: [Pane]) -> some View {
        ForEach(panes.filter { $0.isOn(appearance.settings) }) { pane in
            Label { Text(pane.rawValue) } icon: { SettingsIcon(symbol: pane.symbol, color: pane.color) }.tag(pane)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.pane }, set: { if let new = $0 { model.pane = new } })) {
                if appearance.settings.backup { Section("Backup", isExpanded: $showsBackup) { rows(Pane.backup) } }
                if Pane.tools.contains(where: { $0.isOn(appearance.settings) }) { Section("Tools") { rows(Pane.tools) } }
                Section("App") { rows(Pane.app) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { CreditFooter().padding(12) }
            .navigationSplitViewColumnWidth(min: 190, ideal: 200, max: 240)
        } detail: {
            Group {
                switch model.pane {
                case .folders: FoldersPane()
                case .exclusions: ExclusionsPane()
                case .schedule: SchedulePane()
                case .awake: AwakePane()
                case .battery: BatteryPane()
                case .services: DevPane()
                case .audio: AudioPane()
                case .notes: NotesPane()
                case .calendar: CalendarPane()
                case .features: FeaturesPane()
                case .system: SystemPane()
                case .claude: ClaudePane()
                case .notices: NoticesPane()
                case .appearance: AppearancePane()
                case .shortcuts: ShortcutsPane()
                case .about: AboutPane()
                }
            }
            .navigationTitle(model.pane.rawValue)
        }
        .frame(minWidth: 720, minHeight: 480)
        .sheet(item: $model.preview) { PreviewSheet(preview: $0).environmentObject(model) }
        .alert(model.alert ?? "", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("OK") { model.alert = nil }
        }
    }
}

// MARK: - Folders

struct FoldersPane: View {
    @EnvironmentObject var model: Model

    var body: some View {
        Group {
            if model.config.folders.isEmpty {
                ContentUnavailableView {
                    Label("No Folders", systemImage: "folder.badge.plus")
                } description: {
                    Text("Drag a folder here from the Finder, or click Add Folder. Nothing is copied to iCloud Drive until you approve a preview.")
                } actions: {
                    Button("Add Folder…") { model.addFolder() }.buttonStyle(.borderedProminent)
                }
            } else {
                Form {
                    Section { status }
                    ForEach($model.config.folders) { $folder in FolderSection(folder: $folder) }
                    Section {} footer: {
                        HStack {
                            Spacer()
                            Button("Add Folder…") { model.addFolder() }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach(model.add)
            return !urls.isEmpty
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: model.icon)
                    .font(.system(size: 26)).symbolRenderingMode(.hierarchical)
                    .foregroundStyle(model.hasError ? Color.red : model.lastSuccess == nil ? Color.secondary : Color.accentColor)
                    .frame(width: 36)
                RowLabel(model.statusTitle, model.statusDetail)
                Spacer()
                if model.busy { Button("Stop") { model.stop() } }
                else { Button("Back Up Now") { model.syncAll() }.disabled(!model.canSync) }
            }
            if model.busy {
                if let fraction = model.fraction { ProgressView(value: fraction) } else { ProgressView().progressViewStyle(.linear) }
            }
        }
    }
}

struct FolderSection: View {
    @EnvironmentObject var model: Model
    @Binding var folder: Folder
    @State private var confirmRemove = false

    private var state: (symbol: String, color: Color, text: String) {
        if let error = folder.lastError { return ("exclamationmark.triangle.fill", .red, error) }
        if !folder.enabled { return ("pause.circle.fill", .secondary, "Paused") }
        if !folder.approved { return ("eye.circle.fill", .orange, "Review the preview to start the first backup") }
        return ("checkmark.circle.fill", .green, folder.lastSummary ?? "Ready")
    }

    var body: some View {
        Section {
            Toggle(isOn: $folder.enabled) {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: folder.source)).resizable().frame(width: 32, height: 32).accessibilityHidden(true)
                    RowLabel((folder.source as NSString).lastPathComponent, (folder.source as NSString).abbreviatingWithTildeInPath)
                }
            }
            LabeledContent("Status") {
                Label(state.text, systemImage: state.symbol).labelStyle(StatusLabel(color: state.color)).textSelection(.enabled)
            }
            LabeledContent("Backs up to") {
                HStack {
                    Text("iCloud Drive/\(folder.destinationName)").lineLimit(1).truncationMode(.middle).help("iCloud Drive/\(folder.destinationName)")
                    if model.destinationExists(folder) {
                        Button { model.showInFinder(folder) } label: { Image(systemName: "arrow.right.circle.fill") }
                            .buttonStyle(.borderless).help("Show in Finder").accessibilityLabel("Show in Finder")
                    }
                    Button("Change…") { model.chooseDestination(folder) }.disabled(model.busy)
                }
            }
            DisclosureGroup("Exclusions for This Folder") {
                RuleList(text: $folder.exclusions, minRows: 3).padding(.top, 4)
            }
            HStack {
                Spacer()
                Button("Remove…", role: .destructive) { confirmRemove = true }
                Button("Preview…") { model.makePreview(folder) }
            }
            .disabled(model.busy)
        }
        .confirmationDialog("Remove “\((folder.source as NSString).lastPathComponent)” from NovartMac?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { model.remove(folder) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The files on your Mac and the backup in iCloud Drive are not deleted.") }
    }
}

private struct StatusLabel: LabelStyle {
    let color: Color
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon.foregroundStyle(color)
            configuration.title.lineLimit(3)
        }
    }
}

// MARK: - Exclusions

struct ExclusionsPane: View {
    @EnvironmentObject var model: Model

    var body: some View {
        Form {
            Section {
                RuleList(text: $model.config.exclusions, locked: [".git"])
            } header: {
                Text("Files and Folders")
            } footer: {
                Footnote("**name/** excludes folders with that name. **\\*.mp4** excludes files by type. **/project/path** excludes one exact path. **!name** keeps an item that another rule excludes.")
            }
            Section("Automatic") {
                Toggle(isOn: $model.config.skipDockerData) {
                    RowLabel("Exclude Docker data", "Databases and volumes written by containers")
                }
                Toggle("Exclude large files", isOn: $model.config.limitSize)
                if model.config.limitSize {
                    LabeledContent("Larger than") {
                        HStack(spacing: 4) {
                            TextField("Size", value: $model.config.maxSizeMB, format: .number).labelsHidden()
                                .multilineTextAlignment(.trailing).frame(width: 70)
                            Text("MB")
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Schedule

struct SchedulePane: View {
    @EnvironmentObject var model: Model

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: model.config.hour, minute: model.config.minute, second: 0, of: Date()) ?? Date()
        } set: {
            let c = Calendar.current.dateComponents([.hour, .minute], from: $0)
            model.config.hour = c.hour ?? 20
            model.config.minute = c.minute ?? 0
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Back up automatically every day", isOn: $model.config.scheduled)
                DatePicker("Time", selection: time, displayedComponents: .hourAndMinute).disabled(!model.config.scheduled)
            } footer: {
                Footnote("If your Mac is off or asleep at that time, the backup runs the next time the app is running.")
            }
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.opensAtLogin = $0 }))
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Keep Awake

struct AwakePane: View {
    @EnvironmentObject var awake: KeepAwake

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { awake.active }, set: { $0 ? awake.start(hours: nil) : awake.stop() })) {
                    RowLabel("Keep this Mac awake", awake.message ?? awake.statusText)
                }
                LabeledContent("Turn on for") {
                    HStack {
                        TextField("Hours", value: Binding(get: { awake.settings.hours }, set: { awake.settings.hours = min(max($0, 0.25), 168) }), format: .number)
                            .labelsHidden().multilineTextAlignment(.trailing).frame(width: 50)
                        Text("hours")
                        Button("Start") { awake.start(hours: awake.settings.hours) }
                    }
                }
            } footer: {
                Footnote("Right-click the menu bar icon or the Dynamic Island to turn this on or off.")
            }
            Section {
                Toggle(isOn: $awake.settings.lidClosed) {
                    RowLabel("Stay awake with the lid closed", "Apps keep running after you close your MacBook")
                }
                Toggle("Keep the display on", isOn: $awake.settings.displayOn)
            } footer: {
                if awake.settings.lidClosed {
                    Footnote("Don’t put your MacBook in a bag while this is on: it can overheat. The app turns it off if macOS reports a high temperature.")
                }
            }
            Section("Battery") {
                Toggle("Turn off when the battery is low", isOn: $awake.settings.useBatteryLimit)
                if awake.settings.useBatteryLimit {
                    LabeledContent("Battery level") {
                        HStack(spacing: 6) {
                            Text("\(awake.settings.batteryLimit)%").monospacedDigit()
                            Stepper("Battery level", value: $awake.settings.batteryLimit, in: 5...90, step: 5).labelsHidden()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - System

struct SystemPane: View {
    @EnvironmentObject var monitor: SystemMonitor

    var body: some View {
        Form {
            Section {
                LabeledContent("CPU", value: percent(monitor.rates.cpu))
                UsageChart(series: [("CPU", monitor.history.map { $0.cpu * 100 }, .blue)], maximum: 100)
                if let temperature = monitor.temperature { LabeledContent("Hottest point of the processor", value: degrees(temperature)) }
            }
            if let gpu = monitor.gpu {
                Section {
                    LabeledContent("GPU", value: percent(gpu))
                    UsageChart(series: [("GPU", monitor.gpuHistory.map { $0 * 100 }, .cyan)], maximum: 100)
                }
            }
            Section {
                LabeledContent("Memory", value: "\(memory(monitor.memoryUsed)) of \(memory(monitor.memoryTotal))")
                UsageChart(series: [("Memory", monitor.memoryHistory.map { $0 * 100 }, .green)], maximum: 100)
                LabeledContent { Text(memory(monitor.swap.used)) } label: { RowLabel("Swap", "Memory that didn’t fit and was moved to the storage") }
            }
            MemorySection()
            Section {
                LabeledContent("Network", value: "↓ \(speed(monitor.rates.download))   ↑ \(speed(monitor.rates.upload))")
                UsageChart(series: [("Download", monitor.history.map(\.download), .blue), ("Upload", monitor.history.map(\.upload), .orange)], maximum: nil)
            }
            Section {
                LabeledContent("Storage", value: "\(bytes(monitor.disk.free)) available of \(bytes(monitor.disk.total))")
                ProgressView(value: min(1, max(0, monitor.diskFraction)))
                LabeledContent("Read", value: speed(monitor.rates.diskRead))
                LabeledContent("Write", value: speed(monitor.rates.diskWrite))
            } footer: {
                Footnote("Usage is read every 2 seconds, only while it’s visible.")
            }
        }
        .formStyle(.grouped)
        .monospacedDigit()
    }
}

/// The last two minutes, newest on the right.
struct UsageChart: View {
    let series: [(name: String, values: [Double], color: Color)]
    let maximum: Double?

    var body: some View {
        let top = maximum ?? max(series.flatMap(\.values).max() ?? 0, 100_000) * 1.1
        Chart {
            ForEach(series, id: \.name) { s in
                ForEach(Array(s.values.enumerated()), id: \.offset) { i, value in
                    let x = 59 - (s.values.count - 1 - i)
                    AreaMark(x: .value("Time", x), y: .value(s.name, value), series: .value("Series", s.name), stacking: .unstacked)
                        .foregroundStyle(s.color.opacity(0.15))
                    LineMark(x: .value("Time", x), y: .value(s.name, value), series: .value("Series", s.name))
                        .foregroundStyle(s.color)
                }
            }
        }
        .chartXScale(domain: 0...59)
        .chartYScale(domain: 0...top)
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(values: [0, top / 2, top]) { _ in AxisGridLine() } }
        .frame(height: 56)
        .accessibilityHidden(true)
    }
}

// MARK: - Appearance

struct AppearancePane: View {
    @EnvironmentObject var appearance: Appearance

    var body: some View {
        Form {
            Section {
                Toggle("Show in menu bar", isOn: appearance.binding(\.menuBar))
                Toggle(isOn: appearance.binding(\.island)) {
                    RowLabel("Show Dynamic Island", appearance.hasNotch ? appearance.settings.islandOnClick ? "Activity appears around the notch. Click it for controls" : "Activity appears around the notch. Point to it for controls" : "Available on displays with a notch")
                }
                if appearance.settings.island {
                    Toggle("Always show Dynamic Island", isOn: appearance.binding(\.islandAlways))
                    Toggle(isOn: appearance.binding(\.islandOnClick)) { RowLabel("Open only with a click", "Pointing to the notch doesn’t open it. Another click on the notch closes it") }
                }
            } footer: {
                Footnote("The menu bar icon or the Dynamic Island always stays on, so you can reach the app.")
            }
            if appearance.showsIsland {
                Section("Beside the Notch") {
                    if appearance.settings.power { PowerInNotchPicker() }
                    if appearance.settings.stats {
                        Toggle(isOn: appearance.binding(\.usageInNotch)) { RowLabel("Show the highest usage", "CPU, GPU or RAM, whichever is used most now") }
                    }
                    if appearance.settings.temperature { Toggle("Show the temperature", isOn: appearance.binding(\.temperatureInNotch)) }
                }
            }
            if appearance.showsIsland, appearance.settings.clipboard {
                Section {
                    Picker("Keep the last", selection: appearance.binding(\.clipboardLimit)) {
                        ForEach([10, 20, 50, 100], id: \.self) { Text("\($0) items").tag($0) }
                    }
                } header: {
                    Text("Clipboard")
                } footer: {
                    Footnote("The history stays in memory and is erased when you quit. Passwords that password managers mark as private are skipped.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Preview

struct PreviewSheet: View {
    @EnvironmentObject var model: Model
    @Environment(\.dismiss) private var dismiss
    let preview: Preview
    @State private var tab = 0
    @State private var confirmedDeletes = false

    var body: some View {
        let plan = preview.plan
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: preview.folder.source)).resizable().frame(width: 40, height: 40).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Preview of “\((preview.folder.source as NSString).lastPathComponent)”").font(.headline)
                    Text("Nothing has been copied yet. Backs up to iCloud Drive/\(preview.folder.destinationName).")
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                total("In backup:", "\(plan.totalFiles.formatted()) files, \(bytes(plan.totalBytes))")
                total("To copy:", "\(plan.copies.count.formatted()) files, \(bytes(plan.copyBytes))")
                total("To delete from iCloud Drive:", "\(plan.deletedFileCount.formatted()) files", warn: plan.deletedFileCount > 0)
            }
            Picker("Show", selection: $tab) {
                Text("Folders").tag(0)
                Text("Excluded (\(plan.skipped.count))").tag(1)
                Text("To Delete (\(plan.deletions.count))").tag(2)
                if !plan.issues.isEmpty { Text("Problems (\(plan.issues.count))").tag(3) }
            }
            .pickerStyle(.segmented).labelsHidden()
            List {
                switch tab {
                case 0: ForEach(plan.topFolders, id: \.name) { row($0.name, bytes($0.bytes)) }
                case 1: ForEach(plan.skipped) { row($0.path, $0.reason) }
                case 2: ForEach(plan.deletions, id: \.self) { row($0, "") }
                default: ForEach(plan.issues) { row($0.path, $0.message) }
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            if plan.needsDeleteConfirmation {
                Toggle("Delete \(plan.deletedFileCount.formatted()) files from the backup", isOn: $confirmedDeletes)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Back Up Now") { model.approve(preview) }.keyboardShortcut(.defaultAction)
                    .disabled(plan.needsDeleteConfirmation && !confirmedDeletes)
            }
        }
        .padding(20)
        .frame(width: 600, height: 520)
    }

    private func total(_ title: String, _ value: String, warn: Bool = false) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).foregroundStyle(warn ? .red : .primary).monospacedDigit()
        }
    }

    private func row(_ left: String, _ right: String) -> some View {
        HStack {
            Text(left).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(right).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}
