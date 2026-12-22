import XCTest
import CoreServices
@testable import Seek

final class EngineTests: XCTestCase {
    var root = ""
    var engine = SearchEngine()
    var snap: Snapshot!
    var cfg: IndexConfig!

    @discardableResult
    func make(_ rel: String, bytes: Int = 0, daysOld: Double = 0) -> String {
        let path = root + "/" + rel
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data(count: bytes))
        if daysOld > 0 {
            try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysOld * 86400)], ofItemAtPath: path)
        }
        return path
    }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("seek-test-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        make("Report Final.pdf", bytes: 1500)
        make("report_draft.txt", bytes: 10, daysOld: 400)
        make("Café Menu.txt", bytes: 300)
        make("notes/readme.md", bytes: 50)
        make("photos/IMG_0001.jpg", bytes: 2000, daysOld: 3)
        make("photos/IMG_0002.jpg", bytes: 4000)
        make("node_modules/pkg/index.js", bytes: 5)
        make("foo", bytes: 1)
        make("foobar", bytes: 1)
        make("xfoo", bytes: 1)
        try FileManager.default.createDirectory(atPath: root + "/emptydir", withIntermediateDirectories: true)
        cfg = IndexConfig(home: root, entireDisk: false, includeApps: false, includeExternal: false, includeHidden: true,
                          includePackages: false, skipDevFolders: true)
        snap = Crawler.crawl(config: cfg) { _ in }
        engine.install(snap, crawlStart: .distantPast)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func names(_ text: String, sort: SortSpec = SortSpec(), category: Seek.Category = .all) -> [String] {
        engine.search(Query.parse(text, category: category), limit: 100, cancel: Cancel(), sort: sort).hits.map { $0.name }
    }

    func testSortsByTypeAndByCreationDate() throws {
        let q = "ext:pdf,txt,jpg,md"
        let kinds = engine.search(Query.parse(q, category: .all), limit: 100, cancel: Cancel(), sort: SortSpec(mode: .kind)).hits.map(KindName.of)
        XCTAssertEqual(kinds, kinds.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        XCTAssertGreaterThan(Set(kinds).count, 2)
        // The first two of a reverse type sort are the last two of the whole list.
        let back = engine.search(Query.parse(q, category: .all), limit: 2, cancel: Cancel(), sort: SortSpec(mode: .kind, ascending: false)).hits.map(KindName.of)
        XCTAssertEqual(back, Array(kinds.reversed().prefix(2)))

        let order = ["foo", "xfoo", "foobar"]
        for (i, n) in order.enumerated() {
            try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_000_000 * Double(i + 1))], ofItemAtPath: root + "/" + n)
        }
        XCTAssertEqual(names("foo", sort: SortSpec(mode: .created, ascending: true)), order)
        XCTAssertEqual(names("foo", sort: SortSpec(mode: .created, ascending: false)), order.reversed())
    }

    func testEveryColumnCanBeSorted() {
        for c in ResultColumn.allCases { XCTAssertNotNil(c.sort, c.title) }
    }

    // MARK: matching

    func testSubstringAndAllWords() {
        XCTAssertEqual(Set(names("report")), ["Report Final.pdf", "report_draft.txt"])
        XCTAssertEqual(names("report final"), ["Report Final.pdf"])
        XCTAssertTrue(names("zzzz").isEmpty)
    }

    func testExclusionAndTypes() {
        XCTAssertEqual(names("report -draft"), ["Report Final.pdf"])
        XCTAssertEqual(Set(names("ext:jpg")), ["IMG_0001.jpg", "IMG_0002.jpg"])
        XCTAssertEqual(Set(names("*.txt")), ["report_draft.txt", "Café Menu.txt"])
        XCTAssertEqual(names("kind:folder photos"), ["photos"])
        XCTAssertEqual(names("x", category: .folders).filter { $0 == "emptydir" }.count, 0)
        XCTAssertTrue(names("emptydir", category: .folders).contains("emptydir"))
    }

    func testAccentsAndCase() {
        XCTAssertEqual(names("cafe"), ["Café Menu.txt"])
        XCTAssertEqual(names("CAFÉ"), ["Café Menu.txt"])
        XCTAssertEqual(names("case:Report"), ["Report Final.pdf"])
        XCTAssertTrue(names("case:REPORT").isEmpty)
    }

    func testWildcardRegexWord() {
        XCTAssertEqual(names("rep*.txt"), ["report_draft.txt"])
        XCTAssertEqual(Set(names("regex:^img_[0-9]+")), ["IMG_0001.jpg", "IMG_0002.jpg"])
        XCTAssertEqual(names("word:draft"), ["report_draft.txt"])   // "_" is not a letter
        XCTAssertTrue(names("word:rep").isEmpty)
        let bad = engine.search(Query.parse("regex:([", category: .all), limit: 10, cancel: Cancel())
        XCTAssertNotNil(bad.note)
        XCTAssertTrue(bad.hits.isEmpty)
    }

    func testScopeAndPathTerms() {
        XCTAssertEqual(Set(names("in:\(root)/photos img")), ["IMG_0001.jpg", "IMG_0002.jpg"])
        XCTAssertEqual(names("notes/readme"), ["readme.md"])
    }

    func testDevFolderKeptButNotEntered() {
        XCTAssertEqual(names("node_modules"), ["node_modules"])
        XCTAssertTrue(names("index.js").isEmpty)
    }

    func testRankingExactPrefixSubstring() {
        let r = names("foo")
        XCTAssertEqual(Array(r.prefix(3)), ["foo", "foobar", "xfoo"])
    }

    // MARK: size and date

    func testSizeFilters() {
        XCTAssertEqual(Set(names("size:>1kb")), ["Report Final.pdf", "IMG_0001.jpg", "IMG_0002.jpg"])
        XCTAssertEqual(names("size:<20 report"), ["report_draft.txt"])
        XCTAssertEqual(Set(names("size:1kb..3kb")), ["Report Final.pdf", "IMG_0001.jpg"])
    }

    func testDateFilters() {
        XCTAssertFalse(names("dm:last7days").contains("report_draft.txt"))
        XCTAssertTrue(names("dm:last7days").contains("IMG_0001.jpg"))
        XCTAssertEqual(names("dm:today ext:jpg"), ["IMG_0002.jpg"])
    }

    // MARK: sorting

    func testSortByName() {
        let asc = names("img", sort: SortSpec(mode: .name, ascending: true))
        XCTAssertEqual(asc, ["IMG_0001.jpg", "IMG_0002.jpg"])
        let desc = names("img", sort: SortSpec(mode: .name, ascending: false))
        XCTAssertEqual(desc, ["IMG_0002.jpg", "IMG_0001.jpg"])
    }

    func testSortBySizeAndDate() {
        XCTAssertEqual(names("ext:jpg", sort: SortSpec(mode: .size, ascending: false)), ["IMG_0002.jpg", "IMG_0001.jpg"])
        XCTAssertEqual(names("ext:jpg", sort: SortSpec(mode: .size, ascending: true)), ["IMG_0001.jpg", "IMG_0002.jpg"])
        XCTAssertEqual(names("ext:jpg", sort: SortSpec(mode: .modified, ascending: false)), ["IMG_0002.jpg", "IMG_0001.jpg"])
    }

    func testSortByPath() {
        let r = engine.search(Query.parse("ext:jpg", category: .all), limit: 10, cancel: Cancel(), sort: SortSpec(mode: .path, ascending: true))
        XCTAssertEqual(r.hits.map { $0.path }, [root + "/photos/IMG_0001.jpg", root + "/photos/IMG_0002.jpg"])
        XCTAssertFalse(r.fallback)
    }

    func testResultMetadata() {
        let r = engine.search(Query.parse("report final", category: .all), limit: 10, cancel: Cancel())
        XCTAssertEqual(r.hits.first?.size, 1500)
        XCTAssertNotNil(r.hits.first?.mtime)
        XCTAssertEqual(r.total, 1)
    }

    // MARK: live changes

    func testNewFileAppearsAndDeletedFileDisappears() {
        let newPath = make("brand_new_file.txt", bytes: 3)
        engine.apply(events: [(newPath, UInt32(kFSEventStreamEventFlagItemCreated))], filter: CrawlFilter(cfg))
        XCTAssertEqual(names("brand_new"), ["brand_new_file.txt"])

        try? FileManager.default.removeItem(atPath: root + "/Report Final.pdf")
        XCTAssertFalse(names("report final").contains("Report Final.pdf"))   // checked against the disk
    }

    func testEveryResultIsCheckedAgainstTheDisk() {
        // 150 live files rank first (name starts with the word); 150 files that will be deleted rank after them.
        for i in 0..<150 { make("bulk_\(i).txt"); make("xbulk_\(i).txt") }
        engine.install(Crawler.crawl(config: cfg) { _ in }, crawlStart: .distantPast)
        func count() -> Int { engine.search(Query.parse("bulk_", category: .all), limit: 500, cancel: Cancel()).hits.count }
        XCTAssertEqual(count(), 300)
        for i in 0..<150 { try? FileManager.default.removeItem(atPath: root + "/xbulk_\(i).txt") }
        XCTAssertEqual(count(), 150)   // the deleted files sit after the first 120 results
    }

    func testNewFolderWithContentsIsPicked() {
        make("moved/deep/inner_file.txt", bytes: 1)
        engine.apply(events: [(root + "/moved", UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsDir))],
                     filter: CrawlFilter(cfg))
        XCTAssertEqual(names("inner_file"), ["inner_file.txt"])
    }

    func testDroppedEventsAskForRescan() {
        let exp = expectation(description: "rescan")
        engine.onOverflow = { exp.fulfill() }
        engine.apply(events: [(root, UInt32(kFSEventStreamEventFlagMustScanSubDirs))], filter: CrawlFilter(cfg))
        wait(for: [exp], timeout: 1)
    }

    // MARK: index file

    func testSaveAndLoadRoundTrip() throws {
        Persistence.overrideURL = URL(fileURLWithPath: root + "-index.bin")
        defer { try? FileManager.default.removeItem(at: Persistence.url); Persistence.overrideURL = nil }
        let meta = IndexMeta(config: cfg, eventId: 42, volumeUUID: "vol", fullDiskAccess: true, unreadable: 3)
        Persistence.save(snap, meta: meta)
        let (loaded, m) = try XCTUnwrap(Persistence.load(config: cfg))
        XCTAssertEqual(loaded.count, snap.count)
        XCTAssertEqual(m.eventId, 42)
        XCTAssertEqual(m.unreadable, 3)
        let e2 = SearchEngine()
        e2.install(loaded, crawlStart: .distantPast)
        XCTAssertEqual(e2.search(Query.parse("size:>1kb ext:jpg", category: .all), limit: 10, cancel: Cancel()).total, 2)
        var other = cfg!
        other.includeHidden = false
        XCTAssertNil(Persistence.load(config: other))   // a changed setting invalidates the file
    }

    func testVolumeWithoutSizeAndDateSaysSo() {
        // The fallback reader returns the same names but no sizes or dates.
        let bulk = Crawler.readDir(root, CrawlFilter(cfg))
        let legacy = Crawler.readDirLegacy(root, CrawlFilter(cfg))
        XCTAssertEqual(bulk.lens.count, legacy.lens.count)
        XCTAssertTrue(legacy.legacy)
        XCTAssertTrue(legacy.sizes.allSatisfy { $0 == 0 })
        XCTAssertTrue(bulk.sizes.contains { $0 > 0 })

        snap.legacyFolders = 2
        let withNote = engine.search(Query.parse("size:>1kb", category: .all), limit: 10, cancel: Cancel())
        XCTAssertNotNil(withNote.note)
        let plain = engine.search(Query.parse("report", category: .all), limit: 10, cancel: Cancel())
        XCTAssertNil(plain.note)   // a name search needs no size or date
    }

    func testDamagedIndexFileIsRejected() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("seek-bad-\(UUID().uuidString).bin")
        Persistence.overrideURL = tmp
        defer { try? FileManager.default.removeItem(at: tmp); Persistence.overrideURL = nil }
        let snap = Crawler.crawl(config: cfg) { _ in }
        Persistence.save(snap, meta: IndexMeta(config: cfg, eventId: 1, volumeUUID: "x", fullDiskAccess: false, unreadable: 0))
        XCTAssertNotNil(Persistence.load(config: cfg))
        // Point the parent of the last entry at itself: a loop. The loader must refuse it.
        var data = try Data(contentsOf: tmp)
        let cfgLen = Int(data.withUnsafeBytes { $0.load(fromByteOffset: 32, as: UInt64.self) })
        let n = snap.count, lc = snap.lowerCount
        func pad(_ x: Int) -> Int { (8 - x % 8) % 8 }
        var off = 48 + cfgLen + pad(cfgLen)
        off += lc + pad(lc)
        off += (n + 1) * 4 + pad((n + 1) * 4)
        let last = off + (n - 1) * 4
        var self_ = UInt32(n - 1)
        withUnsafeBytes(of: &self_) { data.replaceSubrange(last..<last + 4, with: $0) }
        try data.write(to: tmp)
        XCTAssertNil(Persistence.load(config: cfg))
        // Sizes bigger than the file are refused too.
        var huge = UInt64.max
        withUnsafeBytes(of: &huge) { data.replaceSubrange(16..<24, with: $0) }
        try data.write(to: tmp)
        XCTAssertNil(Persistence.load(config: cfg))
        // The saved file is private to the owner.
        Persistence.save(snap, meta: IndexMeta(config: cfg, eventId: 1, volumeUUID: "x", fullDiskAccess: false, unreadable: 0))
        let mode = (try FileManager.default.attributesOfItem(atPath: tmp.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode & 0o077, 0)
    }

    func testMenuBarSearchReturnsAFewHitsAndMovesWithinThem() {
        for i in 0..<30 { make("menuhit_\(i).txt") }
        engine.install(Crawler.crawl(config: cfg) { _ in }, crawlStart: .distantPast)
        let out = MenuSearchModel.lookup(engine: engine, text: "menuhit", category: .all, cancel: Cancel())
        XCTAssertEqual(out.hits.count, MenuSearchModel.limit)     // a short list
        XCTAssertEqual(out.total, 30)                             // the real count is still known
        XCTAssertEqual(MenuSearchModel.lookup(engine: engine, text: "", category: .all, cancel: Cancel()).hits.count, 0)
        XCTAssertEqual(MenuSearchModel.clamp(0, -1, 8), 0)
        XCTAssertEqual(MenuSearchModel.clamp(7, 1, 8), 7)
        XCTAssertEqual(MenuSearchModel.clamp(3, 1, 8), 4)
        XCTAssertEqual(MenuSearchModel.clamp(0, 1, 0), 0)         // no results, no crash
    }

    func testCreationDateIsReadFromTheDisk() {
        make("born.txt")
        var h = Hit(path: root + "/born.txt", name: "born.txt", isDir: false)
        XCTAssertNil(h.btime)
        XCTAssertTrue(h.fillMeta())
        XCTAssertNotNil(h.btime)
        XCTAssertLessThan(abs(h.btime!.timeIntervalSinceNow), 60)   // made seconds ago
    }

    func testUnreadableFoldersAreCounted() throws {
        let locked = root + "/locked"
        try FileManager.default.createDirectory(atPath: locked, withIntermediateDirectories: true)
        chmod(locked, 0)
        defer { chmod(locked, 0o755) }
        let s = Crawler.crawl(config: cfg) { _ in }
        XCTAssertEqual(s.unreadable, 1)
    }
}
