import AppKit
import AppSound
import CoreAudio
import XCTest
@testable import SyncEngine

final class SyncTests: XCTestCase {
    var base = "", src = "", cloud = "", state = ""
    let fm = FileManager.default

    override func setUpWithError() throws {
        base = NSTemporaryDirectory() + "b2i-" + UUID().uuidString
        src = base + "/Projects"; cloud = base + "/Cloud"; state = base + "/state"
        for d in [src, cloud, state] { try fm.createDirectory(atPath: d, withIntermediateDirectories: true) }
    }
    override func tearDown() { try? fm.removeItem(atPath: base) }

    func put(_ rel: String, _ text: String = "x", in root: String? = nil) throws {
        let p = (root ?? src) + "/" + rel
        try fm.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: p, atomically: true, encoding: .utf8)
    }
    func job(_ lines: [String] = RuleSet.defaults, max: Int64? = nil) -> SyncJob {
        SyncJob(id: "t", source: src, cloudRoot: cloud, destinationName: "Backup/Projects", stateDirectory: state,
                rules: RuleSet(lines: lines, maxFileSize: max))
    }
    @discardableResult func sync(_ j: SyncJob, mass: Bool = false) throws -> SyncResult {
        try Syncer.run(j, plan: Syncer.plan(j), allowMassDeletion: mass)
    }
    func backed(_ rel: String) -> Bool { fm.fileExists(atPath: cloud + "/Backup/Projects/" + rel) }

    func testExcludesGitAlwaysAndKeepsEnv() throws {
        try put("a/.git/HEAD"); try put("wt/.git", "gitdir: x"); try put("a/.env"); try put("a/.gitignore")
        try put("a/node_modules/m/i.js"); try put("a/main.js")
        try sync(job(RuleSet.defaults + ["!.git"]))
        XCTAssertFalse(backed("a/.git")); XCTAssertFalse(backed("wt/.git")); XCTAssertFalse(backed("a/node_modules"))
        XCTAssertTrue(backed("a/.env")); XCTAssertTrue(backed("a/.gitignore")); XCTAssertTrue(backed("a/main.js"))
    }

    func testDockerData() throws {
        try put("p/source/docker-compose.yml", """
        services:
          db:
            volumes:
              - ../data/mosquitto/data:/mosquitto/data
              - "./ch:/var/lib/clickhouse"
              - ./conf:/var/lib/conf:ro
              - ./:/var/www/app
              - ../:/var/lib/all
              - ./logs:/var/www/app/logs
              - type: bind
                source: ./long
                target: /var/lib/long
        """)
        for f in ["p/data/mosquitto/data/m.db", "p/source/ch/x", "p/source/long/x", "p/source/conf/c", "p/source/logs/l",
                  "p/source/app.js", "q/data/db/ibdata1", "q/data/db/t.ibd", "q/data/seed.sql"] { try put(f) }
        try sync(job())
        for f in ["p/data/mosquitto/data", "p/source/ch", "p/source/long", "q/data/db"] { XCTAssertFalse(backed(f), f) }
        for f in ["p/source/conf/c", "p/source/logs/l", "p/source/app.js", "q/data/seed.sql"] { XCTAssertTrue(backed(f), f) }
    }

    func testPatterns() throws {
        try put("a/v.MP4"); try put("plex/media/x"); try put("b/plex/media/x"); try put("keep.log"); try put("a/z.log")
        try put("big", String(repeating: "x", count: 5000)); try put("ok")
        try sync(job(["*.mp4", "/plex/media", "*.log", "!keep.log"], max: 1000))
        for f in ["a/v.MP4", "plex/media", "a/z.log", "big"] { XCTAssertFalse(backed(f), f) }
        for f in ["b/plex/media/x", "keep.log", "ok"] { XCTAssertTrue(backed(f), f) }
    }

    func testPlanWritesNothing() throws {
        try put("a")
        _ = try Syncer.plan(job())
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: cloud), [])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: state), [])
    }

    func testSecondRunIsEmptyEvenIfCloudChangesDates() throws {
        try put("a/b"); try put("ț/ă.txt"); try fm.createSymbolicLink(atPath: src + "/l", withDestinationPath: "a/b")
        try fm.createSymbolicLink(atPath: src + "/broken", withDestinationPath: "/nope")
        try sync(job())
        XCTAssertTrue(try Syncer.plan(job()).isEmpty)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000)], ofItemAtPath: cloud + "/Backup/Projects/a/b")
        XCTAssertTrue(try Syncer.plan(job()).isEmpty)
        try put("a/b", "y") // aceeași dimensiune, dată nouă
        XCTAssertEqual(try Syncer.plan(job()).copies, ["a/b"])
    }

    func testDeletesTypeChangesAndRenames() throws {
        try put("a/x"); try put("b/c/d"); try put("t"); try put("Case")
        try sync(job())
        try fm.removeItem(atPath: src + "/b"); try fm.removeItem(atPath: src + "/t"); try put("t/inside")
        try fm.moveItem(atPath: src + "/Case", toPath: src + "/case")
        try sync(job())
        XCTAssertFalse(backed("b")); XCTAssertTrue(backed("t/inside"))
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: cloud + "/Backup/Projects").contains("case"))
        XCTAssertTrue(try Syncer.plan(job()).isEmpty)
    }

    func testMassDeletionNeedsConfirmation() throws {
        for i in 0..<60 { try put("d/\(i)") }
        try put("keep"); try sync(job())
        try fm.removeItem(atPath: src + "/d")
        XCTAssertThrowsError(try sync(job())); XCTAssertTrue(backed("d/1"))
        try sync(job(), mass: true); XCTAssertFalse(backed("d"))
    }

    func testEmptyOrMissingSourceNeverDeletes() throws {
        try put("a"); try sync(job())
        try fm.removeItem(atPath: src + "/a"); XCTAssertThrowsError(try Syncer.plan(job()))
        try fm.removeItem(atPath: src); XCTAssertThrowsError(try Syncer.plan(job()))
        XCTAssertTrue(backed("a"))
    }

    func testUnreadableFolderKeepsBackup() throws {
        try put("s/x"); try put("a"); try sync(job())
        chmod(src + "/s", 0); defer { chmod(src + "/s", 0o755) }
        let r = try sync(job())
        XCTAssertFalse(r.issues.isEmpty)
        XCTAssertTrue(backed("s/x"))
    }

    func testRefusesForeignOrNestedDestination() throws {
        try put("a"); try put("Backup/Projects/theirs", in: cloud)
        XCTAssertThrowsError(try Syncer.plan(job()))
        XCTAssertThrowsError(try Syncer.plan(SyncJob(id: "t", source: src, cloudRoot: src, destinationName: "z", stateDirectory: state, rules: RuleSet(lines: []))))
        XCTAssertThrowsError(try Syncer.plan(SyncJob(id: "t", source: src, cloudRoot: cloud, destinationName: "../z", stateDirectory: state, rules: RuleSet(lines: []))))
    }

    func testCopyIsCloneWithoutExtraSpace() throws {
        func free() -> Int64 { var s = statfs(); statfs(base, &s); return Int64(s.f_bavail) * Int64(s.f_bsize) }
        let size = 600_000_000
        var data = Data(count: size)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, size) }
        try data.write(to: URL(fileURLWithPath: src + "/big")); sync_()
        let before = free()
        try sync(job()); sync_()
        XCTAssertLessThan(before - free(), Int64(size / 2))
    }
    private func sync_() { Darwin.sync(); usleep(1_500_000) }

    func testSchedule() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Bucharest")!
        func d(_ day: Int, _ h: Int) -> Date { c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h))! }
        func run(_ ok: Date?, _ tried: Date?, _ now: Date) -> Bool {
            Schedule.shouldRun(hour: 20, minute: 0, lastSuccess: ok, lastAttempt: tried, now: now, calendar: c)
        }
        XCTAssertFalse(run(d(27, 20), d(27, 20), d(28, 10)))
        XCTAssertTrue(run(d(27, 20), d(27, 20), d(28, 21)))
        XCTAssertTrue(run(d(26, 20), d(26, 20), d(28, 9)))   // ratat ieri, recuperat dimineața
        XCTAssertFalse(run(d(26, 20), d(28, 20), d(28, 20))) // tocmai a eșuat
        XCTAssertTrue(run(d(26, 20), d(28, 20), d(28, 22)))
    }

    func testAwakePolicy() {
        let now = Date()
        func f(_ end: Date?, _ battery: Int?, _ onBattery: Bool, _ limit: Int?, _ lid: Bool, _ hot: Bool) -> AwakeStop? {
            AwakePolicy.stopReason(end: end, now: now, battery: battery, onBattery: onBattery, batteryLimit: limit, lidMode: lid, hot: hot)
        }
        XCTAssertNil(f(nil, 80, true, 20, true, false))
        XCTAssertNil(f(now.addingTimeInterval(1), 80, true, 20, false, false))
        XCTAssertEqual(f(now, 80, true, 20, false, false), .timeUp)
        XCTAssertEqual(f(nil, 20, true, 20, false, false), .lowBattery)
        XCTAssertNil(f(nil, 10, false, 20, false, false)) // la priză
        XCTAssertNil(f(nil, 10, true, nil, false, false)) // limită dezactivată
        XCTAssertEqual(f(nil, 80, false, 20, true, true), .tooHot)
        XCTAssertNil(f(nil, 80, false, 20, false, true))
    }

    func testClaudeUsage() throws {
        let rows = #"[{"kind":"session","percent":2.6,"resets_at":"2026-12-28T13:30:00+00:00","scope":null},{"kind":"weekly_all","percent":98,"resets_at":"2026-12-29T13:00:00.123+00:00"},{"kind":"weekly_scoped","percent":0,"resets_at":null,"scope":{"model":{"display_name":"Fable"},"surface":null}}]"#
        let saved = try XCTUnwrap(ClaudeUsage.saved(in: Data(#"{"other":1,"cachedUsageUtilization":{"fetchedAtMs":1798463501000,"utilization":{"limits":\#(rows)}}}"#.utf8)))
        XCTAssertEqual(saved.limits.map(\.title), ["Current Session", "This Week", "This Week, Fable"])
        XCTAssertEqual(saved.limits[1].used, 0.98)
        XCTAssertNotNil(saved.limits[1].resets)
        let now = Date(timeIntervalSince1970: 1798465183) // 13:39 UTC, after the session reset
        XCTAssertEqual(saved.limits[0].current(at: now).used, 0)
        XCTAssertEqual(saved.limits[1].current(at: now), saved.limits[1])
        let stream = "{\"type\":\"system\"}\n{\"type\":\"assistant\",\"usage_report\":{\"rate_limits\":{\"limits\":\(rows)}}}\nnot json\n"
        XCTAssertEqual(ClaudeUsage.report(in: Data(stream.utf8), now: now)?.limits, saved.limits)
        XCTAssertNil(ClaudeUsage.report(in: Data("{\"usage_report\":{\"rate_limits\":null}}".utf8), now: now))
        XCTAssertNil(ClaudeUsage.saved(in: Data("{}".utf8)))
        func left(_ s: Double) -> String { ClaudeUsage.remaining(until: now + s, from: now) }
        XCTAssertEqual([left(20), left(3600), left(10_080), left(86_400), left(273_600)], ["1 min", "1 h", "2 h 48 min", "1 day", "3 days 4 h"])
    }

    func testClipboardHistory() throws {
        // Private pasteboards: the user's clipboard is never touched.
        let board = NSPasteboard.withUniqueName(), copy = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); copy.releaseGlobally() }
        func put(_ text: String, marker: String? = nil) {
            board.clearContents()
            board.setString(text, forType: .string)
            if let marker { board.setString("", forType: .init(marker)) }
        }
        var history = ClipHistory(limit: 3)
        func read() throws -> ClipItem { try XCTUnwrap(ClipItem.read(board, source: nil)) }
        for text in ["one", "https://novartsoft.com/a", "two\n  lines", "one"] { put(text); history.add(try read()) }
        XCTAssertEqual(history.items.map(\.title), ["one", "two lines", "https://novartsoft.com/a"])
        XCTAssertEqual(history.items.map(\.kind), [.text, .text, .link])
        put("four"); history.add(try read())
        XCTAssertEqual(history.items.map(\.title), ["four", "one", "two lines"])

        history.items[2].write(to: copy)
        XCTAssertEqual(copy.string(forType: .string), "two\n  lines")
        history.moveToTop(history.items[2].id)
        XCTAssertEqual(history.items.first?.title, "two lines")
        history.limit = 1
        XCTAssertEqual(history.items.count, 1)

        XCTAssertFalse(ClipItem.isSecret(board))
        put("secret", marker: "org.nspasteboard.ConcealedType")
        XCTAssertNil(ClipItem.read(board, source: nil))
        XCTAssertTrue(ClipItem.isSecret(board))
        board.clearContents()
        XCTAssertFalse(ClipItem.isSecret(board))
        XCTAssertNil(ClipItem.read(board, source: nil))
        put(String(repeating: "x", count: 100))
        XCTAssertNil(ClipItem.read(board, source: nil, maxSize: 50))

        board.clearContents()
        board.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL, URL(fileURLWithPath: "/etc/shells") as NSURL])
        let files = try read()
        XCTAssertEqual(files.kind, .files)
        XCTAssertEqual(files.title, "hosts and 1 more")

        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.clearContents()
        board.setData(image.representation(using: .png, properties: [:])!, forType: .png)
        let picture = try read()
        XCTAssertEqual(picture.kind, .image)
        XCTAssertEqual(picture.detail, "40 × 20")
        XCTAssertNotNil(picture.thumbnail)
    }

    func testShortcut() throws {
        let k = Shortcut(key: 40, [.command, .control, .option, .capsLock])
        XCTAssertEqual(k.symbols.dropLast(), ["⌃", "⌥", "⌘"])
        XCTAssertTrue(k.isUsable)
        XCTAssertEqual(k.menuKey, k.symbols.last?.lowercased())
        XCTAssertFalse(Shortcut(key: 40, []).isUsable)
        XCTAssertFalse(Shortcut(key: 40, .shift).isUsable)
        let f5 = Shortcut(key: 96, [])
        XCTAssertTrue(f5.isUsable)
        XCTAssertEqual(f5.symbols, ["F5"])
        XCTAssertNil(f5.menuKey)
        // A removed shortcut (null) must survive saving.
        let saved: [String: Shortcut?] = ["awake": nil, "backup": f5]
        let back = try JSONDecoder().decode([String: Shortcut?].self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(back, saved)
        XCTAssertEqual(back.count, 2)
    }

    func testBatteryVerdicts() throws {
        // Real properties of a MacBook Pro on battery, 61 Wh.
        var p: [String: Any] = ["BatteryInstalled": true, "CurrentCapacity": 32, "MaxCapacity": 100, "Voltage": 11263, "InstantAmperage": -788, "ExternalConnected": false,
                                "IsCharging": false, "FullyCharged": false, "CycleCount": 279, "DesignCycleCount9C": 1000, "AvgTimeToEmpty": 139, "AvgTimeToFull": 65535, "UpdateTime": 1000,
                                "AdapterDetails": ["FamilyCode": 0], "BatteryData": ["AppleRawMaxCapacity": 5384], "PowerTelemetryData": ["SystemLoad": 10221, "SystemPowerIn": 0]]
        let away = try XCTUnwrap(BatteryReading(p))
        XCTAssertEqual(away.verdict(pluggedSince: nil), .onBattery)
        XCTAssertEqual(away.batteryWatts, -8.875, accuracy: 0.01)
        XCTAssertEqual(away.capacity, 60.6, accuracy: 0.1)
        XCTAssertEqual(away.minutes, 139)
        XCTAssertNil(away.adapterWatts)
        XCTAssertNil(away.inputWatts)

        p["ExternalConnected"] = true
        p["AdapterDetails"] = ["Watts": 70]
        p["PowerTelemetryData"] = ["SystemLoad": 10221, "SystemPowerIn": 52_000]
        func verdict(_ milliamps: Int, _ percent: Int = 32, charging: Bool = true, full: Bool = false) -> BatteryReading.Verdict {
            p["InstantAmperage"] = milliamps; p["CurrentCapacity"] = percent; p["IsCharging"] = charging; p["FullyCharged"] = full
            return BatteryReading(p)!.verdict(pluggedSince: Date(timeIntervalSince1970: 500))
        }
        XCTAssertEqual(verdict(3500), .fast)          // 39 W
        XCTAssertEqual(verdict(1500), .normal)        // 17 W
        XCTAssertEqual(verdict(500), .slow)           // 6 W
        XCTAssertEqual(verdict(500, 88), .nearFull)
        XCTAssertEqual(verdict(0, charging: false), .resting)
        XCTAssertEqual(verdict(-600, charging: false), .tooWeak)
        XCTAssertEqual(verdict(0, 100, charging: false, full: true), .full)
        XCTAssertEqual(BatteryReading(p)?.adapterWatts, 70)
        XCTAssertEqual(BatteryReading(p)?.inputWatts, 52)
        // Old numbers from before plugging in are not judged.
        p["FullyCharged"] = false; p["InstantAmperage"] = -788
        XCTAssertEqual(BatteryReading(p)?.verdict(pluggedSince: Date(timeIntervalSince1970: 1000)), .measuring)
        XCTAssertEqual(BatteryReading(p)?.verdict(pluggedSince: Date(timeIntervalSince1970: 990)), .measuring) // the first seconds
        XCTAssertNil(BatteryReading(["BatteryInstalled": false]))
    }

    func testEnergyWatch() {
        var w = EnergyWatch(threshold: 3, needed: 3, quiet: 3600)
        let t = Date(timeIntervalSince1970: 0)
        XCTAssertNil(w.check(["A": 9], now: t))
        XCTAssertNil(w.check(["A": 9], now: t))
        XCTAssertNil(w.check(["A": 1], now: t)) // a short burst starts over
        XCTAssertNil(w.check(["A": 5, "B": 4], now: t))
        XCTAssertNil(w.check(["A": 5, "B": 4], now: t))
        XCTAssertEqual(w.check(["A": 5, "B": 4], now: t), "A")
        XCTAssertNil(w.check(["A": 5], now: t + 60))
        XCTAssertEqual(w.active, "A")
        XCTAssertNil(w.check([:], now: t + 120))
        XCTAssertNil(w.active)
        for i in 0..<5 { XCTAssertNil(w.check(["A": 5], now: t + 200 + Double(i) * 60)) } // quiet for an hour
        XCTAssertEqual(w.check(["A": 5], now: t + 4000), "A")
    }

    func testEnergySampler() {
        XCTAssertEqual(EnergySampler.app("/Applications/X.app/Contents/Frameworks/X Helper.app/Contents/MacOS/X Helper"), "/Applications/X.app")
        XCTAssertEqual(EnergySampler.app("/usr/bin/yes"), "/usr/bin/yes")
        var s = EnergySampler()
        XCTAssertTrue(s.sample().isEmpty)
        let end = Date() + 1.2
        var x = 1.0
        while Date() < end { x = (x * 1.000001).squareRoot() + 1 }
        let usage = s.sample()
        XCTAssertGreaterThan(usage.values.reduce(0, +), 0.1, "busy work must show up \(x)")
        XCTAssertLessThan(usage.values.reduce(0, +), 200)
    }

    private struct Note: Notice { var id = UUID(), key = UUID().uuidString, stays = false, quiet = false, date = Date() }

    func testNoticeQueue() {
        var q = NoticeQueue<Note>(limit: 3)
        let first = Note(key: "a"), problem = Note(key: "db", stays: true), copied = Note(quiet: true)
        // Someone is there: it goes away for good.
        q.post(first, visible: true, seen: true); XCTAssertEqual(q.current?.id, first.id)
        q.end(seen: true); XCTAssertNil(q.current); XCTAssertTrue(q.waiting.isEmpty)
        // Nobody is there: it waits. An answer never does.
        q.post(first, visible: true, seen: true); q.end(seen: false); XCTAssertNil(q.current); XCTAssertEqual(q.missed.map(\.id), [first.id])
        q.post(copied, visible: true, seen: true); q.end(seen: false); XCTAssertEqual(q.waiting.count, 1)
        // A problem stays, comes back after a short message, and survives a look at the list.
        q.post(problem, visible: false, seen: true); XCTAssertEqual(q.current?.id, problem.id)
        q.post(copied, visible: true, seen: true); XCTAssertEqual(q.current?.id, copied.id)
        q.end(seen: true); XCTAssertEqual(q.current?.id, problem.id)
        q.clearMissed(); XCTAssertEqual(q.waiting.map(\.id), [problem.id])
        // News about the same thing replaces it; solving it removes it.
        let again = Note(key: "db", stays: true)
        q.post(again, visible: true, seen: true); XCTAssertEqual(q.waiting.map(\.id), [again.id])
        q.resolve("db"); XCTAssertNil(q.current)
        // In full screen only problems show; the rest waits, a day at most, and never more than the limit.
        q.post(Note(date: Date().addingTimeInterval(-90000)), visible: false, seen: true); XCTAssertEqual(q.missed.count, 1)
        for _ in 0..<5 { q.post(Note(), visible: false, seen: true) }
        XCTAssertNil(q.current); XCTAssertEqual(q.missed.count, 3)
        q.post(copied, visible: false, seen: true); XCTAssertEqual(q.missed.count, 3)
        q.close(q.missed[0].id); XCTAssertEqual(q.missed.count, 2)
    }

    func testBatteryAndLoadWatch() {
        var b = BatteryWatch()
        func check(_ percent: Int, _ plugged: Bool, _ full: Bool = false) -> BatteryWatch.Event? { b.check(percent: percent, plugged: plugged, full: full) }
        XCTAssertNil(check(19, false)); XCTAssertNil(check(18, false)) // already low at the start
        XCTAssertEqual(check(10, false), .veryLow); XCTAssertNil(check(9, false))
        XCTAssertEqual(check(9, true), .plugged); XCTAssertNil(check(99, true)); XCTAssertEqual(check(100, true, true), .full)
        XCTAssertNil(check(99, true)); XCTAssertNil(check(100, true, true)) // topped up again
        XCTAssertEqual(check(100, false), .unplugged); XCTAssertEqual(check(100, true, true), .plugged); XCTAssertNil(check(100, true, true))
        XCTAssertEqual(check(100, false), .unplugged); XCTAssertNil(check(21, false)); XCTAssertEqual(check(20, false), .low); XCTAssertEqual(check(4, false), .veryLow)
        XCTAssertEqual(check(4, true), .plugged); XCTAssertEqual(check(5, false), .veryLow)

        var w = LoadWatch(needed: 3, quiet: 100)
        let t = Date()
        func load(_ cpu: Double?, _ heat: Double?, _ s: Double) -> LoadWatch.Event? { w.check(cpu: cpu, temperature: heat, now: t.addingTimeInterval(s)) }
        XCTAssertNil(load(1, 60, 0)); XCTAssertNil(load(1, 60, 1)); XCTAssertTrue(w.suspicious); XCTAssertNil(load(0.2, 60, 2)); XCTAssertFalse(w.suspicious) // a burst
        XCTAssertNil(load(0.95, 97, 3)); XCTAssertNil(load(0.95, 97, 4)); XCTAssertEqual(load(0.95, 97, 5), .hot)
        XCTAssertNil(load(0.95, 97, 200)) // the same episode
        XCTAssertNil(load(0, 50, 201)); XCTAssertNil(load(1, nil, 202)); XCTAssertNil(load(1, nil, 203)); XCTAssertEqual(load(1, nil, 204), .busy)
        XCTAssertNil(load(0, 50, 205)); XCTAssertNil(load(1, nil, 206)); XCTAssertNil(load(1, nil, 207)); XCTAssertNil(load(1, nil, 208)) // too soon
    }

    func testLimitWatch() {
        var w = LimitWatch()
        func limit(_ used: Double, _ id: String = "session") -> ClaudeLimit { ClaudeLimit(id: id, title: id, used: used, resets: nil) }
        XCTAssertEqual(w.check([]), []); XCTAssertEqual(w.check([limit(0.85), limit(0.1, "week")]), []) // the starting point
        XCTAssertEqual(w.check([limit(0.9)]), []); XCTAssertEqual(w.check([limit(0.96)]), [.reached(limit(0.96))]); XCTAssertEqual(w.check([limit(1)]), [])
        XCTAssertEqual(w.check([limit(0.05)]), [.reset(limit(0.05))]); XCTAssertEqual(w.check([limit(0.5)]), [])
        XCTAssertEqual(w.check([limit(0.81), limit(0.97, "week")]), [.reached(limit(0.81)), .reached(limit(0.97, "week"))])
        XCTAssertEqual(w.check([limit(0)]), [.reset(limit(0))])
    }

    func testContainerWatch() {
        func line(_ action: String, _ attributes: String = "") -> String { #"{"Type":"container","Action":"\#(action)","Actor":{"ID":"a1","Attributes":{\#(attributes)}},"time":1}"# }
        XCTAssertEqual(ContainerWatch.parse(line("die", #""exitCode":"137","name":"db""#)), .init(action: "die", id: "a1", exitCode: 137))
        XCTAssertNil(ContainerWatch.parse("error during connect")); XCTAssertTrue(ContainerWatch.command.contains("event=health_status"))
        var w = ContainerWatch()
        let t = Date()
        func at(_ s: Double, _ action: String, _ code: Int? = nil, oneOff: Bool = false) -> ContainerWatch.News? { w.handle(.init(action: action, id: "a1", exitCode: code, oneOff: oneOff), now: t.addingTimeInterval(s)) }
        // docker stop
        XCTAssertNil(at(0, "kill")); XCTAssertEqual(at(10, "die", 137), .ended("a1")); XCTAssertEqual(at(11, "start"), .started("a1"))
        // Finished its job, or a one-time job that failed.
        XCTAssertEqual(at(12, "die", 0), .ended("a1")); XCTAssertEqual(at(13, "die", 1, oneOff: true), .ended("a1"))
        // A signal long ago has nothing to do with this crash.
        XCTAssertNil(at(20, "kill")); XCTAssertEqual(at(100, "die", 1), .crashed("a1")); XCTAssertEqual(w.reason("a1"), "exit code 1")
        XCTAssertEqual(at(101, "start"), .started("a1")); XCTAssertNil(at(102, "oom")); XCTAssertEqual(at(103, "die", 137), .crashed("a1")); XCTAssertEqual(w.reason("a1"), "out of memory")
        XCTAssertEqual(w.crashCount("a1", now: t.addingTimeInterval(103)), 2); XCTAssertEqual(w.crashCount("a1", since: t.addingTimeInterval(101), now: t.addingTimeInterval(103)), 1)
        XCTAssertEqual(w.crashCount("a1", now: t.addingTimeInterval(900)), 0)
        XCTAssertEqual(at(904, "health_status: unhealthy"), .unhealthy("a1")); XCTAssertEqual(at(905, "health_status: healthy"), .healthy("a1"))
        XCTAssertEqual(at(906, "destroy"), .removed("a1")); XCTAssertNil(at(907, "exec_start: ping"))
    }

    func testClipColor() {
        XCTAssertEqual(ClipColor("#3366FF")?.rgb, "rgb(51, 102, 255)"); XCTAssertEqual(ClipColor(" #36f ")?.hex, "#3366FF"); XCTAssertEqual(ClipColor("#3366ff80")?.rgb, "rgba(51, 102, 255, 0.5)")
        XCTAssertEqual(ClipColor("rgb(51, 102, 255)")?.hex, "#3366FF"); XCTAssertEqual(ClipColor("rgba(51 102 255 / 50%)")?.hex, "#3366FF80")
        XCTAssertEqual(ClipColor("hsl(225, 100%, 60%)")?.hex, "#3366FF"); XCTAssertEqual(ClipColor("hsl(0deg 0% 100%)")?.hex, "#FFFFFF"); XCTAssertEqual(ClipColor("hsl(120, 100%, 25%)")?.hex, "#008000")
        for text in ["#12", "#ggg", "facade", "#hashtag", "rgb(300, 0, 0)", "rgb(1, 2)", "print(1, 2, 3)", "(1, 2, 3)", ""] { XCTAssertNil(ClipColor(text), text) }
    }

    func testContainerRoles() {
        func role(_ name: String, _ image: String, links: Bool = false) -> DevService.Role {
            var s = DevService(kind: .container, id: name, name: name, detail: image, running: true); s.image = image
            if links { s.links = [.init(title: "x", url: URL(string: "http://localhost")!)] }
            return s.role
        }
        let real = [("wordpress", "wordpress:latest"), ("dbgate", "dbgate/dbgate:latest"), ("phpmyadmin", "phpmyadmin:latest"), ("stirling-pdf", "stirlingtools/stirling-pdf:latest"), ("dashboard", "nginx:alpine"),
                    ("traefik", "traefik:v3.6"), ("portainer", "portainer/portainer-ce:lts"), ("dozzle", "amir20/dozzle:latest"), ("redis", "redis:7-alpine"), ("mysql", "mysql:8.4"), ("mailpit", "axllent/mailpit:latest"), ("it-tools", "corentinth/it-tools:latest")]
        XCTAssertEqual(real.map { role($0.0, $0.1) }, [.website, .data, .data, .documents, .dashboard, .proxy, .docker, .logs, .cache, .database, .mail, .tools])
        XCTAssertEqual(role("db", "postgres:16"), .database); XCTAssertEqual(role("ui", "mongo-express"), .data)
        XCTAssertEqual(role("api", "shop-api"), .other); XCTAssertEqual(role("web", "shop-web", links: true), .website)
    }

    func testDevServices() throws {
        func line(_ id: String, _ state: String, _ name: String, _ image: String, _ status: String, _ labels: String = "", _ ports: String = "") throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: ["ID": id, "State": state, "Names": name, "Image": image, "Status": status, "Labels": labels, "Ports": ports]), as: UTF8.self)
        }
        func compose(_ service: String, _ oneoff: String = "False") -> String { "com.docker.compose.project=shop,com.docker.compose.service=\(service),com.docker.compose.oneoff=\(oneoff)" }
        let text = try [
            line("a1", "running", "shop-db-1", "postgres:16", "Up 2 hours (healthy)", compose("db"), "0.0.0.0:5433->5432/tcp, [::]:5433->5432/tcp"),
            line("a2", "running", "shop-web-1", "shop-web", "Up 2 hours (unhealthy)", compose("web"), "0.0.0.0:3000->3000/tcp, 9000/tcp"),
            line("a3", "exited", "shop-migrate-1", "shop-web", "Exited (0) 2 hours ago", compose("migrate")),
            line("a4", "exited", "shop-web-run-9", "shop-web", "Exited (0)", compose("web", "True")),
            line("a5", "running", "shop-web-run-8", "shop-web", "Up 1 second", compose("web", "True")),
            line("b1", "running", "redis", "redis:7", "Up 1 hour"), line("b2", "running", "scratch", "alpine", "Up 1 hour"),
            line("k1", "running", "k8s_POD_x", "pause", "Up 1 hour"), "broken line",
        ].joined(separator: "\n")
        let list = DevServices.containers(text, temporary: ["b2"])
        XCTAssertEqual(list.map(\.id), ["a1", "a2", "a3", "a5", "b1", "b2"])
        XCTAssertEqual(list.map(\.temporary), [false, false, false, true, false, true])
        XCTAssertEqual(list[0].name, "db"); XCTAssertEqual(list[0].detail, "postgres:16"); XCTAssertEqual(list[1].detail, "Running, but not healthy")
        XCTAssertEqual(list[0].ports.map(\.text), ["5433→5432"]); XCTAssertEqual(list[0].links, []) // a database has no page
        XCTAssertEqual(list[1].links.map(\.url.absoluteString), ["http://localhost:3000"])
        XCTAssertTrue(list[0].matches("POSTGRES")); XCTAssertTrue(list[0].matches("5433")); XCTAssertFalse(list[0].matches("redis"))
        let brew = DevServices.homebrew(Data(#"[{"name":"redis","status":"started"},{"name":"nginx","status":"none"},{"name":"mysql","status":"error"}]"#.utf8))
        XCTAssertEqual(brew.map(\.running), [true, false, false])
        XCTAssertEqual(DevServices.homebrew(Data("oops".utf8)), [])

        let groups = DevServices.groups(list + brew)
        XCTAssertEqual(groups.map(\.name), ["shop", "redis", "scratch", "mysql", "nginx", "redis"])
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count)
        XCTAssertEqual(groups[0].detail, "3 of 4 containers running")
        // The home page: only running containers, no Homebrew, the ones with an address first in their project.
        let now = DevServices.running(groups)
        XCTAssertEqual(Set(now.map(\.id)), ["a1", "a2", "a5", "b1", "b2"]); XCTAssertEqual(now[0].id, "a2"); XCTAssertEqual(now.suffix(2).map(\.id), ["b1", "b2"])
        // Hidden by name: one container, a single container, a whole project.
        XCTAssertEqual(list[0].homeKey, "container/shop/db"); XCTAssertEqual(groups[1].homeKey, "container/redis")
        XCTAssertEqual(DevServices.running(groups, hidden: ["container/shop/db", "container/redis"]).map(\.id), ["a2", "a5", "b2"])
        XCTAssertEqual(DevServices.running(groups, hidden: ["project/shop"]).map(\.id), ["b1", "b2"])

        // Only what runs and can be started again; the finished migration must not run a second time.
        let stopped = StoppedServices(list + brew, docker: true)
        XCTAssertEqual(stopped.containers.map(\.id), ["a1", "a2", "b1"]); XCTAssertEqual(stopped.homebrew, ["redis"])
        XCTAssertEqual(stopped.startCommands, [["compose", "--project-name", "shop", "start", "db", "web"], ["start", "b1"]])
        XCTAssertEqual(try JSONDecoder().decode(StoppedServices.self, from: JSONEncoder().encode(stopped)), stopped)
        XCTAssertTrue(StoppedServices([], docker: false).isEmpty)
    }

    func testTraefikAddresses() {
        func links(_ text: String, _ proxy: String = "") -> [String] { DevServices.traefik(DevServices.labels(text), proxy: DevServices.ports(proxy)).map(\.url.absoluteString) }
        XCTAssertEqual(links("traefik.http.routers.app.rule=Host(`app.localhost`)"), ["http://app.localhost"])
        // Commas inside a value, several hosts, other matchers.
        XCTAssertEqual(links("a=1,traefik.http.routers.x.rule=Host(`a.localhost`, `b.localhost`) || (Host(`c.localhost`) && PathPrefix(`/api`)),z=2"),
                       ["http://a.localhost", "http://b.localhost", "http://c.localhost"])
        XCTAssertEqual(links("traefik.http.routers.x.rule=HostRegexp(`.+`)||HostSNI(`*`),traefik.tcp.routers.db.rule=HostSNI(`db`)"), [])
        XCTAssertEqual(links("traefik.http.routers.s.rule=Host(`s.localhost`),traefik.http.routers.s.tls=true"), ["https://s.localhost"])
        XCTAssertEqual(links("traefik.http.routers.a.rule=Host(`s.localhost`),traefik.http.routers.a.entrypoints=web,traefik.http.routers.b.rule=Host(`s.localhost`),traefik.http.routers.b.entrypoints=websecure"), ["https://s.localhost"])
        // Traefik published on another port.
        XCTAssertEqual(links("traefik.http.routers.app.rule=Host(`app.localhost`)", "0.0.0.0:8000->80/tcp, 0.0.0.0:8080->8080/tcp"), ["http://app.localhost:8000"])
        XCTAssertEqual(links("traefik.http.routers.app.rule=Host(`app.localhost`)", "0.0.0.0:80->80/tcp"), ["http://app.localhost"])
        XCTAssertEqual(links("traefik.enable=false,traefik.http.routers.app.rule=Host(`app.localhost`)"), [])
        XCTAssertEqual(DevServices.ports("0.0.0.0:8000-8002->8000-8002/tcp").map(\.text), ["8000-8002→8000-8002"])
        XCTAssertEqual(DevServices.short("shop-web-2", "shop"), "web-2"); XCTAssertEqual(DevServices.short("custom", "shop"), "custom")
    }

    func testTemperatureAndTopUsage() {
        XCTAssertEqual(ChipTemperature.hottest([44, 45.2, -9201.1, 0]), 45.2)
        XCTAssertNil(ChipTemperature.hottest([-9201.1]))
        XCTAssertTrue(ChipTemperature.isProcessor("PMU tdie5")); XCTAssertFalse(ChipTemperature.isProcessor("gas gauge battery")); XCTAssertFalse(ChipTemperature.isProcessor("NAND CH0 temp"))
        // Real sensors; a Mac without them gives nothing.
        if let now = ChipTemperature.shared.read() { XCTAssertGreaterThan(now, 10); XCTAssertLessThan(now, 125) }
        XCTAssertEqual(TopUsage.pick(cpu: 0.8, memory: 0.7, now: .memory), .cpu)
        XCTAssertEqual(TopUsage.pick(cpu: 0.71, memory: 0.7, now: .memory), .memory) // too close to change
        XCTAssertEqual(TopUsage.pick(cpu: 0.69, memory: 0.7, now: .cpu), .cpu)
        XCTAssertEqual(TopUsage.pick(cpu: 0.2, memory: 0.7, now: .cpu), .memory)
        XCTAssertEqual(TopUsage.pick(cpu: 0.2, memory: 0.7, gpu: 0.71, now: .memory), .memory)
        XCTAssertEqual(TopUsage.pick(cpu: 0.2, memory: 0.7, gpu: 0.95, now: .memory), .gpu)
        XCTAssertEqual(TopUsage.pick(cpu: 0.2, memory: 0.7, now: .gpu), .memory)
    }

    func testSystemRates() {
        let a = SystemCounters(time: 10, cpuBusy: 100, cpuTotal: 1000, received: 1000, sent: 500, diskRead: 0, diskWritten: 900)
        let b = SystemCounters(time: 12, cpuBusy: 150, cpuTotal: 1200, received: 5000, sent: 400, diskRead: 200, diskWritten: 1000)
        let r = SystemRates(from: a, to: b)
        XCTAssertEqual(r.cpu, 0.25); XCTAssertEqual(r.download, 2000); XCTAssertEqual(r.upload, 0) // contor resetat
        XCTAssertEqual(r.diskRead, 100); XCTAssertEqual(r.diskWrite, 50)
        XCTAssertEqual(SystemRates(from: a, to: a), SystemRates())
    }

    func testRealCountersAreSane() {
        let a = SystemCounters.read(); usleep(300_000); let b = SystemCounters.read()
        XCTAssertGreaterThan(b.cpuTotal, a.cpuTotal); XCTAssertGreaterThan(b.received, 0); XCTAssertGreaterThan(b.diskRead, 0)
        let used = SystemStats.memoryUsed()
        XCTAssertGreaterThan(used, 1 << 30); XCTAssertLessThanOrEqual(used, ProcessInfo.processInfo.physicalMemory)
        let swap = SystemStats.swap()
        XCTAssertLessThanOrEqual(swap.used, swap.total)
        // Not every Mac tells, a virtual one for example.
        if let gpu = SystemStats.gpu() { XCTAssertTrue((0...1).contains(gpu)) }
        let disk = SystemStats.diskSpace()
        XCTAssertGreaterThan(disk.free, 0); XCTAssertLessThan(disk.free, disk.total)
    }

    // MARK: Audio

    private static let speakers = AudioDevice(id: "speakers", name: "MacBook Pro Speakers", kind: .builtIn, output: true)
    private static let mic = AudioDevice(id: "mic", name: "MacBook Pro Microphone", kind: .builtIn, input: true)
    private static let pods = AudioDevice(id: "AA-BB:output", name: "AirPods Pro", kind: .bluetooth, output: true)
    private static let podsMic = AudioDevice(id: "AA-BB:input", name: "AirPods Pro", kind: .bluetooth, input: true)

    /// A Mac that does what the planner says, so the tests look at the result and not only at the commands.
    private struct FakeMac {
        var state = AudioState(), planner = ProfilePlanner(), rules: [AudioRule] = [], time = Date(timeIntervalSince1970: 1000), events: [AudioEvent] = []
        init(pods: Bool = true) {
            state.devices = [speakers, mic] + (pods ? [SyncTests.pods, podsMic] : [])
            state.output = "speakers"
            state.input = "mic"
            state.levels = ["speakers": .init(volume: 40, muted: false), "AA-BB:output": .init(volume: 80, muted: false)]
        }
        @discardableResult mutating func look(after seconds: Double = 0.1) -> [ProfilePlanner.Command] {
            time += seconds
            let plan = planner.update(rules, state, now: time)
            events = plan.events
            carryOut(plan.commands)
            return plan.commands
        }
        mutating func carryOut(_ commands: [ProfilePlanner.Command]) {
            for command in commands {
                switch command {
                case .output(let id): state.output = id
                case .input(let id): state.input = id
                case .volume(let volume, let id): state.levels[id]?.volume = volume
                case .mute(let muted, let id): state.levels[id]?.muted = muted
                }
            }
        }
        mutating func use(_ app: String, playing: Bool = true, recording: Bool = false) {
            state.apps.removeAll { $0.id == app }
            state.apps.append(AudioApp(id: app, name: app, playing: playing, recording: recording))
        }
    }
    private static func rule(_ app: String, output: String? = nil, input: String? = nil, volume: Int? = nil, muted: Bool = false) -> AudioRule {
        var rule = AudioRule(id: app, name: app)
        rule.output = output
        rule.input = input
        rule.volume = volume
        rule.muted = muted
        return rule
    }

    func testAudioRuleAppliesAndGoesBack() {
        var mac = FakeMac()
        mac.rules = [Self.rule("music", output: "AA-BB:output", volume: 30)]
        XCTAssertEqual(mac.look(), [])
        mac.use("music")
        // The volume first, so the headphones are never loud for a moment.
        XCTAssertEqual(mac.look(), [.volume(30, on: "AA-BB:output"), .output("AA-BB:output")])
        XCTAssertEqual(mac.events, [.applied(mac.rules[0])])
        XCTAssertEqual(mac.planner.status(mac.rules[0]), .active)
        XCTAssertEqual(mac.look(after: 60), [])
        // Between two songs nothing moves.
        mac.use("music", playing: false)
        XCTAssertEqual(mac.look(after: 1), [])
        XCTAssertTrue(mac.planner.isWaiting)
        mac.use("music")
        XCTAssertEqual(mac.look(after: 2), [])
        XCTAssertFalse(mac.planner.isWaiting)
        mac.use("music", playing: false)
        XCTAssertEqual(mac.look(after: 1), [])
        XCTAssertEqual(mac.look(after: 6), [.output("speakers"), .volume(80, on: "AA-BB:output")])
        XCTAssertEqual(mac.planner.status(mac.rules[0]), .idle)
        XCTAssertEqual(mac.look(), [])
    }

    func testAudioRuleRespectsTheUser() {
        var mac = FakeMac()
        mac.rules = [Self.rule("music", output: "AA-BB:output", volume: 30)]
        mac.use("music")
        mac.look()
        mac.look(after: 10)
        // The user picks the speakers by hand: the rule lets go and its volume doesn't follow.
        mac.state.output = "speakers"
        XCTAssertEqual(mac.look(after: 10), [.volume(80, on: "AA-BB:output")])
        XCTAssertEqual(mac.look(after: 10), [])
        mac.use("music", playing: false)
        XCTAssertEqual(mac.look(after: 10), [])
        XCTAssertEqual(mac.state.output, "speakers")
        XCTAssertEqual(mac.state.levels["speakers"]?.volume, 40)
        // Undo works the same and lasts until the app stops.
        mac.use("music")
        mac.look()
        XCTAssertEqual(mac.state.output, "AA-BB:output")
        mac.planner.skip("music")
        XCTAssertEqual(mac.look(), [.output("speakers"), .volume(80, on: "AA-BB:output")])
        XCTAssertEqual(mac.planner.status(mac.rules[0]), .skipped)
        XCTAssertEqual(mac.look(after: 60), [])
        mac.use("music", playing: false)
        mac.look(after: 6)
        mac.use("music")
        mac.look()
        XCTAssertEqual(mac.state.output, "AA-BB:output")
        // A volume the user changed meanwhile is kept.
        mac.state.levels["AA-BB:output"]?.volume = 55
        mac.use("music", playing: false)
        XCTAssertEqual(mac.look(after: 6), [.output("speakers")])
    }

    func testAudioCallComesBeforeMusic() {
        var mac = FakeMac()
        mac.rules = [Self.rule("music", output: "speakers"), Self.rule("chat", output: "AA-BB:output"), Self.rule("call", output: "AA-BB:output", input: "mic", volume: 50)]
        mac.state.input = "AA-BB:input"
        mac.use("music")
        XCTAssertEqual(mac.look(), [])
        // The short sound of a chat doesn't move the music.
        mac.use("chat")
        XCTAssertEqual(mac.look(), [])
        XCTAssertEqual(mac.planner.status(mac.rules[1]), .waiting("music"))
        mac.use("chat", playing: false)
        mac.use("call", recording: true)
        XCTAssertEqual(mac.look(after: 1), [.volume(50, on: "AA-BB:output"), .output("AA-BB:output"), .input("mic")])
        XCTAssertEqual(mac.planner.status(mac.rules[0]), .waiting("call"))
        // After the call the music goes on where it was.
        mac.use("call", playing: false)
        XCTAssertEqual(mac.look(after: 6), [.output("speakers"), .input("AA-BB:input"), .volume(80, on: "AA-BB:output")])
        XCTAssertEqual(mac.planner.status(mac.rules[0]), .active)
    }

    func testAudioHeadphonesConnectLater() {
        var mac = FakeMac(pods: false)
        mac.rules = [Self.rule("call", output: "AA-BB:output", input: "mic", muted: true)]
        mac.use("call", recording: true)
        // Not connected: nothing else is used instead, except for the mute.
        XCTAssertEqual(mac.look(), [.mute(true, on: "speakers")])
        XCTAssertEqual(mac.events, [.applied(mac.rules[0]), .missing(mac.rules[0], ["AA-BB:output"])])
        mac.state.devices += [Self.pods, Self.podsMic]
        XCTAssertEqual(mac.look(after: 5), [.mute(true, on: "AA-BB:output"), .output("AA-BB:output"), .mute(false, on: "speakers")])
        // macOS gives them the microphone as well; the rule takes it back.
        mac.state.input = "AA-BB:input"
        XCTAssertEqual(mac.look(after: 1), [.input("mic")])
        XCTAssertEqual(mac.look(after: 1), [])
        // Much later it is the user who wants that microphone.
        mac.state.input = "AA-BB:input"
        XCTAssertEqual(mac.look(after: 30), [])
        // Unplugged: macOS chooses, and there is nothing to put back.
        mac.state.devices = [Self.speakers, Self.mic]
        mac.state.output = "speakers"
        mac.state.input = "mic"
        mac.state.levels["AA-BB:output"] = nil
        XCTAssertEqual(mac.look(after: 1), [])
        mac.use("call", playing: false)
        XCTAssertEqual(mac.look(after: 6), [])
    }

    func testAudioRuleChangesWhileItCounts() {
        var mac = FakeMac()
        mac.rules = [Self.rule("music", volume: 20)]
        mac.use("music")
        XCTAssertEqual(mac.look(), [.volume(20, on: "speakers")])
        mac.rules[0].volume = 25
        XCTAssertEqual(mac.look(), [.volume(25, on: "speakers")])
        mac.rules[0].output = "AA-BB:output"
        XCTAssertEqual(mac.look(), [.volume(25, on: "AA-BB:output"), .output("AA-BB:output"), .volume(40, on: "speakers")])
        mac.rules[0].volume = nil
        mac.rules[0].muted = true
        XCTAssertEqual(mac.look(), [.volume(80, on: "AA-BB:output"), .mute(true, on: "AA-BB:output")])
        mac.rules[0].output = nil
        XCTAssertEqual(mac.look(), [.mute(true, on: "speakers"), .output("speakers"), .mute(false, on: "AA-BB:output")])
        // Turned off, or the app quits.
        mac.carryOut(mac.planner.stop(mac.state))
        XCTAssertEqual(mac.state.levels, ["speakers": .init(volume: 40, muted: false), "AA-BB:output": .init(volume: 80, muted: false)])
        XCTAssertEqual(mac.state.output, "speakers")
        XCTAssertNil(mac.planner.active)
        mac.rules[0].on = false
        XCTAssertEqual(mac.look(), [])
    }

    func testAudioCallQualityAndSettings() throws {
        var state = AudioState()
        state.devices = [Self.speakers, Self.mic, Self.pods, Self.podsMic]
        state.output = "AA-BB:output"
        state.input = "mic"
        XCTAssertNil(state.sharedHeadset)
        XCTAssertEqual(state.betterMicrophone, Self.mic)
        state.input = "AA-BB:input"
        XCTAssertEqual(state.sharedHeadset, Self.pods)
        XCTAssertFalse(state.inCallQuality)
        state.listening = ["AA-BB:input"]
        XCTAssertTrue(state.inCallQuality)
        // Two different Bluetooth devices don't share a link.
        state.devices.append(AudioDevice(id: "CC-DD:input", name: "Headset", kind: .bluetooth, input: true))
        XCTAssertNil(state.sharedHeadset(output: "AA-BB:output", input: "CC-DD:input"))
        // Also for headphones that aren't connected.
        XCTAssertNotNil(AudioState().sharedHeadset(output: "AA-BB:output", input: "AA-BB:input", known: state.devices))

        var settings = AudioSettings()
        settings.rules = [Self.rule("music", output: "AA-BB:output", volume: 130)]
        XCTAssertEqual(settings.rules[0].volume, 100)
        XCTAssertTrue(settings.remember([Self.pods]))
        XCTAssertFalse(settings.remember([Self.pods]))
        var renamed = Self.pods
        renamed.name = "Hua’s AirPods"
        XCTAssertTrue(settings.remember([renamed]))
        XCTAssertEqual(settings.devices, [renamed])
        XCTAssertEqual(try JSONDecoder().decode(AudioSettings.self, from: JSONEncoder().encode(settings)), settings)
        // An older or shorter file still opens. Its "volume" was the one of the whole Mac, so it must not make the app silent.
        let short = try JSONDecoder().decode(AudioSettings.self, from: Data(#"{"rules":[{"id":"a.b","appVolume":-5},{"id":"c.d","volume":0,"output":"speakers"}]}"#.utf8))
        XCTAssertEqual(short.rules, [Self.rule("a.b", volume: 0), Self.rule("c.d", output: "speakers")])
    }

    func testAudioRoutes() throws {
        var state = AudioState()
        state.devices = [Self.speakers, Self.mic, Self.pods]
        var app = AudioApp(id: "music", name: "Music", playing: true)
        XCTAssertNil(AudioRoute(app, nil, state)) // nowhere to play
        state.output = "speakers"
        app.processes = [9, 3]
        app.outputs = ["speakers"]
        func route(_ rule: AudioRule?) throws -> AudioRoute { try XCTUnwrap(AudioRoute(app, rule, state)) }
        func check(_ rule: AudioRule?, _ output: String, _ gain: Float, needed: Bool, line: UInt = #line) throws {
            let route = try route(rule)
            XCTAssertEqual(route.output, output, line: line); XCTAssertEqual(route.gain, gain, line: line); XCTAssertEqual(route.needed, needed, line: line)
        }
        XCTAssertEqual(try route(nil).processes, [3, 9])
        // What macOS does by itself is left to macOS.
        try check(nil, "speakers", 1, needed: false)
        try check(Self.rule("music", output: "speakers", volume: 100), "speakers", 1, needed: false)
        try check(Self.rule("music", input: "mic"), "speakers", 1, needed: false)
        try check(Self.rule("music", volume: 50), "speakers", 0.25, needed: true)
        try check(Self.rule("music", output: "AA-BB:output"), "AA-BB:output", 1, needed: true)
        try check(Self.rule("music", volume: 50, muted: true), "speakers", 0, needed: true)
        var off = Self.rule("music", output: "AA-BB:output", volume: 50)
        off.on = false
        try check(off, "speakers", 1, needed: false)
        // Headphones that aren't connected, and a microphone chosen by mistake: the app stays where it is, at its volume.
        try check(Self.rule("music", output: "gone", volume: 50), "speakers", 0.25, needed: true)
        try check(Self.rule("music", output: "gone"), "speakers", 1, needed: false)
        try check(Self.rule("music", output: "mic"), "speakers", 1, needed: false)
        // An app that chose its own output keeps it, unless its rule says something else.
        app.outputs = ["AA-BB:output"]
        try check(Self.rule("music", volume: 50), "AA-BB:output", 0.25, needed: true)
        try check(Self.rule("music", output: "AA-BB:output"), "AA-BB:output", 1, needed: false)
        try check(Self.rule("music", output: "speakers"), "speakers", 1, needed: true)
        // Meeting apps play on a device nobody else can see.
        app.outputs = ["hidden"]
        try check(Self.rule("music", volume: 50), "speakers", 0.25, needed: true)
        app.outputs = []
        app.playing = false
        XCTAssertFalse(try route(Self.rule("music", volume: 50)).playing)
    }

    /// The part that runs on the sound thread: what an app plays, times the gain, on the right channels of the device.
    func testAppSound() {
        /// Interleaved samples and how many channels they have.
        typealias Buffer = (samples: [Float], channels: Int)
        func move(_ sound: AppSoundRef, _ inputs: [Buffer], to channels: [Int], frames: Int) -> [[Float]] {
            func list(_ buffers: [Buffer]) -> UnsafeMutableAudioBufferListPointer {
                let list = AudioBufferList.allocate(maximumBuffers: max(1, buffers.count))
                list.count = buffers.count
                for (i, b) in buffers.enumerated() {
                    let data = UnsafeMutablePointer<Float>.allocate(capacity: b.samples.count)
                    data.initialize(from: b.samples, count: b.samples.count)
                    list[i] = AudioBuffer(mNumberChannels: UInt32(b.channels), mDataByteSize: UInt32(b.samples.count * 4), mData: data)
                }
                return list
            }
            // Something is left in the buffers from before.
            let input = list(inputs), output = list(channels.map { ([Float](repeating: 7, count: $0 * frames), $0) })
            defer { for l in [input, output] { l.forEach { $0.mData?.deallocate() }; l.unsafeMutablePointer.deallocate() } }
            var time = AudioTimeStamp()
            XCTAssertEqual(AppSoundMove(0, &time, input.unsafePointer, &time, output.unsafeMutablePointer, &time, UnsafeMutableRawPointer(sound)), noErr)
            return output.map { b in Array(UnsafeBufferPointer(start: b.mData!.assumingMemoryBound(to: Float.self), count: Int(b.mDataByteSize) / 4)) }
        }
        let stereo: Buffer = ([1, -1, 0.5, -0.5], 2), microphone: Buffer = ([9, 9], 1)

        let sound = AppSoundCreate(1, 0, 1)
        defer { AppSoundRelease(sound) }
        XCTAssertEqual(move(sound, [stereo], to: [2], frames: 2), [[1, -1, 0.5, -0.5]])
        // The microphone of the device comes first and is never played.
        XCTAssertEqual(move(sound, [microphone, stereo], to: [2], frames: 2), [[1, -1, 0.5, -0.5]])
        // One buffer for each channel, and a single channel for both.
        XCTAssertEqual(move(sound, [stereo], to: [1, 1], frames: 2), [[1, 0.5], [-1, -0.5]])
        XCTAssertEqual(move(sound, [([1, 0.5, 0.5, 0], 2)], to: [1], frames: 2), [[0.75, 0.25]])
        // Nothing to play, or less than the device wants: silence, never what was there before.
        XCTAssertEqual(move(sound, [], to: [2], frames: 2), [[0, 0, 0, 0]])
        XCTAssertEqual(move(sound, [([1, 1], 2)], to: [2], frames: 3), [[1, 1, 0, 0, 0, 0]])
        XCTAssertEqual(AppSoundCount(sound), 6)
        // The volume gets there within one piece, without a jump.
        AppSoundSetGain(sound, 0)
        let ones: Buffer = ([Float](repeating: 1, count: 8), 2)
        XCTAssertEqual(move(sound, [ones], to: [2], frames: 4), [[0.75, 0.75, 0.5, 0.5, 0.25, 0.25, 0, 0]])
        XCTAssertEqual(move(sound, [ones], to: [2], frames: 4), [[Float](repeating: 0, count: 8)])
        AppSoundSetGain(sound, 0.5)
        XCTAssertEqual(move(sound, [ones], to: [2], frames: 4), [[0.125, 0.125, 0.25, 0.25, 0.375, 0.375, 0.5, 0.5]])

        // A device with more channels says which two play stereo.
        let front = AppSoundCreate(1, 3, 2)
        defer { AppSoundRelease(front) }
        XCTAssertEqual(move(front, [stereo], to: [4], frames: 2), [[0, 0, -1, 1, 0, 0, -0.5, 0.5]])
        XCTAssertEqual(move(front, [stereo], to: [2, 2], frames: 2), [[0, 0, 0, 0], [-1, 1, -0.5, 0.5]])
    }

    // MARK: Notes

    func testNotesOrderAndUndo() {
        var list = NoteList()
        XCTAssertNil(list.add("  \n "))
        let old = list.add("old")!, mid = list.add("\n\n    if x {\n    }  \n\n")!, new = list.add("new")!
        XCTAssertEqual(mid.text, "    if x {\n    }")
        XCTAssertEqual(list.ordered.map(\.id), [new.id, mid.id, old.id])
        list.togglePin(old.id)
        XCTAssertEqual(list.ordered.map(\.id), [old.id, new.id, mid.id])
        XCTAssertEqual(list.pinned.map(\.id), [old.id])
        // Done leaves the home page and goes last; opening it again brings it back.
        list.toggleDone(old.id)
        XCTAssertTrue(list.pinned.isEmpty); XCTAssertEqual(list.ordered.last?.id, old.id)
        list.toggleDone(old.id)
        XCTAssertEqual(list.pinned.map(\.id), [old.id])

        list.edit(new.id, "changed ")
        XCTAssertEqual(list[new.id]?.text, "changed"); XCTAssertEqual(list[new.id]?.created, new.created)
        let before = list
        list.remove(mid.id)
        XCTAssertTrue(list.canUndo); XCTAssertNil(list[mid.id])
        list.undo()
        XCTAssertEqual(list, before)
        // An emptied note can be brought back too.
        list.edit(new.id, " ")
        XCTAssertNil(list[new.id])
        list.undo()
        XCTAssertEqual(list, before)
        list.toggleDone(new.id); list.toggleDone(old.id)
        let done = list
        list.clearDone()
        XCTAssertEqual(list.notes.map(\.id), [mid.id]); XCTAssertEqual(list.removedCount, 2)
        list.undo()
        XCTAssertEqual(list, done)
        list.remove(UUID())
        XCTAssertFalse(list.canUndo)
    }

    func testNotesFile() throws {
        let path = state + "/deeper/notes.json"
        XCTAssertEqual(try NoteFile.load(path), .notes(NoteList()))
        var list = NoteList()
        list.add("ăîș 🙂 \"quoted\" https://a.b/c", at: Date(timeIntervalSince1970: 1_800_000_000))
        list.add("second\nline", at: Date(timeIntervalSince1970: 1_800_000_100))
        list.togglePin(list.notes[0].id)
        list.draft = "half a tho"
        try NoteFile.save(list, to: path)
        XCTAssertEqual(try NoteFile.load(path), .notes(list))
        XCTAssertEqual(try fm.attributesOfItem(atPath: path)[.posixPermissions] as? Int, 0o600)
        // Deleted notes don't stay in the file.
        list.remove(list.notes[1].id)
        try NoteFile.save(list, to: path)
        XCTAssertFalse(try String(contentsOfFile: path, encoding: .utf8).contains("quoted"))
        // Fields of another version.
        try #"{"notes":[{"text":"only text","color":"red"}],"version":9}"#.write(toFile: path, atomically: true, encoding: .utf8)
        guard case .notes(let other) = try NoteFile.load(path) else { return XCTFail() }
        XCTAssertEqual(other.notes.map(\.text), ["only text"])
        // A damaged file is kept, also the second time in the same second.
        for _ in 0..<2 {
            try "{\"notes\":[{\"te".write(toFile: path, atomically: true, encoding: .utf8)
            guard case .damaged(let kept) = try NoteFile.load(path, now: Date(timeIntervalSince1970: 5)) else { return XCTFail() }
            XCTAssertEqual(try String(contentsOfFile: kept, encoding: .utf8), "{\"notes\":[{\"te")
            XCTAssertFalse(fm.fileExists(atPath: path))
        }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: state + "/deeper").count, 2)
    }

    // MARK: Meetings

    func testJoinLinks() {
        func find(_ texts: String?...) -> String? { JoinLink.find(in: texts).map { $0.service + " " + $0.url.absoluteString } }
        XCTAssertEqual(find(nil, "https://us02web.zoom.us/j/123?pwd=aBc"), "Zoom https://us02web.zoom.us/j/123?pwd=aBc")
        XCTAssertEqual(find("https://example.com/agenda", nil, "Agenda: https://docs.google.com/x\nJoin with Google Meet: https://meet.google.com/abc-defg-hij\nOr dial +40 31"), "Google Meet https://meet.google.com/abc-defg-hij")
        XCTAssertEqual(find("<p>Hi</p><a href=\"https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=%7b%7d&amp;a=1\">Join</a>"), "Teams https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=%7b%7d&a=1")
        XCTAssertEqual(find("________\nJoin: <https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fmeet%2F123%3Fp%3Dq&data=05>"), "Teams https://teams.microsoft.com/meet/123?p=q")
        XCTAssertEqual(find("https://www.google.com/url?q=https://acme.webex.com/meet/ana&sa=D"), "Webex https://acme.webex.com/meet/ana")
        // Not calls, or only made to look like them.
        for bad in ["https://zoom.us/pricing", "https://meet.google.com/", "http://zoom.us/j/1", "https://zoom.us.evil.com/j/1", "https://evilzoom.us/j/1", "https://meet.google.com@evil.com/abc", "https://evil.com/?u=https://zoom.us/j/1",
                    "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fevil.com", "file:///zoom.us/j/1", "Room 4", ""] { XCTAssertNil(find(bad), bad) }
    }

    func testAgenda() {
        let t = Date(timeIntervalSince1970: 1_800_000_000), call = JoinLink(service: "Zoom", url: URL(string: "https://zoom.us/j/1")!)
        func at(_ minutes: Double) -> Date { t.addingTimeInterval(minutes * 60) }
        func m(_ name: String, _ from: Double, _ to: Double, _ calendar: String = "work", link: JoinLink? = nil) -> Meeting { Meeting(event: name + calendar, title: name, start: at(from), end: at(to), calendar: calendar, link: link) }
        let all = [m("Review", 60, 90), m("Focus", -120, 300), m("Standup", 20, 35, "home"), m("standup ", 20, 35, link: call), m("Over", -30, 0), m("Birthday", 5, 10, "family")]
        let list = Agenda.upcoming(all, hidden: ["family"], now: t)
        XCTAssertEqual(list.map(\.title), ["Focus", "standup ", "Review"])
        XCTAssertEqual(list[1].link, call)

        // A long block doesn't hide what comes next.
        XCTAssertEqual(Agenda.featured(list, now: t)?.title, "standup ")
        XCTAssertNil(Agenda.near(list, now: at(4.9)))
        XCTAssertEqual(Agenda.near(list, now: at(5))?.minutes(at(5)), 15)
        XCTAssertEqual(list[1].minutes(at(19.99)), 1); XCTAssertEqual(list[1].minutes(at(20)), 0)
        XCTAssertEqual(Agenda.near(list, now: at(29))?.title, "standup ")
        XCTAssertNil(Agenda.near(list, now: at(31)))
        // The call can be joined again until the next meeting is near.
        XCTAssertEqual(Agenda.featured(list, now: at(33))?.title, "standup ")
        let long = [m("Call", 0, 60, link: call), m("Next", 50, 80)]
        XCTAssertEqual(Agenda.featured(long, now: at(30))?.title, "Call"); XCTAssertEqual(Agenda.featured(long, now: at(36))?.title, "Next")
        XCTAssertEqual(Agenda.featured([m("Focus", -120, 300)], now: t)?.title, "Focus"); XCTAssertNil(Agenda.featured([], now: t))

        // Waking up only when something changes.
        func change(_ now: Double) -> Double? { Agenda.nextChange([m("A", 60, 90)], lead: 5 * 60, now: at(now)).map { $0.timeIntervalSince(t) / 60 } }
        XCTAssertEqual(change(0), 45); XCTAssertEqual(change(45), 46); XCTAssertEqual(change(59.5), 60); XCTAssertEqual(change(60), 70); XCTAssertEqual(change(70), 90); XCTAssertNil(change(90))
    }

    func testMeetingWatch() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ minutes: Double) -> Date { t.addingTimeInterval(minutes * 60) }
        func m(_ name: String, _ from: Double) -> Meeting { Meeting(event: name, title: name, start: at(from), end: at(from + 30)) }
        let a = m("A", 10), b = m("B", 10), c = m("C", 12)
        var watch = MeetingWatch()
        func check(_ list: [Meeting], _ now: Double) -> String? { watch.check(list, lead: 300, now: at(now)).map { "\($0.moment) " + $0.meetings.map(\.title).joined(separator: "+") } }
        XCTAssertNil(check([a, b, c], 4.9))
        XCTAssertEqual(check([a, b, c], 5), "soon A+B"); XCTAssertNil(check([a, b, c], 6))
        XCTAssertEqual(check([a, b, c], 7), "soon C")
        XCTAssertEqual(check([a, b, c], 10), "start A+B"); XCTAssertNil(check([a, b, c], 10.5))
        // The Mac slept through the start.
        XCTAssertNil(check([a, b, c], 15))
        // Moved: announced again. Added a minute before: announced at once.
        XCTAssertEqual(check([m("A", 60), m("D", 120)], 56), "soon A")
        XCTAssertEqual(check([m("D", 120)], 119), "soon D"); XCTAssertEqual(check([m("D", 120)], 121), "start D")
    }

    func testClaudePace() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func pace(_ id: String, _ hours: Double?) -> Double? { ClaudeLimit(id: id, title: "", used: 0.5, resets: hours.map { now.addingTimeInterval($0 * 3600) }).pace(at: now) }
        XCTAssertEqual(pace("session", 1)!, 0.8, accuracy: 0.001); XCTAssertEqual(pace("session", 5)!, 0, accuracy: 0.001)
        XCTAssertEqual(pace("weekly_all", 42)!, 0.75, accuracy: 0.001); XCTAssertEqual(pace("weekly_scopedOpus", 84)!, 0.5, accuracy: 0.001)
        // No reset yet, already over, longer than the window, or something new: no mark.
        XCTAssertNil(pace("session", nil)); XCTAssertNil(pace("session", -1)); XCTAssertNil(pace("session", 6)); XCTAssertNil(pace("monthly", 1))
    }

    func testFanSpeeds() {
        XCTAssertEqual(Fans.code("FNum"), 0x464E_756D)
        XCTAssertEqual(Fans.decode([0x00, 0xA0, 0x10, 0x45], type: Fans.code("flt "))!, 2314, accuracy: 0.01)
        XCTAssertEqual(Fans.decode([0x24, 0x28], type: Fans.code("fpe2")), 2314); XCTAssertEqual(Fans.decode([2], type: Fans.code("ui8 ")), 2)
        // Not a number, a wrong size and something unknown are no speed.
        XCTAssertNil(Fans.decode([0, 0, 0xC0, 0x7F], type: Fans.code("flt "))); XCTAssertNil(Fans.decode([1, 2], type: Fans.code("flt "))); XCTAssertNil(Fans.decode([1], type: Fans.code("si8 ")))
        XCTAssertEqual(Fans.Speed(now: 3275, most: 6550).fraction, 0.5); XCTAssertEqual(Fans.Speed(now: 10, most: 0).fraction, 0)
    }

    func testAppMemory() {
        let code = "/Applications/Visual Studio Code.app", main = code + "/Contents/MacOS/Electron"
        func p(_ pid: Int32, _ path: String, _ owner: String, _ megabytes: UInt64) -> AppMemory.Process { .init(pid: pid, path: path, owner: owner, bytes: megabytes) }
        let list = AppMemory.group([
            p(1, main, main, 300), p(2, code + "/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper", main, 700),
            p(3, "/Users/me/.local/share/claude/versions/2.1.3", main, 400), p(4, "/opt/homebrew/Cellar/node/22.1.0/bin/node", main, 150), p(5, "/usr/local/bin/node", main, 100),
            p(6, "/System/Library/Frameworks/WebKit.framework/com.apple.WebKit.GPU", main, 50),
            p(7, "/Applications/Docker.app/Contents/MacOS/com.docker.backend", "/Applications/Docker.app/Contents/MacOS/com.docker.backend", 200),
            p(8, "/System/Library/Frameworks/Virtualization.framework/XPCServices/com.apple.Virtualization.VirtualMachine", "/Applications/Docker.app/Contents/MacOS/com.docker.backend", 9000),
            p(9, "/opt/homebrew/opt/redis/bin/redis-server", "/opt/homebrew/opt/redis/bin/redis-server", 60)])
        XCTAssertEqual(list.map(\.path), ["/Applications/Docker.app", code, "/opt/homebrew/opt/redis/bin/redis-server"])
        XCTAssertEqual(list.map(\.bytes), [9200, 1700, 60])
        XCTAssertEqual(list[0].parts, [.init(name: "virtual machine", bytes: 9000)])
        // The two versions of node are one line; the helper of macOS counts but has no name worth showing.
        XCTAssertEqual(list[1].parts, [.init(name: "claude", bytes: 400), .init(name: "node", bytes: 250)])
        // Only the app itself is asked to quit, not what it started.
        XCTAssertEqual(list.map(\.pids), [[7], [1, 2], [9]])
        XCTAssertEqual(["/Users/me/.local/share/claude/versions/2.1.3", "/Users/me/.nvm/versions/node/v20.1.0/bin/node", code, main, "/usr/libexec/sharingd", "/tmp/1"].map(AppMemory.name),
                       ["claude", "node", "Visual Studio Code", "Visual Studio Code", "sharingd", "tmp"])
        XCTAssertTrue(AppMemory.group([]).isEmpty)
        // The real reading contains at least this test.
        XCTAssertTrue(AppMemory.read().contains { $0.bytes > 1_048_576 })
    }
}
