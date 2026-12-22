import SwiftUI
import AppKit

/// State of the search box in the quick search panel. It uses the same engine as the main window.
@MainActor @Observable
final class MenuSearchModel {
    static let shared = MenuSearchModel()
    nonisolated static let limit = 8

    var text = "" { didSet { if text != oldValue { UsageStore.shared.noteQuery(text, category: category); run() } } }
    var category: Category = .all { didSet { if category != oldValue { UsageStore.shared.noteCategory(category); run() } } }
    var hits: [Hit] = []
    var total = 0
    var selected = 0
    var searched = false          // true once a search ran for the current text

    @ObservationIgnored private var cancel = Cancel()
    @ObservationIgnored weak var field: NSTextField?
    @ObservationIgnored private var gen = 0
    @ObservationIgnored var engine: SearchEngine = AppModel.shared.engine

    func reset() { text = ""; selected = 0 }

    /// Puts the keyboard in the search box. It runs on the next turn, when the panel is the key window.
    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let f = self?.field, let w = f.window else { return }
            w.makeFirstResponder(f)
        }
    }

    func move(_ d: Int) { selected = Self.clamp(selected, d, hits.count) }

    nonisolated static func clamp(_ selected: Int, _ delta: Int, _ count: Int) -> Int {
        count == 0 ? 0 : max(0, min(count - 1, selected + delta))
    }

    /// The search itself. It has no state, so a test can call it.
    nonisolated static func lookup(engine: SearchEngine, text: String, category: Category, cancel: Cancel) -> SearchOutput {
        let q = Query.parse(text, category: category)
        if q.isEmpty { return SearchOutput() }
        return engine.search(q, limit: limit, cancel: cancel, sort: SortSpec())
    }

    private func run() {
        gen += 1
        let myGen = gen
        cancel.cancel()
        let c = Cancel()
        cancel = c
        let (t, cat, eng) = (text, category, engine)
        if Query.parse(t, category: cat).isEmpty { hits = []; total = 0; selected = 0; searched = false; return }
        Task.detached(priority: .userInitiated) {
            let out = Self.lookup(engine: eng, text: t, category: cat, cancel: c)
            if c.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self, self.gen == myGen else { return }
                self.hits = out.hits
                self.total = out.total
                self.selected = 0
                self.searched = true
            }
        }
    }

    // MARK: actions

    var current: Hit? { hits.indices.contains(selected) ? hits[selected] : nil }

    func open(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.open)
        NSWorkspace.shared.open(URL(fileURLWithPath: h.path))
        Self.closeWindow()
    }

    func reveal(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.reveal)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: h.path)])
        Self.closeWindow()
    }

    /// Sends the text to the main window, which shows every result with sorting.
    func showAll() {
        let m = AppModel.shared
        m.setCategory(category)
        m.setQuery(text)
        Self.closeWindow()
        AppDelegate.shared?.showWindow()
    }

    static func closeWindow() { Launcher.shared.hide() }
}

struct MenuBarSearchView: View {
    var width: CGFloat = 400
    @State private var m = MenuSearchModel.shared
    @Environment(\.appTheme) private var theme
    let model = AppModel.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.soft)
                SearchField(
                    text: m.text,
                    focusTick: 0,
                    onChange: { m.text = $0 },
                    onMove: { m.move($0) },
                    onOpen: { NSEvent.modifierFlags.contains(.command) ? m.reveal() : m.open() },
                    onEscape: { if m.text.isEmpty { MenuSearchModel.closeWindow() } else { m.reset() } },
                    fontSize: 22,
                    onCreate: { m.field = $0 },
                    onAttach: { m.focusField() })
                    .frame(height: 30)
                if !m.text.isEmpty {
                    Button { m.reset(); m.focusField() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10)

            chips

            if m.hits.isEmpty {
                empty
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(m.hits.enumerated()), id: \.element.id) { i, h in
                        row(h, selected: i == m.selected)
                            .onTapGesture { m.selected = i; m.open(h) }
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 6)
                if m.total > m.hits.count {
                    Button { m.showAll() } label: {
                        Text("Show all \(m.total.formatted()) results in the window")
                            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.primary)
                    }
                    .buttonStyle(.plain).padding(.bottom, 6)
                }
            }

            Divider()
            if let h = m.current {
                LocationTrail(file: h.path, onOpen: { MenuSearchModel.closeWindow() })
                    .padding(.horizontal, 13).padding(.top, 8)
            }
            footer
        }
        .frame(width: width)

    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(Category.allCases) { c in
                    let on = m.category == c
                    Button { m.category = c; m.focusField() } label: {
                        Text(c.title).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Capsule().fill(on ? theme.accent : Color.primary.opacity(0.07)))
                            .foregroundStyle(on ? Color.white : Color.primary.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
        .padding(.bottom, 10)
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 4) {
            if m.searched {
                Text("No results").font(.system(size: 13, weight: .medium))
                Text("Try fewer words or another type.").font(.system(size: 11.5)).foregroundStyle(Color.soft)
            } else if case .ready = model.state {
                Text("Type to search").font(.system(size: 13, weight: .medium))
                Text("Return opens a file. ⌘Return shows it in Finder.").font(.system(size: 11.5)).foregroundStyle(Color.soft)
            } else {
                Text("The index is not ready").font(.system(size: 13, weight: .medium))
                Text(statusText).font(.system(size: 11.5)).foregroundStyle(Color.soft)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 22)
    }

    private func row(_ h: Hit, selected: Bool) -> some View {
        // Two folder names, so that files with the same name in different projects look different.
        let folder = Trail.folders(of: h.path).suffix(2).map(\.name).joined(separator: "/")
        return HStack(spacing: 9) {
            Image(nsImage: IconCache.shared.icon(for: h)).resizable().frame(width: 22, height: 22)
            Text(Highlight.name(h.name, terms: Query.parse(m.text, category: m.category).highlight, size: 13,
                                fill: selected ? Color.white.opacity(0.28) : theme.accent.opacity(0.22)))
                .font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(folder).font(.system(size: 11.5)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(selected ? Color.white.opacity(0.92) : Color.soft)
                .frame(maxWidth: 240, alignment: .trailing)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 10).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? theme.accent : Color.clear))
        .contentShape(Rectangle())
        .contextMenu {
            Button("Open") { m.open(h) }
            Button("Show in Finder") { m.reveal(h) }
            Button("Copy Path") { model.copyPath(h) }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if m.current != nil {
                KeyAction(title: "Open", key: "⏎") { m.open() }
                KeyAction(title: "Show in Finder", key: "⌘⏎") { m.reveal() }.padding(.leading, 6)
            } else {
                Text(statusText).font(.system(size: 11)).foregroundStyle(Color.soft).lineLimit(1)
            }
            Spacer()
            Button { AppDelegate.shared?.showWindow(); MenuSearchModel.closeWindow() } label: {
                Label("Open Window", systemImage: "macwindow").font(.system(size: 11.5))
            }
            .buttonStyle(.plain)
            Menu {
                Button("About \(AppInfo.shortName)") { MenuSearchModel.closeWindow(); AppInfo.showAbout() }
                Button("Settings…") {
                    MenuSearchModel.closeWindow()
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
                Button("Usage…") { MenuSearchModel.closeWindow(); UsageWindow.shared.show() }
                Button("Rebuild Index") { model.reindex(quiet: false, force: true) }
                Divider()
                Button("Quit \(AppInfo.shortName)") { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(Color.primary)
        }
        .padding(.horizontal, 18).padding(.vertical, 9)
    }

    private var statusText: String {
        switch model.state {
        case .loading: "Starting"
        case .indexing(let n): "Indexing \(n.formatted()) items"
        case .ready(let n): "\(n.formatted()) items indexed"
        }
    }
}
