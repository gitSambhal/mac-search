import XCTest
import AppKit
import SwiftUI
@testable import Seek

@MainActor
final class UsageTests: XCTestCase {
    final class Clock { var date: Date; init(_ d: Date) { date = d } }

    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }()

    func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    func make(_ clock: Clock, file: URL? = nil, settle: TimeInterval = 60) -> UsageStore {
        UsageStore(file: file, calendar: calendar, settle: settle, now: { clock.date })
    }

    func testTypingOneWordIsOneSearch() {
        let s = make(Clock(date(2026, 12, 22, 9)))
        for t in ["r", "re", "report"] { s.noteQuery(t, category: .all) }
        s.flush()
        s.noteQuery("report 2025", category: .all); s.flush()   // more letters of the same words
        s.noteQuery("repo", category: .all); s.flush()          // and fewer
        XCTAssertEqual(s.today.searches, 1)
        XCTAssertEqual(s.today.hours[9], 1)
        s.noteQuery("invoice", category: .images); s.flush()
        XCTAssertEqual(s.today.searches, 2)
        XCTAssertEqual(s.today.categories, ["all": 1, "images": 1])
        s.noteQuery("", category: .all)                          // box cleared
        s.noteQuery("invoice", category: .all); s.flush()
        XCTAssertEqual(s.today.searches, 3)
    }

    func testAnActionCountsTheWaitingSearchAtOnce() {
        let s = make(Clock(date(2026, 12, 22)))
        s.noteQuery("notes", category: .all)
        s.noteAction(.open)
        XCTAssertEqual(s.today.searches, 1)
        XCTAssertEqual(s.today.opens, 1)
        // "Show all results" gives the same text to the main window.
        s.noteQuery("notes", category: .all); s.flush()
        XCTAssertEqual(s.today.searches, 1)
    }

    func testOtherWordsAfterDeletingLettersAreANewSearch() {
        let s = make(Clock(date(2026, 12, 22)))
        for t in ["report", "r", "readme"] { s.noteQuery(t, category: .all); s.flush() }
        XCTAssertEqual(s.today.searches, 2)
    }

    func testChangingTheTypeMovesTheCount() {
        let s = make(Clock(date(2026, 12, 22)))
        s.noteQuery("report", category: .all)
        s.noteCategory(.images)                    // before the count
        s.flush()
        XCTAssertEqual(s.today.categories, ["images": 1])
        s.noteCategory(.documents)                 // after the count
        XCTAssertEqual(s.today.categories, ["documents": 1])
        XCTAssertEqual(s.today.searches, 1)
    }

    func testTextThatStaysIsCountedByItself() async throws {
        let s = make(Clock(date(2026, 12, 22)), settle: 0.05)
        s.noteQuery("abc", category: .all)
        XCTAssertEqual(s.today.searches, 0)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(s.today.searches, 1)
    }

    func testPeriodsAndBars() {
        let clock = Clock(date(2026, 11, 30, 23))
        let s = make(clock)
        func search(_ t: String) { s.newSearch(); s.noteQuery(t, category: .all); s.flush() }
        search("a")
        clock.date = date(2026, 12, 1, 0); search("b")
        clock.date = date(2026, 12, 22); search("c"); search("d")
        XCTAssertEqual(s.today.searches, 2)
        XCTAssertEqual(s.thisMonth.searches, 3)
        XCTAssertEqual(s.allTime.searches, 4)
        XCTAssertEqual(s.lastSevenDays.searches, 2)
        XCTAssertEqual(s.since, date(2026, 11, 30, 0))
        XCTAssertEqual(s.bars(.week).map(\.searches), [0, 0, 0, 0, 0, 0, 2])
        XCTAssertEqual(s.bars(.month).count, 30)
        XCTAssertEqual(s.bars(.month).map(\.searches).reduce(0, +), 4)
        XCTAssertEqual(s.bars(.year).suffix(2).map(\.searches), [1, 3])
    }

    func testSavedFileHasNumbersOnlyAndOnlyTheOwnerCanReadIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("usage.json")
        let clock = Clock(date(2026, 12, 22))
        let s = make(clock, file: file)
        s.noteQuery("secretword", category: .all); s.noteAction(.copy); s.save(); s.save()
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("secretword"))
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(make(clock, file: file).today.copies, 1)
        try Data("not json".utf8).write(to: file)
        XCTAssertEqual(make(clock, file: file).allTime, UsageTotals())
    }

    func testTestsDoNotWriteTheRealCounts() {
        XCTAssertNil(UsageStore.defaultFile)
    }

    func testChartBarsStandOutInEveryTheme() {
        for theme in AppTheme.allCases {
            guard let w = theme.wash else { continue }
            let bg = NSColor(w.0)
            let c = ChartColor.readable(NSColor(theme.accent), on: bg)
            XCTAssertGreaterThanOrEqual(ChartColor.contrast(c, bg), 3, theme.title)
        }
    }

    func testBothSearchBoxesAreCounted() {
        let store = UsageStore.shared
        store.newSearch()
        let before = store.allTime.searches
        MenuSearchModel.shared.text = "quickboxword"
        store.flush()
        MenuSearchModel.shared.text = ""
        AppModel.shared.setQuery("mainwindowword")
        store.flush()
        AppModel.shared.setQuery("")
        XCTAssertEqual(store.allTime.searches, before + 2)
    }

    func testTheUsageWindowOpens() {
        UsageWindow.shared.show()
        let window = NSApp.windows.first { $0.title == "Usage" }
        XCTAssertEqual(window?.isVisible, true)
        window?.close()
        XCTAssertFalse(UsageWindow.shared.isLoaded)
    }

    /// Prints what the counting costs. Runs only when SEEK_BENCH=1.
    func testCostOfCounting() throws {
        guard ProcessInfo.processInfo.environment["SEEK_BENCH"] == "1" else { throw XCTSkip("set SEEK_BENCH=1") }
        func ms(_ n: Int, _ body: (Int) -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            for i in 0..<n { body(i) }
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 / Double(n)
        }
        func footprint() -> Double {
            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            return Double(info.phys_footprint) / 1_048_576
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        // Five years of use, with something in every day.
        var days: [String: DayUsage] = [:]
        let clock = Clock(date(2026, 12, 22))
        let keys = make(clock)
        for i in 0..<1825 {
            var d = DayUsage(); d.searches = 40; d.hours = Array(repeating: 2, count: 24)
            d.categories = ["all": 20, "images": 10, "code": 10]; d.opens = 10
            days[keys.key(calendar.date(byAdding: .day, value: -i, to: clock.date)!)] = d
        }
        try JSONEncoder().encode(days).write(to: file)
        let size = try Data(contentsOf: file).count
        var store: UsageStore!
        let load = ms(1) { _ in store = make(clock, file: file) }
        let typed = ms(10_000) { i in store.noteQuery("report\(i % 9)", category: .all) }
        let count = ms(200) { i in store.newSearch(); store.noteQuery("w\(i)", category: .all); store.flush() }
        let save = ms(20) { _ in store.save() }
        let read = ms(20) { _ in _ = (store.today, store.thisMonth, store.allTime, store.bars(.year), store.totals(of: .year)) }
        print(String(format: "COST file %d KB, load %.1f ms, key press %.4f ms, count %.4f ms, save %.1f ms, draw numbers %.1f ms",
                     size / 1024, load, typed, count, save, read))

        // A window with every chart filled, opened and closed three times.
        func wait(_ s: Double) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }
        wait(1)
        let before = footprint()
        for round in 1...3 {
            var open = 0.0
            autoreleasepool {
                let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 820), styleMask: [.titled], backing: .buffered, defer: false)
                w.isReleasedWhenClosed = false
                w.contentView = NSHostingView(rootView: UsageView(store: store, range: .year))
                w.orderFront(nil)
                wait(1.5)
                open = footprint() - before
                w.contentView = nil
                w.close()
            }
            wait(1.5)
            print(String(format: "COST window round %d: open +%.1f MB, closed +%.1f MB", round, open, footprint() - before))
        }
    }

    func testDrawUsageWindow() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_SHOTS"] else { throw XCTSkip("set SEEK_SHOTS=<folder>") }
        let clock = Clock(date(2026, 1, 1))
        let full = make(clock)
        var day = date(2026, 1, 1)
        var n = 0
        while day <= date(2026, 12, 22) {
            for i in 0..<((n * 7) % 11) {
                clock.date = day.addingTimeInterval(Double((i * 5 + n) % 14 - 3) * 3600)
                full.newSearch()
                full.noteQuery("q\(i)", category: [Category.all, .all, .documents, .images, .code, .folders][(i + n) % 6])
                full.noteAction([UsageAction.open, .open, .reveal, .preview, .copy][(i + n) % 5])
            }
            day = calendar.date(byAdding: .day, value: 1, to: day)!; n += 1
        }
        clock.date = date(2026, 12, 22)
        let first = make(Clock(date(2026, 12, 22)))
        first.noteQuery("a", category: .all); first.flush()
        let shots = WindowShotTests()
        let settings = AppSettings.shared
        let keep = settings.theme
        defer { settings.theme = keep }
        let size = CGSize(width: 700, height: 820)
        func draw(_ store: UsageStore, _ range: UsageRange, _ theme: AppTheme, _ ap: NSAppearance.Name, _ name: String) throws {
            settings.theme = theme
            try shots.shot(ThemedRoot { UsageView(store: store, range: range) }, size: size, appearance: ap, to: dir + "/usage-\(name).png")
        }
        try draw(make(Clock(date(2026, 12, 22))), .month, .system, .aqua, "empty")
        try draw(first, .month, .system, .aqua, "first-day")
        try draw(full, .month, .system, .aqua, "month-light")
        try draw(full, .year, .system, .darkAqua, "year-dark")
        try draw(full, .week, .paper, .aqua, "week-paper")
        try draw(full, .month, .forest, .darkAqua, "month-forest")
        settings.theme = .system
        try shots.shot(ThemedRoot { UsageView(store: full, range: .year) }, size: CGSize(width: 560, height: 820), appearance: .aqua, to: dir + "/usage-narrow.png")
    }
}
