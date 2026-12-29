import SwiftUI

/// Tinted icon used on the island.
struct IconTile: View {
    let symbol: String
    var color: Color = .accentColor
    var size: CGFloat = 38

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// White symbol on a colored tile, as in the System Settings sidebar.
struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A ring that fills up around an icon.
struct RingIcon: View {
    enum Paint {
        /// Always runs from the first to the second color, however full the ring is.
        case fill(Color, Color)
        /// Each part of the ring has its own color, so the end shows how good or bad the value is.
        case scale([Gradient.Stop])
    }
    let symbol: String
    /// Nil when there is no maximum to compare with; then the icon only has a background.
    var fraction: Double?
    var paint = Paint.fill(.gray, .gray)
    var size: CGFloat = 37
    @State private var shown = 0.0

    private var line: CGFloat { size * 0.095 }
    private var target: Double { min(1, max(0, fraction ?? 0)) }
    private var tint: Color {
        switch paint {
        case .fill(let first, _): return first
        case .scale(let stops): return stops.last { $0.location <= target }?.color ?? .gray
        }
    }
    /// The round start of the line reaches a little before the top, where the gradient ends, so the gradient returns to its first color there.
    private var gradient: Gradient {
        switch paint {
        case .fill(let a, let b):
            return Gradient(stops: [.init(color: a, location: 0), .init(color: b, location: min(0.95, max(0.05, target))), .init(color: b, location: 0.965), .init(color: a, location: 0.97)])
        case .scale(let stops): return Gradient(stops: stops + [.init(color: stops.last?.color ?? .gray, location: 0.965), .init(color: stops.first?.color ?? .gray, location: 0.97)])
        }
    }

    var body: some View {
        ZStack {
            if fraction == nil { Circle().fill(tint.opacity(0.2)) } else {
                Circle().stroke(tint.opacity(0.22), lineWidth: line)
                Circle().trim(from: 0, to: shown).stroke(AngularGradient(gradient: gradient, center: .center), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: symbol).font(.system(size: size * 0.35, weight: .semibold)).foregroundStyle(tint).contentTransition(.symbolEffect(.replace))
        }
        .padding(fraction == nil ? 0 : line / 2).frame(width: size, height: size)
        .accessibilityHidden(true)
        // The rings fill up each time they appear.
        .onAppear { withAnimation(IslandMotion.reduced ? nil : .smooth(duration: 0.9).delay(0.12)) { shown = target } }
        .onChange(of: target) { _, new in withAnimation(IslandMotion.reduced ? nil : .smooth(duration: 0.6)) { shown = new } }
    }
}

/// A value and what it is, beside its drawing.
struct CellText: View {
    let value: String
    var label = ""
    let detail: String
    var opens = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The icon says it too, so the label goes away where there is no room for it.
            ViewThatFits(in: .horizontal) {
                if !label.isEmpty { CellNumber(value: value, label: label) }
                CellNumber(value: value)
            }
            HStack(spacing: 3) {
                Text(detail).font(.system(size: 10.5))
                if opens { Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).accessibilityHidden(true) }
            }
            .foregroundStyle(.white.opacity(0.55))
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }
}

private struct CellNumber: View {
    let value: String
    var label = ""
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).foregroundStyle(.white).contentTransition(.numericText())
            if !label.isEmpty { Text(label).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)) }
        }
    }
}

/// For something with a limit: a ring that shows how full it is. Without a limit the icon only has a background.
struct RingCell: View {
    let symbol: String
    let value: String
    var label = ""
    let detail: String
    var fraction: Double?
    var paint = RingIcon.Paint.fill(.gray, .gray)
    var height = Self.height
    /// A click shows more.
    var opens = false

    static let height: CGFloat = 38

    var body: some View {
        HStack(spacing: 8) {
            RingIcon(symbol: symbol, fraction: fraction, paint: paint, size: height - 1).frame(width: Self.height - 1)
            CellText(value: value, label: label, detail: detail, opens: opens)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A ring that can be clicked. The background is a little larger than the cell, which stays in its column.
struct RingStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Item(configuration: configuration) }

    private struct Item: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label.contentShape(Rectangle())
                .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(configuration.isPressed ? 0.2 : hovering ? 0.11 : 0)).padding(-4) }
                .onHover { hovering = $0 }
                .animation(IslandMotion.reduced ? nil : .easeOut(duration: 0.15), value: hovering)
        }
    }
}

/// For something that is used up over time: a wide bar under its numbers.
struct BarCell: View {
    let value: String, label: String, detail: String
    let fraction: Double
    let colors: [Color]
    /// Where the bar would be if it filled up evenly.
    var mark: Double?
    /// In front of the numbers.
    var logo: NSImage?
    @State private var shown = 0.0

    static let height: CGFloat = 34, bar: CGFloat = 8

    var body: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let logo { Image(nsImage: logo).resizable().frame(width: 15, height: 15).alignmentGuide(.firstTextBaseline) { $0.height - 2 }.accessibilityHidden(true) }
                CellNumber(value: value, label: label)
                // Not at the right edge: there it would read as part of the next bar.
                if !detail.isEmpty { Text("·  " + detail).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.55)) }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 18, maxHeight: 18, alignment: .leading)
            GeometryReader { g in
                let width = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill((colors.first ?? .gray).opacity(0.22))
                    // The gradient belongs to the filled part, and an almost empty bar still has a round end.
                    Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)).frame(width: shown > 0 ? max(Self.bar, width * shown) : 0)
                }
                .overlay(alignment: .leading) {
                    if let mark {
                        Capsule().fill(.white).frame(width: 2.5, height: Self.bar + 5)
                            // Cut out of the bar, so it is clear on both the full and the empty part.
                            .background { Capsule().fill(.black).padding(-1.5) }
                            .offset(x: min(width - 2.5, max(0, width * mark - 1.25)))
                    }
                }
            }
            .frame(height: Self.bar)
        }
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height)
        .accessibilityElement(children: .combine)
        .onAppear { withAnimation(IslandMotion.reduced ? nil : .smooth(duration: 0.9).delay(0.12)) { shown = target } }
        .onChange(of: target) { _, new in withAnimation(IslandMotion.reduced ? nil : .smooth(duration: 0.6)) { shown = new } }
    }

    private var target: Double { min(1, max(0, fraction)) }
}

/// From left to right and from the bottom up, 0...1.
struct GraphLine { let points: [CGPoint], color: Color }

/// For something that changes all the time: the value now, over a graph of the last minutes.
struct GraphTile<Content: View>: View {
    let lines: [GraphLine]
    /// How much of the tile the text takes; the graph has the rest.
    let text: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: GraphRow.height, maxHeight: GraphRow.height, alignment: .leading)
            .background {
                ZStack {
                    ForEach(lines.indices, id: \.self) { i in
                        let line = lines[i]
                        GraphShape(points: line.points, closed: true).fill(LinearGradient(colors: [line.color.opacity(0.45), line.color.opacity(0.06)], startPoint: .top, endPoint: .bottom))
                        GraphShape(points: line.points, closed: false).stroke(line.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                }
                .padding(.top, 6).padding(.bottom, 4)
                // The oldest values fade out.
                .mask { HStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 18); Color.black }.padding(.vertical, -6) }
                .padding(.leading, text)
            }
            .background(.white.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}
enum GraphRow { static let height: CGFloat = 40 }

private struct GraphShape: Shape {
    let points: [CGPoint], closed: Bool

    func path(in r: CGRect) -> Path {
        guard let first = points.first, let last = points.last, points.count > 1 else { return Path() }
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x * r.width, y: r.maxY - min(1, max(0, p.y)) * r.height) }
        var path = Path()
        path.move(to: at(first))
        // Flat at every point: it never swings above or below the real values.
        for (a, b) in zip(points, points.dropFirst()) {
            let from = at(a), to = at(b), middle = (from.x + to.x) / 2
            path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
        }
        if closed {
            path.addLine(to: CGPoint(x: at(last).x, y: r.maxY + 4))
            path.addLine(to: CGPoint(x: at(first).x, y: r.maxY + 4))
            path.closeSubpath()
        }
        return path
    }
}

/// The readings of one group, in the same four columns as the tiles above and below them. Every group starts a line of its own, so each reading is always in the same place.
struct GaugeRow: Layout {
    static let columns = 4, gap: CGFloat = 8, spacing: CGFloat = 10
    var height = RingCell.height

    /// The width of one column.
    static func column(_ width: CGFloat) -> CGFloat { (width - gap * CGFloat(columns - 1)) / CGFloat(columns) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize { CGSize(width: proposal.width ?? 560, height: subviews.isEmpty ? 0 : height) }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        // Two alone stand under the two tiles at the top, with twice the room.
        let step = Self.column(bounds.width) + Self.gap, even = max(1, Self.columns / max(1, subviews.count))
        var column = 0
        for view in subviews {
            let span = view[GaugeSpan.self] ?? even
            view.place(at: CGPoint(x: bounds.minX + CGFloat(column) * step, y: bounds.minY), proposal: ProposedViewSize(width: CGFloat(span) * step - Self.gap, height: height))
            column += span
        }
    }
}
private struct GaugeSpan: LayoutValueKey { static let defaultValue: Int? = nil }
extension View {
    /// How many columns a reading takes.
    func columns(_ count: Int) -> some View { layoutValue(key: GaugeSpan.self, value: count) }
}

/// A row title with a smaller description under it.
struct RowLabel: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) { self.title = title; self.detail = detail }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// Fills a tab of the island that has nothing to show yet, with what can be done about it.
struct IslandPrompt<B: View>: View {
    let symbol: String, title: String, detail: String
    @ViewBuilder let button: () -> B

    init(_ symbol: String, _ title: String, _ detail: String, @ViewBuilder button: @escaping () -> B) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.button = button
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(.white.opacity(0.6)).padding(.bottom, 2)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
            }
            button()
        }
        .padding(.horizontal, 30).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Explanation under a group of settings.
struct Footnote: View {
    let text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The standard Mac list with a field to add and a button to remove.
struct RuleList: View {
    @Binding var text: String
    var locked: [String] = []
    var minRows = 6
    private static let rowHeight: CGFloat = 24
    @State private var selection: Set<String> = []
    @State private var draft = ""

    private var rules: [String] {
        var seen: Set<String> = []
        return text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    private var removable: Set<String> { selection.intersection(rules) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            List(selection: $selection) {
                ForEach(locked, id: \.self) { rule in
                    HStack {
                        Text(rule).monospaced()
                        Spacer()
                        Text("Always excluded").foregroundStyle(.secondary)
                    }
                    .selectionDisabled()
                }
                ForEach(rules, id: \.self) { Text($0).monospaced() }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .environment(\.defaultMinListRowHeight, Self.rowHeight)
            // A form stops its lists from scrolling, so every rule is shown and the page scrolls.
            .frame(height: CGFloat(max(minRows, locked.count + rules.count)) * Self.rowHeight + 2)
            .onDeleteCommand(perform: remove)
            HStack {
                TextField("New rule", text: $draft, prompt: Text("*.mp4, folder-name/, /project/path"))
                    .labelsHidden().textFieldStyle(.roundedBorder).autocorrectionDisabled().onSubmit(add)
                Button("Add", action: add).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Remove", action: remove).disabled(removable.isEmpty)
            }
        }
    }

    private func add() {
        let rule = draft.trimmingCharacters(in: .whitespaces)
        guard !rule.isEmpty else { return }
        if !rules.contains(rule) { text = (rules + [rule]).joined(separator: "\n") }
        draft = ""
        selection = [rule]
    }

    private func remove() {
        let doomed = removable
        guard !doomed.isEmpty else { return }
        text = rules.filter { !doomed.contains($0) }.joined(separator: "\n")
        selection = []
    }
}
