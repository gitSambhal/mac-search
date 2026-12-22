import XCTest
import SwiftUI
@testable import Seek

/// Draws a sample window for each theme into PNG files. Runs only when SEEK_SHOTS names a folder.
@MainActor
final class ThemeShotTests: XCTestCase {
    struct Sample: View {
        let theme: AppTheme
        var body: some View {
            ZStack {
                Color(white: theme.appearance?.name == .aqua ? 0.97 : 0.12)
                ThemeBackdrop()
                VStack(alignment: .leading, spacing: 10) {
                    Text("report").font(.system(size: 24, weight: .light))
                    HStack(spacing: 6) {
                        ForEach(["All", "Folders", "Documents"], id: \.self) { n in
                            Text(n).font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(n == "All" ? theme.accent : Color.primary.opacity(0.07)))
                                .foregroundStyle(n == "All" ? Color.white : Color.primary.opacity(0.8))
                        }
                    }
                    ForEach(0..<3) { i in
                        HStack { Image(systemName: "doc"); Text(["Quarterly report.pdf", "report-final.docx", "reports"][i]); Spacer(); Text("2 MB").foregroundStyle(i == 0 ? Color.white.opacity(0.75) : .secondary) }
                            .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 32)
                            .foregroundStyle(i == 0 ? Color.white : Color.primary)
                            .background(RoundedRectangle(cornerRadius: 9).fill(i == 0 ? theme.accent : Color.clear))
                    }
                    Spacer()
                }.padding(16)
            }
            .environment(\.appTheme, theme)
            .environment(\.colorScheme, theme.appearance?.name == .aqua ? .light : .dark)
            .frame(width: 300, height: 150)
        }
    }

    func testDrawThemes() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_SHOTS"] else { throw XCTSkip("set SEEK_SHOTS=<folder>") }
        let list = Array(AppTheme.allCases.dropFirst())
        let grid = VStack(spacing: 8) {
            ForEach(0..<((list.count + 3) / 4), id: \.self) { r in
                HStack(spacing: 8) {
                    ForEach(Array(list[(r * 4)..<min(list.count, r * 4 + 4)]), id: \.id) { Sample(theme: $0) }
                }
            }
        }.padding(8).background(Color.gray)
        let picker = ThemePicker().frame(width: 460).padding().background(Color(white: 0.2)).environment(\.colorScheme, .dark)
        try render(picker, dir + "/picker.png")

        let r = ImageRenderer(content: grid)
        r.scale = 2
        let png = NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!
        try png.write(to: URL(fileURLWithPath: dir + "/themes.png"))
    }

    func testDrawColumns() throws {
        guard let dir = ProcessInfo.processInfo.environment["SEEK_SHOTS"] else { throw XCTSkip("set SEEK_SHOTS=<folder>") }
        let m = AppModel.shared
        let keep = m.columns
        m.columns = Set(ResultColumn.allCases)
        defer { m.columns = keep }
        func hit(_ n: String, _ dir: Bool = false) -> Hit {
            var h = Hit(path: "/Users/me/Documents/Projects/\(n)", name: n, isDir: dir)
            h.size = dir ? -1 : 2_400_000; h.mtime = Date(); h.btime = Date().addingTimeInterval(-86400 * 40)
            return h
        }
        let rows = VStack(spacing: 0) {
            ForEach(AppTheme.allCases.filter { [.sunset, .solarized, .mint, .obsidian].contains($0) }) { t in
                ZStack {
                    Color(white: t.isDark == false ? 0.95 : 0.12)
                    ThemeBackdrop()
                    VStack(spacing: 0) {
                        ColumnHeader(columns: ResultColumn.allCases)
                        ResultRow(hit: hit("Quarterly report.pdf"), selected: true, terms: ["report"], columns: ResultColumn.allCases)
                        ResultRow(hit: hit("reports", true), selected: false, terms: ["report"], columns: ResultColumn.allCases)
                        ResultRow(hit: hit("report-final.docx"), selected: false, terms: ["report"], columns: ResultColumn.allCases)
                    }.padding(.vertical, 6)
                }
                .environment(\.appTheme, t)
                .environment(\.colorScheme, t.isDark == false ? .light : .dark)
                .frame(width: 880, height: 150)
            }
        }
        try render(rows, dir + "/columns.png")
    }

    func render<V: View>(_ v: V, _ path: String) throws {
        let r = ImageRenderer(content: v); r.scale = 2
        try NSBitmapImageRep(cgImage: r.cgImage!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
