// Takes the pictures of README.md from docs/index.html, so both look the same. Run from the project folder:
// swiftc Tools/make-readme-images.swift -o .build/readme-images && .build/readme-images
import AppKit
import WebKit

let docs = URL(fileURLWithPath: "docs", isDirectory: true), out = docs.appendingPathComponent("assets/readme")
/// The signs, in the order of the table on the page.
let signs = ["battery", "usage", "temperature", "backup", "done", "problem", "awake", "meeting", "energy", "missed"]

@MainActor final class Camera: NSObject, WKNavigationDelegate {
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 2400))

    func start() {
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.loadFileURL(docs.appendingPathComponent("index.html"), allowingReadAccessTo: docs)
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        Task {
            do { try await shoot(); exit(0) } catch { print(error); exit(1) }
        }
    }

    private func shoot() async throws {
        _ = try await web.evaluateJavaScript("document.documentElement.style.background = document.body.style.background = 'transparent'; 0")
        // The window has to be as high as the page: what is outside comes out empty.
        if let height = try await web.evaluateJavaScript("document.documentElement.scrollHeight") as? Double { web.setFrameSize(NSSize(width: 1000, height: height)) }
        try await Task.sleep(for: .milliseconds(500))
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try await save(".screen", 0, "home", scale: 2)
        guard try await web.evaluateJavaScript("document.querySelectorAll('.sign').length") as? Int == signs.count else { fatalError("The table on the page has other signs than this list") }
        try saveIcon()
        for (i, name) in signs.enumerated() { try await save(".sign", i, "sign-" + name, scale: 3) }
    }

    /// The icon without its margin, and empty below: this keeps the text on GitHub beside it, not under it.
    private func saveIcon() throws {
        let icon = NSImage(contentsOf: docs.appendingPathComponent("assets/icon.png"))!, side = 192.0, margin = 0.102
        try write(width: 192, height: 340, "icon") {
            let full = side / (1 - 2 * margin)
            icon.draw(in: NSRect(x: -full * margin, y: 340 - side - full * margin, width: full, height: full))
        }
    }

    private func save(_ selector: String, _ index: Int, _ name: String, scale: CGFloat) async throws {
        let r = try await web.evaluateJavaScript("(() => { const r = document.querySelectorAll('\(selector)')[\(index)].getBoundingClientRect(); const x = Math.floor(r.left), y = Math.floor(r.top); return [x, y, Math.ceil(r.right) - x, Math.ceil(r.bottom) - y] })()") as! [Double]
        let shot = WKSnapshotConfiguration()
        shot.rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        shot.snapshotWidth = NSNumber(value: r[2] * scale)
        let image = try await web.takeSnapshot(configuration: shot), width = Int((r[2] * scale).rounded()), height = Int((r[3] * scale).rounded())
        try write(width: width, height: height, name) { image.draw(in: NSRect(x: 0, y: 0, width: width, height: height)) }
        print("\(name).png  \(Int(r[2].rounded())) × \(Int(r[3].rounded()))")
    }

    /// The same size in pixels on every display.
    private func write(width: Int, height: Int, _ name: String, draw: () -> Void) throws {
        let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: map)
        NSGraphicsContext.current?.imageInterpolation = .high
        draw()
        try map.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png"))
    }
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let camera = Camera()
    camera.start()
    NSApp.run()
}
