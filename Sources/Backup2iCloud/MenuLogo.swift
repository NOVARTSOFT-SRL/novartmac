import AppKit

/// An activity shown next to the logo in the menu bar.
/// For a new feature: define its drawing here and add it to `StatusController.activities`.
struct StatusActivity {
    let id: String
    let width: CGFloat
    /// Seconds between frames; nil means a still image.
    let interval: Double?
    /// For activities lasting hours: animate briefly, then rest, to save battery.
    var rests = false
    /// Draws into `width` × 18 points. The second parameter is the time in seconds.
    let draw: (_ width: CGFloat, _ time: Double) -> Void

    /// A cloud with a rising arrow, plus the percentage.
    static func backup(progress: Double?) -> StatusActivity {
        StatusActivity(id: "backup", width: progress == nil ? 18 : 48, interval: 1.0 / 15) { _, time in
            let cloud = NSRect(x: 0, y: 3, width: 18, height: 12.5)
            StatusArt.symbol("icloud.fill", in: cloud)
            let phase = (time / 1.1).truncatingRemainder(dividingBy: 1)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: cloud).addClip()
            NSGraphicsContext.current?.compositingOperation = .destinationOut
            let y = cloud.minY - 0.5 + phase * 6
            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 9, y: y)); arrow.line(to: NSPoint(x: 9, y: y + 5.6))
            arrow.move(to: NSPoint(x: 6.6, y: y + 3.3)); arrow.line(to: NSPoint(x: 9, y: y + 5.7)); arrow.line(to: NSPoint(x: 11.4, y: y + 3.3))
            StatusArt.stroke(arrow, width: 1.6, alpha: sin(phase * .pi))
            NSGraphicsContext.restoreGraphicsState()
            if let progress {
                let text = "\(Int(progress * 100))%" as NSString
                text.draw(at: NSPoint(x: 21, y: 2.2), withAttributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.black,
                ])
            }
        }
    }

    static let done = StatusActivity(id: "done", width: 18, interval: nil) { _, _ in
        StatusArt.symbol("checkmark.icloud.fill", in: NSRect(x: 0, y: 3, width: 18, height: 12.5))
    }

    /// A steaming cup of coffee.
    static let awake = StatusActivity(id: "awake", width: 14, interval: 1.0 / 8, rests: true) { _, time in
        let cup = NSBezierPath()
        cup.move(to: NSPoint(x: 0.8, y: 9.6)); cup.line(to: NSPoint(x: 10.2, y: 9.6)); cup.line(to: NSPoint(x: 10.2, y: 6.6))
        cup.curve(to: NSPoint(x: 7, y: 3.2), controlPoint1: NSPoint(x: 10.2, y: 4.6), controlPoint2: NSPoint(x: 9, y: 3.2))
        cup.line(to: NSPoint(x: 4, y: 3.2))
        cup.curve(to: NSPoint(x: 0.8, y: 6.6), controlPoint1: NSPoint(x: 2, y: 3.2), controlPoint2: NSPoint(x: 0.8, y: 4.6))
        cup.close()
        NSColor.black.setFill()
        cup.fill()
        StatusArt.stroke(NSBezierPath(ovalIn: NSRect(x: 8.6, y: 5.2, width: 4.2, height: 3.6)), width: 1.2, alpha: 1)
        let saucer = NSBezierPath()
        saucer.move(to: NSPoint(x: 1.2, y: 1.5)); saucer.line(to: NSPoint(x: 9.8, y: 1.5))
        StatusArt.stroke(saucer, width: 1.2, alpha: 1)
        for (index, x) in [3.6, 7.4].enumerated() {
            let shift = time * 2.2 + Double(index) * 1.6
            let steam = NSBezierPath()
            for step in 0...8 {
                let t = Double(step) / 8
                let point = NSPoint(x: x + sin(shift - t * 4.5) * 0.9, y: 11.4 + t * 5)
                step == 0 ? steam.move(to: point) : steam.line(to: point)
            }
            StatusArt.stroke(steam, width: 1.1, alpha: 0.6 + 0.35 * sin(shift))
        }
    }
}

/// How the NOVARTSOFT logo moves.
enum LogoMotion { case still, working, breathing }

enum StatusArt {
    static let height: CGFloat = 18
    static let logoWidth: CGFloat = 18
    static let gap: CGFloat = 5

    private static let accent = part("menubar-accent")
    private static let ink = part("menubar-ink")

    private static func part(_ name: String) -> NSImage? {
        guard let vector = Bundle.main.url(forResource: name, withExtension: "svg").flatMap(NSImage.init(contentsOf:)) else { return nil }
        return bitmap(size: logoBox.size) { vector.draw(in: NSRect(origin: .zero, size: logoBox.size)) }
    }

    private static let logoBox = NSRect(x: 1.5, y: 1.8, width: 14.5, height: 14.4)

    /// Vector art rasterized once (3x) so every frame is cheap.
    private static func bitmap(size: NSSize, draw: () -> Void) -> NSImage? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width * 3)), pixelsHigh: Int(ceil(size.height * 3)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    static func stroke(_ path: NSBezierPath, width: CGFloat, alpha: Double) {
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        NSColor.black.withAlphaComponent(max(0, min(1, alpha))).setStroke()
        path.stroke()
    }

    static func symbol(_ name: String, in box: NSRect) {
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) else { return }
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: box.midX - size.width / 2, y: box.midY - size.height / 2, width: size.width, height: size.height))
    }

    /// A template image: macOS tints it to match the menu bar.
    static func render(motion: LogoMotion, error: Bool, items: [(activity: StatusActivity, presence: Double)], time: Double) -> NSImage {
        // Smooth entrance: space and size grow together.
        let eased = items.map { (activity: $0.activity, presence: $0.presence * $0.presence * (3 - 2 * $0.presence)) }
        let width = eased.reduce(logoWidth) { $0 + ($1.activity.width + gap) * $1.presence }
        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawLogo(motion, error: error, time: time)
            var x = logoWidth
            for item in eased {
                let w = item.activity.width, p = item.presence
                context.saveGState()
                context.setAlpha(p)
                context.translateBy(x: x + gap * p + w * p / 2, y: height / 2)
                context.scaleBy(x: p, y: p)
                context.translateBy(x: -w / 2, y: -height / 2)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                context.setAlpha(1)
                item.activity.draw(w, time)
                context.endTransparencyLayer()
                context.restoreGState()
                x += (w + gap) * p
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawLogo(_ motion: LogoMotion, error: Bool, time: Double) {
        var shift = 0.0, first = 0.72, second = 1.0
        switch motion {
        case .still: break
        case .working: // the halves move apart and return
            let angle = time / 1.2 * 2 * .pi
            shift = (1 - cos(angle)) * 0.85
            first = 0.8 + 0.2 * sin(angle)
            second = 0.8 - 0.2 * sin(angle)
        case .breathing: // light passes from one half to the other
            let wave = sin(time / 4 * 2 * .pi)
            first = 0.7 + 0.3 * wave
            second = 0.7 - 0.3 * wave
        }
        let box = logoBox
        if let accent, let ink {
            accent.draw(in: box.offsetBy(dx: 0, dy: shift), from: .zero, operation: .sourceOver, fraction: first)
            ink.draw(in: box.offsetBy(dx: 0, dy: -shift), from: .zero, operation: .sourceOver, fraction: second)
        } else { symbol("icloud", in: box) }
        if error, let context = NSGraphicsContext.current {
            let dot = NSRect(x: 11.3, y: 11, width: 6.5, height: 6.5)
            context.compositingOperation = .clear
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.3, dy: -1.3)).fill()
            context.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }
}

/// Produces the frames. Runs only while something moves and stops when the display is off.
@MainActor
final class StatusAnimator {
    var onFrame: (NSImage) -> Void = { _ in }
    private var items: [(activity: StatusActivity, presence: Double, leaving: Bool)] = []
    private var motion = LogoMotion.still
    private var error = false
    private var timer: Timer?
    private var last = 0.0
    private var paused = false
    private var burstStart = 0.0
    /// 4 seconds of animation in every 20.
    private let burst = 4.0, cycle = 20.0

    private var still: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    init() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paused = true; self?.timer?.invalidate() }
        }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.paused = false; self?.tick() }
        }
    }

    func show(_ activities: [StatusActivity], motion: LogoMotion, error: Bool) {
        self.motion = motion
        self.error = error
        var next = activities.map { a in (activity: a, presence: items.first { $0.activity.id == a.id }?.presence ?? 0, leaving: false) }
        for (index, old) in items.enumerated() where !activities.contains(where: { $0.id == old.activity.id }) {
            next.insert((old.activity, old.presence, true), at: min(index, next.count))
        }
        // Any change restarts the animation.
        if next.map(\.activity.id) != items.map(\.activity.id) { burstStart = CACurrentMediaTime() }
        items = next
        tick()
    }

    private func tick() {
        timer?.invalidate()
        guard !paused else { return }
        let now = CACurrentMediaTime()
        let step = still ? 1 : min(now - last, 1.0 / 20) / 0.3
        last = now
        for i in items.indices { items[i].presence = max(0, min(1, items[i].presence + (items[i].leaving ? -step : step))) }
        items.removeAll { $0.leaving && $0.presence == 0 }
        onFrame(StatusArt.render(motion: still ? .still : motion, error: error,
                                 items: items.map { ($0.activity, $0.presence) }, time: still ? 0.55 : now))
        guard !still else { return }
        let moving = items.contains { $0.leaving || $0.presence < 1 }
        guard var interval = moving ? 1.0 / 30 : items.compactMap(\.activity.interval).min() else { return }
        let position = (now - burstStart).truncatingRemainder(dividingBy: cycle)
        if !moving, items.allSatisfy(\.activity.rests), position > burst { interval = cycle - position + 0.01 }
        let t = Timer(timeInterval: interval, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        t.tolerance = interval * 0.15
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}
