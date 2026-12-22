import AppKit
import Combine
import CoreServices
import Observation
import UniformTypeIdentifiers

enum SortMode: String, CaseIterable, Identifiable {
    case relevance, name, path, size, modified, kind, created
    var id: String { rawValue }
    var title: String {
        switch self {
        case .relevance: "Best Match"
        case .name: "Name"
        case .path: "Path"
        case .size: "Size (largest first)"
        case .modified: "Date Modified (newest first)"
        case .kind: "Type"
        case .created: "Date Created (newest first)"
        }
    }
}

enum IndexState: Equatable {
    case loading
    case indexing(Int)
    case ready(Int)
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var query = ""
    var category: Category = .all
    var results: [Hit] = []
    var total = 0
    var elapsedMs: Double? = nil
    var selected = 0
    var state: IndexState = .loading
    var refreshing = false
    var focusTick = 0
    var showHelp = false
    var listFocused = false
    var unreadable = 0
    var hasFDA = Access.hasFullDiskAccess()
    var bannerDismissed: Bool = UserDefaults.standard.bool(forKey: "bannerDismissed") {
        didSet { UserDefaults.standard.set(bannerDismissed, forKey: "bannerDismissed") }
    }
    @ObservationIgnored weak var searchField: NSTextField?
    var sort: SortMode = SortMode(rawValue: UserDefaults.standard.string(forKey: "sortMode") ?? "") ?? .relevance
    var sortAsc: Bool = UserDefaults.standard.object(forKey: "sortAsc") as? Bool ?? true
    var columns: Set<ResultColumn> = ResultColumn.decode(UserDefaults.standard.string(forKey: "columns"))
    var sortNote: String? = nil
    var listWidth: CGFloat = 0      // width of the result list, so the menu can name hidden columns
    var onboarded = UserDefaults.standard.bool(forKey: "onboarded")

    @ObservationIgnored var window: NSWindow?
    @ObservationIgnored let engine = SearchEngine()
    @ObservationIgnored private var cancel = Cancel()
    @ObservationIgnored private var gen = 0
    @ObservationIgnored private var watcher: FSWatcher?
    @ObservationIgnored private var indexGen = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored var settings = AppSettings.shared
    @ObservationIgnored private var settingsWatch: AnyCancellable?
    @ObservationIgnored private var lastConfig: IndexConfig?

    // MARK: Indexing

    func start() {
        // A running crawl already covers every change since it began, so overflow during a crawl needs no new crawl.
        engine.onOverflow = { [weak self] in Task { @MainActor in
            guard let self, !self.refreshing else { return }
            self.reindex(quiet: true)
        } }
        lastConfig = settings.config
        // A changed setting rebuilds the index one second after the last change.
        settingsWatch = settings.objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let c = self.settings.config
                if c != self.lastConfig {
                    self.lastConfig = c
                    self.bannerDismissed = false
                    self.reindex(quiet: false, force: true)
                }
            }
        reindex(quiet: false)
        timer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.refreshing { return }   // never start a second crawl while one runs
                let limit = max(2000, self.engine.count / 100)
                if self.engine.deltaCount > limit || self.engine.snapshotAge > 6 * 3600 { self.reindex(quiet: true) }
            }
        }
    }

    func reindex(quiet: Bool, force: Bool = false) {
        indexGen += 1
        let myGen = indexGen
        let cfg = settings.config
        let eng = engine
        eng.contentRoots = cfg.roots
        if !quiet && engine.count == 0 { state = .loading }
        refreshing = true
        let filter = CrawlFilter(cfg)

        Task.detached(priority: quiet ? .utility : .userInitiated) { [weak self] in
            var replayFrom: UInt64? = nil
            let fda = Access.hasFullDiskAccess()
            await MainActor.run { [weak self] in
                guard let self else { return }
                // A new grant or a lost grant shows the banner state again.
                if self.hasFDA != fda { self.bannerDismissed = false }
                self.hasFDA = fda
            }
            let uuid = VolumeID.uuid(for: cfg.home)

            // 1. Saved index: use it at once. If the volume and access are the same, replay
            //    the file system events since the crawl instead of reading every folder again.
            if !force, eng.count == 0, let loaded = Persistence.load(config: cfg) {
                let (cached, meta) = loaded
                eng.install(cached, crawlStart: .distantPast)
                let fresh = Date().timeIntervalSince(cached.builtAt) < 3 * 86400
                if fresh && !uuid.isEmpty && meta.volumeUUID == uuid && meta.fullDiskAccess == fda && meta.eventId > 0 {
                    replayFrom = meta.eventId
                }
                await MainActor.run { [weak self] in
                    guard let self, self.indexGen == myGen else { return }
                    self.state = .ready(eng.count)
                    self.unreadable = meta.unreadable
                    self.runSearch()
                }
            }

            // 2. Live watcher. It starts before the crawl so no change is lost.
            let startId = FSEventsGetCurrentEventId()
            let since = replayFrom
            await MainActor.run { [weak self] in
                guard let self, self.indexGen == myGen else { return }
                self.watcher?.stop()
                self.watcher = FSWatcher(roots: cfg.roots,
                                         since: since ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)) { events in
                    eng.apply(events: events, filter: filter)
                }
            }
            if replayFrom != nil {
                await MainActor.run { [weak self] in self?.refreshing = false }
                return
            }

            // 3. Full crawl.
            let start = Date()
            var last = Date.distantPast
            let snap = Crawler.crawl(config: cfg) { n in
                if Date().timeIntervalSince(last) > 0.15 {
                    last = Date()
                    Task { @MainActor [weak self] in
                        guard let self, self.indexGen == myGen else { return }
                        if eng.count == 0 { self.state = .indexing(n) }
                    }
                }
            }
            let stale = await MainActor.run { [weak self] in self?.indexGen != myGen }
            if stale { return }
            eng.install(snap, crawlStart: start)
            Persistence.save(snap, meta: IndexMeta(config: cfg, eventId: startId, volumeUUID: uuid,
                                                   fullDiskAccess: fda, unreadable: snap.unreadable,
                                                   legacyFolders: snap.legacyFolders))
            await MainActor.run { [weak self] in
                guard let self, self.indexGen == myGen else { return }
                self.state = .ready(eng.count)
                self.unreadable = snap.unreadable
                self.refreshing = false
                self.runSearch()
            }
        }
    }

    // MARK: Searching

    func setQuery(_ s: String) {
        if s == query { return }
        query = s
        UsageStore.shared.noteQuery(s, category: category)
        runSearch()
    }

    func setColumns(_ set: Set<ResultColumn>) {
        guard !set.isEmpty else { return }
        columns = set
        UserDefaults.standard.set(ResultColumn.encode(set), forKey: "columns")
        // A sort on a column that is now hidden would confuse the user, so the list goes back to best match.
        if let m = ResultColumn.allCases.first(where: { $0.sort == sort }), !set.contains(m), sort != .relevance { selectSort(.relevance) }
        if set.contains(.created) { for i in results.indices.prefix(120) { ensureMeta(at: i) } }
    }

    func toggleColumn(_ c: ResultColumn) {
        var set = columns
        if set.contains(c) { set.remove(c) } else { set.insert(c) }
        setColumns(set)
    }

    func setCategory(_ c: Category) {
        category = c
        UsageStore.shared.noteCategory(c)
        runSearch()
    }

    static func naturalAscending(_ m: SortMode) -> Bool { m == .name || m == .path || m == .kind || m == .relevance }

    /// Menu and shortcut use: same sort again reverses it.
    func selectSort(_ m: SortMode) {
        if m == sort && m != .relevance { sortAsc.toggle() }
        else { sort = m; sortAsc = Self.naturalAscending(m) }
        sortChanged()
    }

    /// Column header click: natural direction, then reversed, then back to best match.
    func clickSort(_ m: SortMode) {
        if m != sort { sort = m; sortAsc = Self.naturalAscending(m) }
        else if sortAsc == Self.naturalAscending(m) { sortAsc.toggle() }
        else { sort = .relevance; sortAsc = true }
        sortChanged()
    }

    private func sortChanged() {
        UserDefaults.standard.set(sort.rawValue, forKey: "sortMode")
        UserDefaults.standard.set(sortAsc, forKey: "sortAsc")
        runSearch(keepSelection: true)
    }

    var sortLabel: String {
        switch sort {
        case .relevance: return "Best Match"
        case .name: return "Name " + (sortAsc ? "A–Z" : "Z–A")
        case .path: return "Path " + (sortAsc ? "A–Z" : "Z–A")
        case .size: return sortAsc ? "Size, smallest first" : "Size, largest first"
        case .modified: return sortAsc ? "Date, oldest first" : "Date, newest first"
        case .kind: return "Type " + (sortAsc ? "A–Z" : "Z–A")
        case .created: return sortAsc ? "Created, oldest first" : "Created, newest first"
        }
    }

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "onboarded")
        onboarded = true
        start()
        focusSearch()
    }

    func runSearch(keepSelection: Bool = false) {
        gen += 1
        let myGen = gen
        cancel.cancel()
        let c = Cancel()
        cancel = c
        let q = Query.parse(query, category: category)
        if q.isEmpty {
            results = []; total = 0; elapsedMs = nil; selected = 0; sortNote = nil
            return
        }
        let eng = engine
        let spec = SortSpec(mode: sort, ascending: sortAsc)
        let keep = keepSelection ? current?.path : nil
        let isContent = q.content != nil
        Task.detached(priority: .userInitiated) { [weak self] in
            if isContent {   // each Spotlight search starts a process, so wait for a pause in typing
                try? await Task.sleep(nanoseconds: 250_000_000)
                if c.isCancelled { return }
            }
            let t0 = DispatchTime.now().uptimeNanoseconds
            let out = eng.search(q, limit: 1000, cancel: c, sort: spec)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            if c.isCancelled { return }
            await MainActor.run { [weak self] in
                guard let self, self.gen == myGen else { return }
                self.results = out.hits
                self.total = out.total
                self.elapsedMs = ms
                self.sortNote = out.note
                self.selected = out.hits.firstIndex { $0.path == keep } ?? 0
                QuickLook.shared.refresh()
            }
        }
    }

    var highlightTerms: [String] { Query.parse(query, category: category).highlight }

    // MARK: Selection and actions

    var current: Hit? { results.indices.contains(selected) ? results[selected] : nil }

    func move(_ d: Int) {
        guard !results.isEmpty else { return }
        select(max(0, min(results.count - 1, selected + d)))
    }

    func select(_ i: Int) {
        selected = i
        QuickLook.shared.refresh()
    }

    /// A click on a row takes focus from the search field so Space can preview.
    func focusList() {
        listFocused = true
        window?.makeFirstResponder(nil)
    }

    /// True when the keys belong to the result list. A click in the search field does not tell the
    /// model, so a text cursor in the window wins over the flag.
    func listOwnsKeys(in w: NSWindow) -> Bool {
        if w.firstResponder is NSTextView { listFocused = false }
        return listFocused
    }

    /// Put the cursor back in the search field, after the existing text.
    func returnToField() {
        listFocused = false
        guard let f = searchField, let w = f.window else { return }
        w.makeFirstResponder(f)
        if let ed = f.currentEditor() { ed.selectedRange = NSRange(location: (ed.string as NSString).length, length: 0) }
    }

    func focusSearch() { listFocused = false; focusTick += 1 }

    func ensureMeta(at i: Int) {
        guard results.indices.contains(i), results[i].mtime == nil || (columns.contains(.created) && results[i].btime == nil) else { return }
        var h = results[i]
        if h.fillMeta() { results[i] = h } else { results.remove(at: i); if selected >= results.count { selected = max(0, results.count - 1) } }
    }

    func open(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.open)
        NSWorkspace.shared.open(URL(fileURLWithPath: h.path))
    }

    func reveal(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.reveal)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: h.path)])
    }

    func copyPath(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.copy)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(h.path, forType: .string)
    }

    func copyName(_ h: Hit) {
        UsageStore.shared.noteAction(.copy)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(h.name, forType: .string)
    }

    func copyFile(_ h: Hit? = nil) {
        guard let h = h ?? current else { return }
        UsageStore.shared.noteAction(.copy)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([URL(fileURLWithPath: h.path) as NSURL])
    }

    func trash(_ h: Hit) {
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: h.path), resultingItemURL: nil)
            results.removeAll { $0.path == h.path }
            selected = min(selected, max(0, results.count - 1))
        } catch {
            NSSound.beep()
        }
    }
}

@MainActor
final class IconCache {
    static let shared = IconCache()
    private var cache: [String: NSImage] = [:]

    func icon(for h: Hit) -> NSImage {
        let key: String
        if h.isDir { key = h.name.lowercased().hasSuffix(".app") ? h.path : "dir" }
        else { key = "." + (h.name as NSString).pathExtension.lowercased() }
        if let i = cache[key] { return i }
        let img: NSImage
        if h.isDir && key != "dir" { img = NSWorkspace.shared.icon(forFile: h.path) }
        else if h.isDir { img = NSWorkspace.shared.icon(for: .folder) }
        else {
            let ext = String(key.dropFirst())
            img = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
        }
        cache[key] = img
        return img
    }
}
