import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Window chrome

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

struct WindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.styleMask.insert(.fullSizeContentView)
            w.isMovableByWindowBackground = true
            w.isOpaque = false
            w.backgroundColor = .clear
            w.isReleasedWhenClosed = false
            w.collectionBehavior.insert(.moveToActiveSpace)
            AppModel.shared.window = w
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
}

extension NSColor {
    /// Hint text. It is built with a provider, so it follows light and dark mode each time it is drawn.
    /// `labelColor.withAlphaComponent` would freeze the colour to the mode of the moment it was made.
    static let softLabel = NSColor(name: nil) { ap in
        ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.6) : NSColor.black.withAlphaComponent(0.6)
    }
}

// MARK: - Search field

final class AttachingTextField: NSTextField {
    var onAttach: () -> Void = {}
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { onAttach() }
    }
}

struct SearchField: NSViewRepresentable {
    let text: String
    let focusTick: Int
    let onChange: (String) -> Void
    let onMove: (Int) -> Void
    let onOpen: () -> Void
    let onEscape: () -> Void
    var fontSize: CGFloat = 24
    /// Gives the caller the AppKit field, so it can move the keyboard focus to it.
    var onCreate: (NSTextField) -> Void = { AppModel.shared.searchField = $0 }

    /// Runs when the field is in a window. Before that, the field cannot take the keyboard.
    var onAttach: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = AttachingTextField()
        f.onAttach = onAttach
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: fontSize, weight: .light)
        f.placeholderAttributedString = NSAttributedString(string: "Search files and folders", attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .light),
            .foregroundColor: NSColor.softLabel])
        f.cell?.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        f.delegate = context.coordinator
        onCreate(f)
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        if context.coordinator.lastTick != focusTick {
            context.coordinator.lastTick = focusTick
            DispatchQueue.main.async {
                f.window?.makeFirstResponder(f)
                f.currentEditor()?.selectAll(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField
        var lastTick = -1
        init(_ p: SearchField) { parent = p }

        func controlTextDidChange(_ obj: Notification) {
            if let f = obj.object as? NSTextField { parent.onChange(f.stringValue) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveDown(_:)): parent.onMove(1); return true
            case #selector(NSResponder.moveUp(_:)): parent.onMove(-1); return true
            case #selector(NSResponder.pageDown(_:)): parent.onMove(8); return true
            case #selector(NSResponder.pageUp(_:)): parent.onMove(-8); return true
            case #selector(NSResponder.insertNewline(_:)): parent.onOpen(); return true
            case #selector(NSResponder.cancelOperation(_:)): parent.onEscape(); return true
            default: return false
            }
        }
    }
}

// MARK: - App icon

/// The app's own icon, as the bundle has it. The picture includes a margin around the tile.
struct AppIconView: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Main view

struct ContentView: View {
    let model = AppModel.shared

    var body: some View {
        ZStack {
            VisualEffect()
            ThemeBackdrop()
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    AppIconView(size: 36)
                    SearchField(
                        text: model.query,
                        focusTick: model.focusTick,
                        onChange: { model.setQuery($0) },
                        onMove: { model.move($0) },
                        onOpen: { model.open() },
                        onEscape: {
                            if model.query.isEmpty { NSApp.hide(nil) } else { model.setQuery("") }
                        })
                        .frame(height: 34)
                    if !model.query.isEmpty {
                        Button { model.setQuery(""); model.focusSearch() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Color.faint)
                        }
                        .buttonStyle(.plain)
                    }
                    Button { model.showHelp.toggle() } label: {
                        Image(systemName: "questionmark.circle").foregroundStyle(Color.faint)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { model.showHelp }, set: { model.showHelp = $0 })) { HelpView() }
                }
                .padding(.horizontal, 18)
                .padding(.top, 34)
                .padding(.bottom, 10)

                ChipBar()
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)

                UnreadableBanner()

                Divider().opacity(0.5)

                if model.results.isEmpty {
                    EmptyState()
                } else {
                    GeometryReader { g in
                        let cols = ResultColumn.fitting(model.columns, width: g.size.width)
                        VStack(spacing: 0) {
                            ColumnHeader(columns: cols)
                            ResultList(columns: cols)
                        }
                        .onAppear { model.listWidth = g.size.width }
                        .onChange(of: g.size.width) { _, w in model.listWidth = w }
                    }
                }

                Divider().opacity(0.5)
                if let hit = model.current { SelectionBar(hit: hit) }
                StatusBar()
            }
        }
        .background(WindowAccessor())
        .ignoresSafeArea()
        .frame(minWidth: 640, minHeight: 440)
        .overlay { if !model.onboarded { OnboardingView() } }
        .onAppear { model.focusSearch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.focusSearch()
        }
    }
}

// MARK: - Chips

struct ChipBar: View {
    let model = AppModel.shared
    @Environment(\.appTheme) private var theme
    var body: some View {
        HStack(spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Category.allCases) { c in
                        CategoryTab(category: c, on: model.category == c, accent: theme.accent) {
                            model.setCategory(c); model.focusSearch()
                        }
                    }
                }
            }
            FilterButton()
            Menu {
                Section("Sort by") {
                    ForEach(SortMode.allCases) { m in
                        Button { model.selectSort(m) } label: {
                            if model.sort == m { Label(m.title, systemImage: "checkmark") } else { Text(m.title) }
                        }
                    }
                }
                Menu("Columns") { ColumnMenuItems() }
            } label: {
                Label("View", systemImage: "slider.horizontal.3").font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .tint(Color.primary)
            .help("Sorted by \(model.sortLabel). Change the sort order or the columns.")
        }
    }
}

struct CategoryTab: View {
    let category: Category
    let on: Bool
    let accent: Color
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(category.title)
                .font(.system(size: 12, weight: on ? .semibold : .regular))
                .padding(.horizontal, 7.5).padding(.vertical, 4)
                .background(Capsule().fill(on ? accent : Color.primary.opacity(hover ? 0.08 : 0)))
                .foregroundStyle(on ? Color.white : Color.primary.opacity(0.85))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - Results

struct ResultList: View {
    let model = AppModel.shared
    let columns: [ResultColumn]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    let terms = model.highlightTerms
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { i, hit in
                        ResultRow(hit: hit, selected: i == model.selected, terms: terms, columns: columns)
                            .id(hit.id)
                            .onTapGesture(count: 2) { model.select(i); model.open(hit) }
                            .onTapGesture { model.select(i); model.focusList() }
                            .contextMenu { RowMenu(hit: hit) }
                            .onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: hit.path)) ?? NSItemProvider() }
                            .onAppear { model.ensureMeta(at: i) }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .onChange(of: model.selected) { _, _ in
                if let h = model.current { proxy.scrollTo(h.id) }
            }
            .onChange(of: model.results.first?.id) { _, _ in
                if let h = model.results.first { proxy.scrollTo(h.id, anchor: .top) }
            }
        }
    }
}

struct RowMenu: View {
    let hit: Hit
    let model = AppModel.shared
    var body: some View {
        Button("Quick Look") { model.select(model.results.firstIndex { $0.path == hit.path } ?? model.selected); QuickLook.shared.show() }
        Button("Open") { model.open(hit) }
        Button("Reveal in Finder") { model.reveal(hit) }
        Divider()
        Button("Copy Path") { model.copyPath(hit) }
        Button("Copy Name") { model.copyName(hit) }
        Button("Copy File") { model.copyFile(hit) }
        Divider()
        Button("Move to Trash", role: .destructive) { model.trash(hit) }
    }
}

struct ResultRow: View {
    @Environment(\.appTheme) private var theme
    let model = AppModel.shared
    let hit: Hit
    let selected: Bool
    let terms: [String]
    let columns: [ResultColumn]
    @State private var hover = false

    static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: IconCache.shared.icon(for: hit))
                .resizable()
                .interpolation(.high)
                .frame(width: 24, height: 24)
            ForEach(columns) { c in
                cell(c)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? theme.accent : (hover ? Color.primary.opacity(0.06) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }

    private var soft: Color { selected ? Color.white.opacity(0.92) : Color.soft }

    @ViewBuilder private func cell(_ c: ResultColumn) -> some View {
        switch c {
        case .name:
            Text(highlighted).font(.system(size: 13.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .path:
            Text(displayPath).font(.system(size: 11.5)).foregroundStyle(soft).lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .kind:
            Text(KindName.of(hit)).font(.system(size: 11.5)).foregroundStyle(soft).lineLimit(1)
                .frame(width: c.width, alignment: .leading)
        case .size:
            Text(hit.size >= 0 ? ByteCountFormatter.string(fromByteCount: hit.size, countStyle: .file) : (hit.isDir ? "Folder" : ""))
                .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(soft)
                .frame(width: c.width, alignment: .trailing)
        case .modified:
            Text(hit.mtime.map { Self.dateFormat.string(from: $0) } ?? "").font(.system(size: 11.5)).foregroundStyle(soft)
                .frame(width: c.width, alignment: .trailing)
        case .created:
            Text(hit.btime.map { Self.dateFormat.string(from: $0) } ?? "").font(.system(size: 11.5)).foregroundStyle(soft)
                .frame(width: c.width, alignment: .trailing)
        }
    }

    var displayPath: String {
        let parent = (hit.path as NSString).deletingLastPathComponent
        let home = NSHomeDirectory()
        if parent == home { return "~" }
        if parent.hasPrefix(home + "/") { return "~" + parent.dropFirst(home.count) }
        return parent
    }

    var highlighted: AttributedString {
        Highlight.name(hit.name, terms: terms, size: 14, fill: selected ? Color.white.opacity(0.28) : theme.accent.opacity(0.22))
    }
}

// MARK: - Empty state, help, status

/// A ready made search that the empty screen offers.
struct ExampleSearch: Identifiable {
    let title: String
    let query: String
    var id: String { query }
    static let all = [
        ExampleSearch(title: "Changed today", query: "dm:today"),
        ExampleSearch(title: "Larger than 100 MB", query: "size:>100mb"),
        ExampleSearch(title: "PDF files", query: "ext:pdf"),
        ExampleSearch(title: "Screenshots from the last 7 days", query: "screenshot dm:last7days"),
    ]
}

struct EmptyState: View {
    let model = AppModel.shared
    var body: some View {
        VStack(spacing: 12) {
            Spacer()
            if model.query.isEmpty && model.category == .all {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Type part of a file name").font(.system(size: 17, weight: .semibold))
                    Text("Or start with one of these searches.").font(.system(size: 12)).foregroundStyle(Color.soft)
                        .padding(.bottom, 10)
                    ForEach(ExampleSearch.all) { ExampleRow(example: $0) }
                }
                .frame(width: 440)
            } else if case .ready = model.state {
                if model.elapsedMs == nil {
                    Text("Searching").font(.title3).foregroundStyle(Color.soft)
                } else {
                    Text("No results").font(.system(size: 17, weight: .semibold))
                    Text("Try fewer words, or remove a limit.").font(.system(size: 12)).foregroundStyle(Color.soft)
                    HStack(spacing: 8) {
                        if model.category != .all {
                            Button("Search All Types") { model.setCategory(.all); model.focusSearch() }
                        }
                        if FilterSpec.split(model.query).activeCount > 0 {
                            Button("Clear Filters") {
                                model.setQuery(FilterSpec.split(model.query).words)
                                model.focusSearch()
                            }
                        }
                    }
                }
            } else {
                ProgressView()
                Text("The first index is not ready yet").foregroundStyle(Color.soft)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ExampleRow: View {
    let example: ExampleSearch
    let model = AppModel.shared
    @State private var hover = false

    var body: some View {
        Button { model.setQuery(example.query); model.focusSearch() } label: {
            HStack {
                Text(example.title).font(.system(size: 13))
                Spacer()
                Text(example.query).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Color.soft)
            }
            .padding(.horizontal, 10).frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hover ? 0.1 : 0.04)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

struct HelpView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Search syntax").font(.headline)
            Group {
                row("two words", "Both words must be in the name")
                row("\"exact phrase\"", "Words in this order")
                row("-draft", "Leave out names with this word")
                row("ext:pdf,png  or  *.pdf", "Only these file types")
                row("kind:folder  |  kind:file", "Only folders or only files")
                row("in:~/Documents", "Only inside this folder")
                row("src/main  |  path:text", "Match the full path")
                row("inv*2024   a?c", "Wildcards for the whole name")
                row("size:>10mb  size:1kb..5mb", "File size")
                row("dm:today  dm:last7days  dm:2026-12-19", "Date modified")
                row("case:Report", "Match the exact case")
                row("word:cat", "Match a whole word")
                row("regex:^img_[0-9]+", "POSIX regular expression")
                row("content:invoice", "Text inside files (Spotlight)")
            }
            Divider()
            Text("↑ ↓ choose   ⏎ open   ⌘⏎ show in Finder\nClick a result, then Space to preview (⌘Y also works)\n⌘C copy file   ⇧⌘C copy path   ⌘1-8 filters\n⌥⌘1-4 sort by name, path, size, date")
                .font(.system(size: 11)).foregroundStyle(Color.soft)
            Text("Show or hide \(AppInfo.shortName) from anywhere: \(AppSettings.shared.hotkeyLabel)")
                .font(.system(size: 11)).foregroundStyle(Color.soft)
        }
        .padding(16)
        .frame(width: 460)
    }
    func row(_ a: String, _ b: String) -> some View {
        HStack(alignment: .top) {
            Text(a).font(.system(size: 11.5, design: .monospaced)).frame(width: 235, alignment: .leading)
            Text(b).font(.system(size: 12)).foregroundStyle(Color.soft)
        }
    }
}

struct UnreadableBanner: View {
    let model = AppModel.shared
    var body: some View {
        if model.unreadable > 0 && !model.hasFDA && !model.bannerDismissed, case .ready = model.state {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
                Text("\(model.unreadable.formatted()) folders could not be read. Allow Full Disk Access to include them, then restart \(AppInfo.shortName).")
                    .font(.system(size: 12))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Open Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
                .controlSize(.small)
                Button { model.bannerDismissed = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.soft)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.14)))
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }
}

/// The selected file: where it is, and what you can do with it.
struct SelectionBar: View {
    let model = AppModel.shared
    let hit: Hit
    var body: some View {
        HStack(spacing: 14) {
            LocationTrail(file: hit.path, onSearchIn: { folder in
                var spec = FilterSpec.split(model.query)
                spec.folder = folder
                model.setQuery(spec.render())
                model.focusSearch()
            })
            KeyAction(title: "Open", key: "⏎") { model.open(hit) }
            KeyAction(title: "Show in Finder", key: "⌘⏎") { model.reveal(hit) }
            KeyAction(title: "Preview", key: "⌘Y") { QuickLook.shared.toggle() }
        }
        .padding(.horizontal, 11)
        .padding(.top, 8)
    }
}

struct StatusBar: View {
    let model = AppModel.shared
    var body: some View {
        HStack(spacing: 8) {
            if let ms = model.elapsedMs {
                Text("\(model.total.formatted()) results").fontWeight(.medium)
                Text(String(format: "%.1f ms", ms)).foregroundStyle(Color.soft)
                if let note = model.sortNote {
                    Text(note).foregroundStyle(.orange).lineLimit(1)
                } else if model.total > model.results.count && model.total > 1000 {
                    Text("showing first \(model.results.count.formatted())").foregroundStyle(Color.soft)
                }
            }
            Spacer()
            switch model.state {
            case .loading:
                ProgressView().controlSize(.mini)
                Text("Starting")
            case .indexing(let n):
                ProgressView().controlSize(.mini)
                Text("Indexing \(n.formatted()) items")
            case .ready(let n):
                if model.refreshing { ProgressView().controlSize(.mini) }
                else { Circle().fill(Color.green).frame(width: 7, height: 7) }
                Text("\(n.formatted()) items")
            }
            Button { UsageWindow.shared.show() } label: { Image(systemName: "chart.bar") }
                .buttonStyle(.plain)
                .help("Show how much you search")
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.soft)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var s = AppSettings.shared
    let model = AppModel.shared
    @State private var loginOn = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("Where to look") {
                Toggle("Entire disk", isOn: $s.entireDisk)
                Toggle("Applications folders", isOn: $s.includeApps).disabled(s.entireDisk)
                Toggle("External drives", isOn: $s.includeExternal)
            }
            Section("What to include") {
                Toggle("Hidden files", isOn: $s.includeHidden)
                Toggle("Inside app and package bundles", isOn: $s.includePackages)
                Toggle("Skip node_modules, .git and similar", isOn: $s.skipDevFolders)
            }
            Section("Startup and shortcut") {
                Toggle("Start \(AppInfo.shortName) at login", isOn: Binding(
                    get: { loginOn },
                    set: { v in
                        do {
                            if v { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                            loginError = nil
                        } catch { loginError = error.localizedDescription }
                        loginOn = SMAppService.mainApp.status == .enabled
                    }))
                if let e = loginError { Text(e).font(.caption).foregroundStyle(.orange) }
                Toggle("Show \(AppInfo.shortName) in the Dock", isOn: $s.showInDock)
                Text("Turn this off to run \(AppInfo.shortName) from the menu bar only.").font(.caption).foregroundStyle(Color.soft)
                HStack {
                    Text("Shortcut")
                    Spacer()
                    Button(s.recordingHotkey ? "Press the new keys…" : s.hotkeyLabel) { s.recordingHotkey.toggle() }
                    Button("Reset") {
                        s.recordingHotkey = false
                        s.hotkeyCode = 49; s.hotkeyMods = 4096 | 2048; s.hotkeyLabel = "⌃⌥Space"
                    }
                }
                Toggle("The shortcut opens the quick search panel", isOn: $s.hotkeyOpensQuickSearch)
                Text("Turn this off and the shortcut shows the full window instead. A click on the menu bar icon always opens the quick search panel.")
                    .font(.caption).foregroundStyle(Color.soft)
            }
            Section {
                HStack {
                    Button("Rebuild Index") { model.reindex(quiet: false, force: true) }
                    Button("Open Full Disk Access Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
                Text("Give \(AppInfo.shortName) Full Disk Access to find files in protected folders. Changes to the index settings apply by themselves about a second after you make them.")
                    .font(.caption).foregroundStyle(Color.soft)
            }
        }
        .formStyle(.grouped)
    }
}

/// The Settings window: one tab for the index and the shortcut, one for the look.
struct SettingsWindow: View {
    var body: some View {
        TabView {
            SettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            ScrollView {
                ThemePicker().padding(22)
            }
            .tabItem { Label("Appearance", systemImage: "paintpalette") }
        }
        .frame(width: 560, height: 600)
    }
}


// MARK: - First start

struct OnboardingView: View {
    @Environment(\.appTheme) private var theme
    @ObservedObject var s = AppSettings.shared
    let model = AppModel.shared

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    AppIconView(size: 64)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Welcome to \(AppInfo.fullName)").font(.system(size: 26, weight: .semibold))
                        Text("Choose what \(AppInfo.shortName) indexes. You can change this later in Settings.")
                            .foregroundStyle(Color.soft)
                    }
                }
                GroupBox("Where to look") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("", selection: $s.entireDisk) {
                            Text("Home folder and Applications (fast, recommended)").tag(false)
                            Text("Entire disk (more items and a longer first index)").tag(true)
                        }
                        .pickerStyle(.radioGroup).labelsHidden()
                        Toggle("External drives", isOn: $s.includeExternal)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox("What to include") {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Hidden files", isOn: $s.includeHidden)
                        Toggle("Inside app and package bundles", isOn: $s.includePackages)
                        Toggle("Skip node_modules, .git and similar folders", isOn: $s.skipDevFolders)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox("Protected folders") {
                    HStack {
                        Text("Give \(AppInfo.shortName) Full Disk Access to find files in Mail, Safari and other protected folders. Restart \(AppInfo.shortName) after you allow it.")
                            .font(.callout).foregroundStyle(Color.soft)
                        Spacer()
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                    }.padding(6)
                }
                HStack {
                    Text("Show or hide \(AppInfo.shortName) anywhere with ⌃⌥Space").font(.callout).foregroundStyle(Color.soft)
                    Spacer()
                    Button("Start Indexing") { model.finishOnboarding() }
                        .keyboardShortcut(.defaultAction).controlSize(.large)
                }
            }
            .padding(28)
            .frame(maxWidth: 560)
        }
    }
}

// MARK: - Menus

struct SeekCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About \(AppInfo.shortName)") { AppInfo.showAbout() }
            Button("Usage…") { UsageWindow.shared.show() }.keyboardShortcut("u", modifiers: [.command, .shift])
        }
        CommandMenu("Search") {
            ForEach(Array(Category.allCases.enumerated()), id: \.element.id) { i, c in
                Button(c.title) { AppModel.shared.setCategory(c); AppModel.shared.focusSearch() }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
            }
            Divider()
            Menu("Columns") { ColumnMenuItems() }
            Menu("Sort By") {
                Button("Name") { AppModel.shared.selectSort(.name) }.keyboardShortcut("1", modifiers: [.option, .command])
                Button("Path") { AppModel.shared.selectSort(.path) }.keyboardShortcut("2", modifiers: [.option, .command])
                Button("Size") { AppModel.shared.selectSort(.size) }.keyboardShortcut("3", modifiers: [.option, .command])
                Button("Date Modified") { AppModel.shared.selectSort(.modified) }.keyboardShortcut("4", modifiers: [.option, .command])
                Button("Type") { AppModel.shared.selectSort(.kind) }.keyboardShortcut("5", modifiers: [.option, .command])
                Button("Date Created") { AppModel.shared.selectSort(.created) }.keyboardShortcut("6", modifiers: [.option, .command])
                Button("Best Match") { AppModel.shared.selectSort(.relevance) }.keyboardShortcut("0", modifiers: [.option, .command])
            }
            Divider()
            Button("Focus Search Field") { AppModel.shared.focusSearch() }.keyboardShortcut("f", modifiers: .command)
            Button("Clear Search") { AppModel.shared.setQuery(""); AppModel.shared.focusSearch() }.keyboardShortcut("k", modifiers: .command)
        }
        CommandMenu("Theme") { ThemeMenuItems() }
        CommandMenu("Result") {
            Button("Quick Look") { QuickLook.shared.toggle() }.keyboardShortcut("y", modifiers: .command)
            Button("Open") { AppModel.shared.open() }
            Button("Show in Finder") { AppModel.shared.reveal() }
            Button("Copy Path") { AppModel.shared.copyPath() }
        }
        CommandMenu("Index") {
            Button("Rebuild Index") { AppModel.shared.reindex(quiet: false, force: true) }.keyboardShortcut("r", modifiers: [.command, .shift])
        }
    }
}


// MARK: - Column header

struct ColumnHeader: View {
    @Environment(\.appTheme) private var theme
    let model = AppModel.shared
    let columns: [ResultColumn]

    var body: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: 24, height: 1)
            ForEach(columns) { c in
                head(c)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .contextMenu { ColumnMenuItems() }
    }

    @ViewBuilder private func head(_ c: ResultColumn) -> some View {
        let align: Alignment = (c == .size || c == .modified || c == .created) ? .trailing : .leading
        Group {
            if let mode = c.sort { cell(c.title, mode) } else { plain(c.title) }
        }
        .frame(width: c.width, alignment: align)
        .frame(maxWidth: c.width == nil ? .infinity : nil, alignment: align)
    }

    private func plain(_ title: String) -> some View {
        Text(title).lineLimit(1).font(.system(size: 11)).foregroundStyle(Color.soft)
    }

    func cell(_ title: String, _ mode: SortMode) -> some View {
        let on = model.sort == mode
        return Button { model.clickSort(mode); model.focusSearch() } label: {
            HStack(spacing: 3) {
                Text(title).lineLimit(1)
                if on { Image(systemName: model.sortAsc ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
            }
            .font(.system(size: 11, weight: on ? .semibold : .regular))
            .foregroundStyle(on ? Color.primary : Color.soft)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(title)")
    }
}
