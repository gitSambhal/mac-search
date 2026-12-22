import XCTest
import SwiftUI
@testable import Seek

/// Draws the real windows (with the AppKit controls) in light and dark mode into PNG files.
/// Runs only when SEEK_SHOTS names a folder.
@MainActor
final class WindowShotTests: XCTestCase {
    func shot<V: View>(_ v: V, size: CGSize, appearance: NSAppearance.Name, to path: String) throws {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: appearance)
        let host = NSHostingView(rootView: v)
        host.frame = NSRect(origin: .zero, size: size)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    func hits() -> [Hit] {
        ["Quarterly report.pdf", "report-final.docx", "reports", "notes.txt"].enumerated().map { i, n in
            var h = Hit(path: "/Users/me/Documents/Projects/\(n)", name: n, isDir: n == "reports")
            h.size = h.isDir ? -1 : 2_400_000; h.mtime = Date(); h.btime = Date().addingTimeInterval(-86400 * 40)
            return h
        }
    }

    func testDrawWindows() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_SHOTS"] else { throw XCTSkip("set SEEK_SHOTS=<folder>") }
        let m = AppModel.shared, s = AppSettings.shared
        let keep = (m.query, m.results, m.state, m.onboarded, s.theme)
        defer { (m.query, m.results, m.state, m.onboarded, s.theme) = keep }
        m.onboarded = true
        m.query = "report"; m.results = hits(); m.total = 4; m.state = .ready(2_270_533); m.selected = 0
        for (name, ap, theme) in [("sys-light", NSAppearance.Name.aqua, AppTheme.system), ("sys-dark", .darkAqua, .system),
                                  ("paper", .aqua, .paper), ("sunset", .darkAqua, .sunset)] {
            s.theme = theme
            try shot(ThemedRoot { ContentView() }, size: CGSize(width: 820, height: 420), appearance: ap, to: dir + "/win-\(name).png")
        }
        m.query = ""; m.results = []
        s.theme = .system
        try shot(ThemedRoot { ContentView() }, size: CGSize(width: 820, height: 420), appearance: .aqua, to: dir + "/win-empty-light.png")
        try shot(ThemedRoot { ContentView() }, size: CGSize(width: 640, height: 440), appearance: .darkAqua, to: dir + "/win-empty-small-dark.png")

        let keepColumns = m.columns, keepElapsed = m.elapsedMs, keepCategory = m.category
        defer { (m.columns, m.elapsedMs, m.category) = (keepColumns, keepElapsed, keepCategory) }
        m.columns = Set(ResultColumn.allCases)
        m.query = "report"; m.results = hits(); m.elapsedMs = 2.1
        try shot(ThemedRoot { ContentView() }, size: CGSize(width: 640, height: 440), appearance: .aqua, to: dir + "/win-small-all-columns.png")
        m.query = "zzz size:>1gb"; m.results = []; m.total = 0; m.category = .images
        try shot(ThemedRoot { ContentView() }, size: CGSize(width: 820, height: 420), appearance: .aqua, to: dir + "/win-none-light.png")
        try shot(ThemedRoot { OnboardingView() }, size: CGSize(width: 820, height: 600), appearance: .aqua, to: dir + "/onboarding-light.png")
        try shot(ThemedRoot { ThemePicker().padding(22) }, size: CGSize(width: 560, height: 1500), appearance: .aqua, to: dir + "/appearance-light.png")
    }

    func testDrawOtherScreens() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_SHOTS"] else { throw XCTSkip("set SEEK_SHOTS=<folder>") }
        let q = MenuSearchModel.shared
        let m = AppModel.shared
        let keep = (q.text, q.hits, q.total, m.columns)
        defer { (q.text, q.hits, q.total, m.columns) = keep }
        let keepTheme = AppSettings.shared.theme
        defer { AppSettings.shared.theme = keepTheme }
        AppSettings.shared.theme = .system
        q.hits = hits(); q.total = 40; q.selected = 0
        for (n, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            try shot(ThemedRoot { LauncherView() }.padding(1), size: CGSize(width: 642, height: 340), appearance: ap, to: dir + "/launcher-\(n).png")
            try shot(ThemedRoot { SettingsWindow() }, size: CGSize(width: 560, height: 640), appearance: ap, to: dir + "/settings-\(n).png")
            try shot(ThemedRoot { FilterForm(spec: .constant(FilterSpec()), close: {}) }, size: CGSize(width: 420, height: 460), appearance: ap, to: dir + "/filters-\(n).png")
        }
        q.text = "report"
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))   // let the real search finish first
        q.hits = (0..<8).map { i in
            var h = Hit(path: "/Users/me/Projects/app\(i)/src/report-\(i).js", name: "report-\(i).js", isDir: false)
            h.size = 10; return h
        }
        q.total = 40; q.selected = 0
        try shot(ThemedRoot { LauncherView() }.padding(1), size: CGSize(width: 642, height: 520), appearance: .aqua, to: dir + "/launcher-full-light.png")
        q.text = ""
        q.hits = []
        try shot(ThemedRoot { LauncherView() }.padding(1), size: CGSize(width: 642, height: 220), appearance: .aqua, to: dir + "/launcher-empty-light.png")
    }
}

extension WindowShotTests {
    /// Pictures for the README and the web page, with made-up files only.
    func testDrawReadmePictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_README_SHOTS"] else { throw XCTSkip("set SEEK_README_SHOTS=<folder>") }
        let m = AppModel.shared, q = MenuSearchModel.shared, s = AppSettings.shared
        let keep = (m.query, m.results, m.state, m.onboarded, m.hasFDA, m.total, m.elapsedMs, s.theme)
        defer { (m.query, m.results, m.state, m.onboarded, m.hasFDA, m.total, m.elapsedMs, s.theme) = keep; q.text = ""; q.hits = [] }
        func file(_ path: String, _ bytes: Int64, _ days: Double) -> Hit {
            var h = Hit(path: NSHomeDirectory() + "/" + path, name: (path as NSString).lastPathComponent, isDir: bytes < 0)
            h.size = bytes; h.mtime = Date().addingTimeInterval(-days * 86400); h.btime = h.mtime
            return h
        }
        let files = [
            file("Documents/Finance/Annual report 2026.pdf", 2_400_000, 1),
            file("Documents/Finance/report-summary.xlsx", 84_000, 2),
            file("Documents/Projects/reports", -1, 4),
            file("Documents/Projects/atlas/report-template.docx", 41_000, 9),
            file("Downloads/bug-report.png", 612_000, 12),
            file("Developer/atlas/src/report.swift", 6_300, 15),
            file("Developer/atlas/docs/reporting.md", 3_100, 30),
            file("Pictures/Scans/report-card.jpg", 1_900_000, 90),
        ]
        // A test run has no app bundle, so load the icon that the app would show.
        let keepIcon = NSApplication.shared.applicationIconImage
        defer { NSApp.applicationIconImage = keepIcon }
        NSApp.applicationIconImage = NSImage(contentsOfFile: (dir as NSString).appendingPathComponent("icon.png"))
        m.onboarded = true; m.hasFDA = true
        m.query = "report"; m.results = files; m.total = 128; m.elapsedMs = 6.4; m.state = .ready(1_842_875); m.selected = 0
        s.theme = .graphite
        try shot(ThemedRoot { ContentView() }, size: CGSize(width: 960, height: 520), appearance: .darkAqua, to: dir + "/main.png")

        s.theme = .graphite
        q.text = "report"
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        q.hits = Array(files.prefix(6)); q.total = 128; q.selected = 0
        try shot(ThemedRoot { LauncherView() }, size: CGSize(width: 640, height: 390), appearance: .darkAqua, to: dir + "/quick.png")

        var date = Date().addingTimeInterval(-29 * 86400)
        let store = UsageStore(file: nil, settle: 60, now: { date })
        for day in 0..<30 {
            for i in 0..<(4 + (day * 7) % 13) {
                date = Calendar.current.date(bySettingHour: 9 + (i * 3 + day) % 11, minute: 0, second: 0,
                                             of: Date().addingTimeInterval(Double(day - 29) * 86400))!
                store.newSearch()
                store.noteQuery("q\(i)", category: [Category.all, .all, .all, .documents, .images, .code][(i + day) % 6])
                store.noteAction([UsageAction.open, .open, .open, .reveal, .preview, .copy][(i + day) % 6])
            }
        }
        date = Date()
        s.theme = .graphite
        try shot(ThemedRoot { UsageView(store: store) }, size: CGSize(width: 700, height: 800), appearance: .darkAqua, to: dir + "/usage.png")
    }
}

extension WindowShotTests {
    /// Click a row, then click the search field: Space must type a space there, not open the preview.
    func testClickInSearchFieldTakesKeysFromTheList() {
        let m = AppModel.shared
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        w.isReleasedWhenClosed = false
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        w.contentView?.addSubview(field)
        let keep = m.listFocused
        defer { m.listFocused = keep; w.close() }

        m.listFocused = true
        w.makeFirstResponder(nil)
        XCTAssertTrue(m.listOwnsKeys(in: w))

        w.makeFirstResponder(field)
        XCTAssertFalse(m.listOwnsKeys(in: w))
        XCTAssertFalse(m.listFocused)
    }
}
