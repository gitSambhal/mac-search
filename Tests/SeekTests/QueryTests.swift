import XCTest
import SwiftUI
@testable import Seek

final class QueryTests: XCTestCase {
    func parse(_ s: String, _ c: Seek.Category = .all) -> Query { Query.parse(s, category: c) }

    func testWordsQuotesAndExclusion() {
        let q = parse("annual \"final report\" -draft")
        XCTAssertEqual(q.terms.count, 3)
        XCTAssertEqual(String(decoding: q.terms[1].bytes, as: UTF8.self), "final report")
        XCTAssertTrue(q.terms[2].negated)
        XCTAssertEqual(q.highlight, ["annual", "final report"])
    }

    func testTypeFilters() {
        XCTAssertEqual(parse("ext:pdf,.PNG").exts.map { String(decoding: $0, as: UTF8.self) }, ["pdf", "png"])
        XCTAssertEqual(parse("*.swift").exts.count, 1)
        XCTAssertEqual(parse("kind:folder").kind, .dir)
        XCTAssertEqual(parse("kind:file").kind, .file)
        XCTAssertEqual(parse("x", .folders).kind, .dir)
        XCTAssertFalse(parse("x", .images).exts.isEmpty)
        XCTAssertTrue(parse("x ext:zip", .images).exts.count == 1)   // typed ext wins over the chip
    }

    func testScopeAndPath() {
        let q = parse("in:~/Documents src/main")
        XCTAssertEqual(String(decoding: q.scopes[0], as: UTF8.self), (NSHomeDirectory() + "/Documents").lowercased())
        XCTAssertTrue(q.terms[0].path)
    }

    func testSizeValues() {
        XCTAssertEqual(Query.parseSize(">10mb")?.0, 10 * 1024 * 1024 + 1)
        XCTAssertEqual(Query.parseSize(">=1kb")?.0, 1024)
        XCTAssertEqual(Query.parseSize("<1kb")?.1, 1023)
        XCTAssertEqual(Query.parseSize("1kb..2kb")?.0, 1024)
        XCTAssertEqual(Query.parseSize("1kb..2kb")?.1, 2048)
        XCTAssertEqual(Query.parseSize("5mb")?.0, 5 * 1024 * 1024)
        XCTAssertNil(Query.parseSize(">abc"))
        let q = parse("size:>1gb")
        XCTAssertTrue(q.needsStat)
        XCTAssertFalse(q.isEmpty)
    }

    func testDateValues() {
        let now = Date()
        let t = Query.parseDate("today", now: now)!
        XCTAssertLessThanOrEqual(t.0, Int64(now.timeIntervalSince1970))
        XCTAssertGreaterThanOrEqual(t.1, Int64(now.timeIntervalSince1970))
        let y = Query.parseDate("yesterday", now: now)!
        XCTAssertLessThan(y.1, t.0)
        let d = Query.parseDate("2024-03-05")!
        XCTAssertEqual(d.1 - d.0, 86399, accuracy: 3600)   // a day, give or take a clock change
        XCTAssertEqual(Query.parseDate(">2024-03-05")!.1, Int64.max)
        XCTAssertNil(Query.parseDate("someday"))
    }

    func testModifiersAndSpecialTerms() {
        let q = parse("case:Report word:cat inv*2024 regex:^img_[0-9]+ content:\"annual plan\"")
        XCTAssertTrue(q.caseSensitive)
        XCTAssertTrue(q.wholeWord)
        XCTAssertEqual(q.regexes, ["^img_[0-9]+"])
        XCTAssertEqual(q.content, "annual plan")
        XCTAssertTrue(q.terms.contains { $0.glob })
    }

    func testEmptyQuery() {
        XCTAssertTrue(parse("").isEmpty)
        XCTAssertTrue(parse("   ").isEmpty)
        XCTAssertFalse(parse("a").isEmpty)
    }

    func testFolding() {
        XCTAssertEqual(Query.norm("Café"), "cafe")
        XCTAssertEqual(Query.norm("ÉCOLE"), "ecole")
    }

    func testGlobMatch() {
        func m(_ p: String, _ s: String) -> Bool {
            let pb = Array(p.utf8), sb = Array(s.utf8)
            return pb.withUnsafeBufferPointer { a in sb.withUnsafeBufferPointer { b in
                globMatch(a.baseAddress!, a.count, b.baseAddress!, b.count) } }
        }
        XCTAssertTrue(m("inv*2024", "invoice_2024"))
        XCTAssertFalse(m("inv*2024", "invoice_2024.pdf"))
        XCTAssertTrue(m("a?c", "abc"))
        XCTAssertFalse(m("a?c", "ac"))
        XCTAssertTrue(m("*.txt", "notes.txt"))
        XCTAssertTrue(m("*", "anything"))
        XCTAssertTrue(m("a*b*c", "aXXbYYc"))
    }

    // MARK: filter form

    func testFilterFormBuildsQueryText() {
        var f = FilterSpec()
        f.words = "report"
        f.exclude = "draft old"
        f.kind = .files
        f.types = ".PDF, docx"
        f.sizeMode = .between; f.sizeA = "1"; f.unitA = .mb; f.sizeB = "5.5"; f.unitB = .gb
        f.when = .last7days
        f.folder = NSHomeDirectory() + "/My Docs"
        f.matchCase = true
        XCTAssertEqual(f.render(), "report -draft -old kind:file ext:pdf,docx size:1mb..5.5gb dm:last7days \"in:~/My Docs\" case:")
        XCTAssertEqual(f.activeCount, 7)

        // The engine reads the text back as the same filters.
        let q = Query.parse(f.render(), category: .all)
        XCTAssertEqual(q.exts.count, 2)
        XCTAssertEqual(q.sizeMin, 1 << 20)
        XCTAssertEqual(q.sizeMax, Int64(5.5 * 1024 * 1024 * 1024))
        XCTAssertTrue(q.caseSensitive)
        XCTAssertEqual(q.scopes.count, 1)
        XCTAssertEqual(q.terms.filter { $0.negated }.count, 2)
    }

    func testFilterFormReadsQueryTextBack() {
        let text = "report -draft kind:folder *.pdf ext:png size:>10mb dm:today in:~/Documents regex:^a case: word:"
        let f = FilterSpec.split(text)
        XCTAssertEqual(f.words, "report regex:^a")        // text the form cannot show stays
        XCTAssertEqual(f.exclude, "draft")
        XCTAssertEqual(f.kind, .folders)
        XCTAssertEqual(f.types, "pdf, png")
        XCTAssertEqual(f.sizeMode, .larger); XCTAssertEqual(f.sizeA, "10"); XCTAssertEqual(f.unitA, .mb)
        XCTAssertEqual(f.when, .today)
        XCTAssertEqual(f.folder, NSHomeDirectory() + "/Documents")
        XCTAssertTrue(f.matchCase && f.wholeWord)
        // Form to text to form gives the same form.
        XCTAssertEqual(FilterSpec.split(f.render()), f)
    }

    func testFilterFormKeepsWhatItCannotShow() {
        // An operator the form does not know must survive an edit.
        let f = FilterSpec.split("size:>=5mb \"two words\" -\"not this\" content:invoice")
        XCTAssertEqual(f.sizeMode, .any)
        XCTAssertEqual(f.words, "size:>=5mb \"two words\" content:invoice")
        XCTAssertEqual(f.exclude, "\"not this\"")
        XCTAssertEqual(FilterSpec().render(), "")
        var bad = FilterSpec(); bad.sizeMode = .larger; bad.sizeA = "abc"
        XCTAssertEqual(bad.render(), "")                   // a bad number adds no filter
    }

    // MARK: themes

    func testEveryThemeKeepsWhiteTextReadableOnItsAccent() {
        func lum(_ c: Color) -> Double {
            let n = NSColor(c).usingColorSpace(.sRGB)!
            func f(_ v: CGFloat) -> Double { let x = Double(v); return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
            return 0.2126 * f(n.redComponent) + 0.7152 * f(n.greenComponent) + 0.0722 * f(n.blueComponent)
        }
        for t in AppTheme.allCases where t != .system {
            let ratio = 1.05 / (lum(t.accent) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(t.title) accent is too light for white text (ratio \(ratio))")
        }
    }

    func testThemeChoiceIsSavedAndBadValueFallsBack() {
        let d = UserDefaults.standard
        let old = d.string(forKey: "theme")
        defer { if let old { d.set(old, forKey: "theme") } else { d.removeObject(forKey: "theme") } }
        AppSettings.shared.theme = .aurora
        XCTAssertEqual(d.string(forKey: "theme"), "aurora")
        d.set("nonsense", forKey: "theme")
        XCTAssertEqual(AppTheme(rawValue: d.string(forKey: "theme") ?? "") ?? .system, .system)
        XCTAssertEqual(Set(AppTheme.allCases.map(\.title)).count, AppTheme.allCases.count)   // titles are unique
    }

    func testAboutTextCarriesTheBranding() {
        let text = AppInfo.credits().string
        XCTAssertTrue(text.contains(AppInfo.author))
        XCTAssertTrue(text.contains(AppInfo.tagline))
        XCTAssertTrue(AppInfo.fullName.contains(AppInfo.author))
        XCTAssertTrue(AppInfo.copyright.contains(AppInfo.author))
    }

    func testSecondaryTextIsReadableOnEveryThemeBackground() {
        // The window is the macOS material with the theme wash on top. The material is about
        // 14% grey in dark mode and 93% grey in light mode.
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lum(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b) }
        func rgb(_ c: Color) -> (Double, Double, Double) {
            let n = NSColor(c).usingColorSpace(.sRGB)!
            return (Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent))
        }
        for t in AppTheme.allCases where t != .system {
            let dark = t.isDark == true
            let base = dark ? 0.14 : 0.93
            let w = t.wash!, a = rgb(w.0), b = rgb(w.1)
            let op = t.washOpacity(frosted: true)
            // Worst case: the wash colour that sits closest to the text colour.
            for end in [a, b] {
                let bg = (end.0 * op + base * (1 - op), end.1 * op + base * (1 - op), end.2 * op + base * (1 - op))
                let ink = dark ? 1.0 : 0.0
                let alpha = 0.85 * 0.78        // Color.primary at 85% times the 78% of Color.soft
                let fg = (ink * alpha + bg.0 * (1 - alpha), ink * alpha + bg.1 * (1 - alpha), ink * alpha + bg.2 * (1 - alpha))
                let l1 = lum(fg.0, fg.1, fg.2), l2 = lum(bg.0, bg.1, bg.2)
                let ratio = (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(t.title): secondary text is too faint (ratio \(ratio))")
            }
        }
    }

    // MARK: columns

    func testColumnChoiceIsSavedAndBadValuesFallBack() {
        XCTAssertEqual(ResultColumn.decode(nil), ResultColumn.defaults)
        XCTAssertEqual(ResultColumn.decode(""), ResultColumn.defaults)
        XCTAssertEqual(ResultColumn.decode("nonsense,,x"), ResultColumn.defaults)
        let set: Set<ResultColumn> = [.name, .created, .kind]
        XCTAssertEqual(ResultColumn.decode(ResultColumn.encode(set)), set)
        XCTAssertEqual(ResultColumn.encode(set), "name,kind,created")      // always in column order
        XCTAssertEqual(Set(ResultColumn.allCases.map(\.title)).count, ResultColumn.allCases.count)
        // Every column can be sorted.
        XCTAssertNotNil(ResultColumn.created.sort)
        XCTAssertNotNil(ResultColumn.kind.sort)
        XCTAssertEqual(ResultColumn.size.sort, .size)
    }

    @MainActor func testTheLastColumnCannotBeHidden() {
        let m = AppModel.shared
        let keep = m.columns
        defer { m.setColumns(keep) }
        m.setColumns([.name])
        m.toggleColumn(.name)                  // hides the last column: refused by the menu, and the model keeps one
        m.setColumns([])                       // an empty set is ignored
        XCTAssertFalse(m.columns.isEmpty)
        m.toggleColumn(.created)
        XCTAssertTrue(m.columns.contains(.created))
    }

    func testTypeNames() {
        XCTAssertEqual(KindName.of(Hit(path: "/a/b", name: "b", isDir: true)), "Folder")
        XCTAssertEqual(KindName.of(Hit(path: "/a/Safari.app", name: "Safari.app", isDir: true)), "Application")
        XCTAssertTrue(KindName.of(Hit(path: "/a/x.pdf", name: "x.pdf", isDir: false)).lowercased().contains("pdf"))
        XCTAssertEqual(KindName.of(Hit(path: "/a/README", name: "README", isDir: false)), "Document")
    }

    @MainActor func testQuickSearchCardFollowsLightAndDarkMode() {
        XCTAssertNotEqual(Launcher.material, .hudWindow)        // always dark: unreadable in light mode
        XCTAssertNotEqual(Launcher.material, .toolTip)
        XCTAssertNotEqual(Launcher.material, .fullScreenUI)
    }

    func testHintTextColourFollowsTheAppearanceItIsDrawnIn() {
        func brightness(_ name: NSAppearance.Name) -> CGFloat {
            var v: CGFloat = 0
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                v = NSColor.softLabel.usingColorSpace(.sRGB)!.redComponent
            }
            return v
        }
        XCTAssertLessThan(brightness(.aqua), 0.2)        // dark text on a light window
        XCTAssertGreaterThan(brightness(.darkAqua), 0.8) // light text on a dark window
    }

    @MainActor func testQuickSearchPanelPutsTheKeyboardInTheSearchBox() {
        let launcher = Launcher.shared
        launcher.show()
        defer { launcher.hide() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
        guard let field = MenuSearchModel.shared.field, let window = field.window else {
            return XCTFail("the panel has no search field")
        }
        // The field editor is the first responder while a text field has the keyboard.
        XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === field,
                      "first responder is \(String(describing: window.firstResponder))")
    }

    func testLocationTrailListsEachFolderWithItsFullPath() {
        let t = Trail.folders(of: "/Users/me/Documents/Work/a.txt", home: "/Users/me")
        XCTAssertEqual(t.map(\.name), ["Home", "Documents", "Work"])
        XCTAssertEqual(t.map(\.path), ["/Users/me", "/Users/me/Documents", "/Users/me/Documents/Work"])
        XCTAssertEqual(Trail.folders(of: "/Users/meow/a", home: "/Users/me").map(\.name), ["Mac", "Users", "meow"])
        XCTAssertEqual(Trail.folders(of: "/a.txt", home: "/Users/me").map(\.path), ["/"])
        let long = Trail.folders(of: "/Users/me/a/b/c/d/e/f.txt", home: "/Users/me")
        XCTAssertEqual(Trail.short(long).map { $0?.name ?? "…" }, ["Home", "…", "c", "d", "e"])
    }

    func testExampleSearchesAreValidQueries() {
        for e in ExampleSearch.all {
            XCTAssertFalse(Query.parse(e.query, category: .all).isEmpty, e.query)
        }
    }

    func testNarrowListLeavesOutColumnsButKeepsTheName() {
        let all = Set(ResultColumn.allCases)
        XCTAssertEqual(ResultColumn.fitting(all, width: 1400), ResultColumn.allCases)
        XCTAssertEqual(ResultColumn.fitting(all, width: 640), [.name, .size, .modified, .created])
        XCTAssertEqual(ResultColumn.fitting(ResultColumn.defaults.union([.created]), width: 640), [.name, .size, .modified, .created])
        XCTAssertEqual(ResultColumn.fitting(all, width: 500), [.name, .size, .modified])
        XCTAssertEqual(ResultColumn.fitting([.path], width: 100), [.path])
    }
}
