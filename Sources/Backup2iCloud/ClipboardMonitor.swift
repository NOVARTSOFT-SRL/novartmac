import AppKit
import SwiftUI
import SyncEngine

/// Clipboard history for the island. Nothing is written to disk or sent anywhere.
@MainActor
final class ClipboardMonitor: ObservableObject {
    enum Access { case allowed, notAsked, needsSettings }

    @Published private(set) var history = ClipHistory(limit: 20)
    /// Something was just copied. `answer`: with the keyboard from the list, so the message shows even when messages are off.
    var onCopy: (_ item: ClipItem, _ answer: Bool) -> Void = { _, _ in }
    /// The row chosen with the arrow keys.
    @Published private(set) var selected: UUID?
    /// The history item that is on the clipboard now.
    @Published private(set) var current: UUID?
    var currentItem: ClipItem? { history.items.first { $0.id == current } }
    /// Something is on the clipboard that must not be looked at, like a password.
    @Published private(set) var isSecret = false
    /// There is something to show on the home page.
    var hasContents: Bool { isSecret || currentItem != nil }
    @Published private(set) var access = Access.notAsked
    private(set) var enabled = false
    private let board: NSPasteboard
    private let isTest: Bool
    private var timer: Timer?
    private var seen = -1
    /// Set when macOS returned the contents without asking, on systems that don't enforce the permission.
    private static let openKey = "clipboardReadsWithoutAsking"

    init() {
        // Tests use their own pasteboard, never the user's.
        isTest = Paths.env["B2I_PASTEBOARD"] != nil
        board = Paths.env["B2I_PASTEBOARD"].map { NSPasteboard(name: .init($0)) } ?? .general
        refreshAccess()
    }

    func configure(enabled: Bool, limit: Int) {
        if history.limit != limit { history.limit = limit }
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        timer?.invalidate()
        timer = nil
        guard enabled else { return clear() }
        seen = -1
        // macOS has no notification for the clipboard; comparing one number twice a second costs almost nothing.
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refreshAccess() {
        let new: Access
        if isTest { new = .allowed } else if #available(macOS 15.4, *) {
            switch board.accessBehavior {
            case .alwaysAllow: new = .allowed
            case .default: new = UserDefaults.standard.bool(forKey: Self.openKey) ? .allowed : .notAsked
            default: new = .needsSettings
            }
        } else { new = .allowed }
        if new != access { access = new }
    }

    /// Reads once, which makes macOS ask and lists the app in System Settings.
    func requestAccess() {
        let readable = ClipItem.read(board, source: nil)
        if #available(macOS 15.4, *), board.accessBehavior == .default, readable != nil { UserDefaults.standard.set(true, forKey: Self.openKey) }
        refreshAccess()
        if access == .notAsked { access = .needsSettings }
        if access == .allowed { seen = -1 }
    }

    func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Pasteboard")!)
    }

    private func check() {
        let count = board.changeCount
        guard count != seen else { return }
        refreshAccess()
        // Without permission every reading would show a system question.
        guard access == .allowed else { return }
        let first = seen == -1
        seen = count
        let secret = ClipItem.isSecret(board)
        if secret != isSecret { isSecret = secret }
        guard let item = ClipItem.read(board, source: first ? nil : NSWorkspace.shared.frontmostApplication) else {
            current = nil
            return
        }
        history.add(item)
        current = item.id
        if !first { onCopy(item, false) }
    }

    /// Puts text on the clipboard, for example a color written in another way.
    func copy(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    func copy(_ item: ClipItem, confirm: Bool = false) {
        item.write(to: board)
        seen = board.changeCount
        history.moveToTop(item.id)
        current = item.id
        isSecret = false
        if confirm { onCopy(item, true) }
    }
    enum Selection { case none, first, next, previous }
    var selectedItem: ClipItem? { history.items.first { $0.id == selected } }
    func select(_ move: Selection) {
        let items = history.items, i = items.firstIndex { $0.id == selected } ?? 0
        switch move {
        case .none: selected = nil
        case .first: selected = items.first?.id
        case .next: selected = items.isEmpty ? nil : items[min(i + 1, items.count - 1)].id
        case .previous: selected = items.isEmpty ? nil : items[max(i - 1, 0)].id
        }
    }
    func remove(_ item: ClipItem) { history.remove(item.id) }
    func clear() {
        history.clear()
        current = nil
        isSecret = false
    }
}

// MARK: - Views

/// Thumbnail, file icon or a symbol for the kind of contents.
struct ClipIcon: View {
    let item: ClipItem
    var size: CGFloat = 30

    var body: some View {
        Group {
            if let image = item.thumbnail {
                Image(nsImage: image).resizable().aspectRatio(contentMode: item.kind == .files ? .fit : .fill)
                    .frame(width: size, height: size).background(.white.opacity(item.kind == .image ? 0.9 : 0)) // for transparent images
            } else if let color = item.color {
                Color(red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
                    .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(.white.opacity(0.25)))
            } else {
                Image(systemName: item.kind == .link ? "link" : "text.alignleft")
                    .font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: size, height: size).background(.white.opacity(0.1))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// On the home page: what is on the clipboard now. The tab has the rest.
struct ClipTile: View {
    @EnvironmentObject var clipboard: ClipboardMonitor
    let open: () -> Void
    static let height: CGFloat = 46

    var body: some View {
        let item = clipboard.currentItem
        Button(action: open) {
            HStack(spacing: 10) {
                if let item { ClipIcon(item: item, size: 32) } else {
                    Image(systemName: "lock.fill").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white.opacity(0.75)).frame(width: 32, height: 32).background(.white.opacity(0.14), in: Circle())
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(item?.title ?? "Private content").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text((["On the clipboard"] + (item.map { [$0.source, $0.detail].compactMap { $0 } } ?? ["Not shown, because it may be a password"])).joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).monospacedDigit()
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.4)).accessibilityHidden(true)
            }
            .padding(.leading, 10).padding(.trailing, 14).frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(item?.id).transition(.opacity)
        }
        .buttonStyle(TileStyle(tint: nil)).frame(height: Self.height)
        .animation(IslandMotion.reduced ? nil : .snappy(duration: 0.25), value: item?.id)
        // More of a long text than fits on the line.
        .help(item?.text.map { String($0.prefix(600)) } ?? item?.files.map(\.path).joined(separator: "\n") ?? "")
        .accessibilityHint("Opens the clipboard history")
    }
}

/// The Clipboard tab of the island.
struct ClipboardList: View {
    @EnvironmentObject var clipboard: ClipboardMonitor

    var body: some View {
        switch clipboard.access {
        case .allowed: list
        case .notAsked:
            IslandPrompt("doc.on.clipboard", "See What You Copied", "macOS asks for your permission. The history stays in memory and is erased when you quit.") {
                Button("Allow Access…") { clipboard.requestAccess() }
            }
        case .needsSettings:
            IslandPrompt("hand.raised.fill", "One More Step", "In System Settings, set NovartMac to Allow under Paste from Other Apps.") {
                Button("Open System Settings") { clipboard.openSettings() }
            }
        }
    }

    @ViewBuilder private var list: some View {
        if clipboard.history.items.isEmpty {
            IslandPrompt("doc.on.clipboard", "Nothing Copied Yet", "What you copy appears here.") {}
        } else {
            VStack(spacing: 6) {
                HStack {
                    Text(clipboard.selected != nil ? "↑ ↓ to choose, Return to copy" : "Last \(clipboard.history.items.count) copied").foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Button("Clear") { clipboard.clear() }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.7))
                }
                .font(.system(size: 11, weight: .medium)).padding(.horizontal, 8)
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(clipboard.history.items) { item in
                                ClipRow(item: item).transition(.opacity)
                            }
                        }
                        .padding(.bottom, 14) // the last row stays above the fade
                    }
                    .onChange(of: clipboard.selected) { _, id in
                        if let id { withAnimation(.snappy(duration: 0.2)) { scroll.scrollTo(id, anchor: .center) } }
                    }
                }
                .scrollIndicators(.never)
                // Rows fade out at the bottom edge instead of being cut.
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.9), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            }
        }
    }
}

private struct ClipRow: View {
    @EnvironmentObject var clipboard: ClipboardMonitor
    let item: ClipItem
    @State private var hovering = false

    var body: some View {
        let isCurrent = clipboard.current == item.id
        HStack(spacing: 10) {
            ClipIcon(item: item)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                HStack(spacing: 4) {
                    if let icon = item.sourceIcon { Image(nsImage: icon).resizable().frame(width: 12, height: 12) }
                    Text([item.source, item.detail].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Button { withAnimation(.snappy(duration: 0.25)) { clipboard.remove(item) } } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6)).help("Remove").accessibilityLabel("Remove")
            }
            if isCurrent {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.green)
                    .transition(.scale.combined(with: .opacity)).help("On the clipboard now").accessibilityLabel("On the clipboard now")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(.white.opacity(clipboard.selected == item.id ? 0.2 : hovering ? 0.12 : isCurrent ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { withAnimation(.snappy(duration: 0.3)) { clipboard.copy(item) } }
        .help("Click to copy again")
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
    }
}
