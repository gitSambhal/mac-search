import XCTest
@testable import Seek

/// Speed test on your real home folder. It does nothing unless asked:
///   SEEK_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter BenchTests
final class BenchTests: XCTestCase {
    func testSpeedOnHomeFolder() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SEEK_BENCH"] == "1", "set SEEK_BENCH=1 to run")
        var cfg = AppSettings.shared.config
        if ProcessInfo.processInfo.environment["SEEK_ENTIRE"] == "1" { cfg.entireDisk = true }
        print("roots:", cfg.roots)
        let t0 = DispatchTime.now().uptimeNanoseconds
        let snap = Crawler.crawl(config: cfg) { _ in }
        print(String(format: "crawl: %.0f ms for %d items, %d unreadable folders",
                     Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6, snap.count, snap.unreadable))

        Persistence.overrideURL = FileManager.default.temporaryDirectory.appendingPathComponent("seek-bench.bin")
        defer { try? FileManager.default.removeItem(at: Persistence.url); Persistence.overrideURL = nil }
        let t1 = DispatchTime.now().uptimeNanoseconds
        Persistence.save(snap, meta: IndexMeta(config: cfg, eventId: 1, volumeUUID: "x", fullDiskAccess: false, unreadable: snap.unreadable))
        let t2 = DispatchTime.now().uptimeNanoseconds
        XCTAssertNotNil(Persistence.load(config: cfg))
        let t3 = DispatchTime.now().uptimeNanoseconds
        print(String(format: "save: %.0f ms   load: %.0f ms", Double(t2 - t1) / 1e6, Double(t3 - t2) / 1e6))

        let eng = SearchEngine()
        eng.install(snap, crawlStart: .distantPast)
        let queries = ["a", "report", "ext:swift", "kind:folder src", "zzzqqq", "size:>200mb", "dm:today ext:swift",
                       "regex:^readme[.]md$", "read*.md", "case:README", "word:node kind:folder", "cafe"]
        for text in queries { run(eng, text, SortSpec()) }
        print("-- sorted --")
        for (text, mode, asc) in [("a", SortMode.name, true), ("a", .path, true), ("e", .size, false), ("pdf", .modified, false), ("a", .kind, true), ("e", .kind, false), ("pdf", .created, false), ("a", .created, false)] {
            run(eng, text, SortSpec(mode: mode, ascending: asc))
        }
    }

    private func run(_ eng: SearchEngine, _ text: String, _ sort: SortSpec) {
        let q = Query.parse(text, category: .all)
        var best = Double.infinity
        var out = SearchOutput()
        for _ in 0..<3 {
            let s = DispatchTime.now().uptimeNanoseconds
            out = eng.search(q, limit: 1000, cancel: Cancel(), sort: sort)
            best = min(best, Double(DispatchTime.now().uptimeNanoseconds - s) / 1e6)
        }
        print(String(format: "%-24@ %-9@ %9d matches %8.1f ms  %@", text as NSString, sort.mode.rawValue as NSString,
                     out.total, best, out.note ?? ""))
    }
}
