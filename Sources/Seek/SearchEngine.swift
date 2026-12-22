import Foundation
import Darwin
import CoreServices

// MARK: - Query

enum KindFilter { case any, file, dir }

struct Query {
    struct Term { var bytes: [UInt8]; var raw: [UInt8]; var negated: Bool; var path: Bool; var glob: Bool }
    var terms: [Term] = []
    var exts: [[UInt8]] = []
    var kind: KindFilter = .any
    var scopes: [[UInt8]] = []
    var highlight: [String] = []
    var caseSensitive = false
    var wholeWord = false
    var regexes: [String] = []
    var sizeMin: Int64 = -1          // bytes, -1 means no limit
    var sizeMax: Int64 = -1
    var dateMin: Int64 = Int64.min   // seconds since 1970
    var dateMax: Int64 = Int64.max
    var content: String? = nil

    var needsStat: Bool { sizeMin >= 0 || sizeMax >= 0 || dateMin != Int64.min || dateMax != Int64.max }
    var isEmpty: Bool {
        terms.isEmpty && exts.isEmpty && kind == .any && scopes.isEmpty && regexes.isEmpty && !needsStat && content == nil
    }

    static func norm(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    static func tokens(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quoted = false
        for ch in text {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == " " && !quoted {
                if !cur.isEmpty { out.append(cur); cur = "" }
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    // MARK: size and date values

    static func parseBytes(_ s: String) -> Int64? {
        var num = "", unit = ""
        for c in s {
            if c.isNumber || c == "." { if unit.isEmpty { num.append(c) } else { return nil } } else { unit.append(c) }
        }
        guard let v = Double(num) else { return nil }
        let m: Double
        switch unit {
        case "", "b": m = 1
        case "k", "kb": m = 1024
        case "m", "mb": m = 1024 * 1024
        case "g", "gb": m = 1024 * 1024 * 1024
        case "t", "tb": m = 1024 * 1024 * 1024 * 1024
        default: return nil
        }
        return Int64(v * m)
    }

    /// size:>10mb  size:<=1kb  size:1mb..5mb  size:500kb
    static func parseSize(_ s: String) -> (Int64, Int64)? {
        if let r = s.range(of: "..") {
            let a = String(s[..<r.lowerBound]), b = String(s[r.upperBound...])
            let lo: Int64? = a.isEmpty ? 0 : parseBytes(a)
            let hi: Int64? = b.isEmpty ? -1 : parseBytes(b)
            guard let lo, let hi else { return nil }
            return (lo, hi)
        }
        for op in [">=", "<=", ">", "<", "="] where s.hasPrefix(op) {
            guard let v = parseBytes(String(s.dropFirst(op.count))) else { return nil }
            switch op {
            case ">": return (v + 1, -1)
            case ">=": return (v, -1)
            case "<": return v > 0 ? (0, v - 1) : nil
            case "<=": return (0, v)
            default: return (v, v)
            }
        }
        guard let v = parseBytes(s) else { return nil }
        return (v, v)
    }

    /// dm:today  dm:yesterday  dm:last7days  dm:last30days  dm:thismonth  dm:thisyear  dm:2026-12-19  dm:>2026-01-01
    static func parseDate(_ s: String, now: Date = Date()) -> (Int64, Int64)? {
        let cal = Calendar.current
        let startToday = cal.startOfDay(for: now)
        func secs(_ d: Date) -> Int64 { Int64(d.timeIntervalSince1970) }
        func dayRange(_ d: Date) -> (Int64, Int64) {
            let st = cal.startOfDay(for: d)
            return (secs(st), secs(cal.date(byAdding: .day, value: 1, to: st)!) - 1)
        }
        switch s {
        case "today": return dayRange(now)
        case "yesterday": return dayRange(cal.date(byAdding: .day, value: -1, to: now)!)
        case "last7days", "thisweek", "week": return (secs(cal.date(byAdding: .day, value: -7, to: startToday)!), Int64.max)
        case "last30days": return (secs(cal.date(byAdding: .day, value: -30, to: startToday)!), Int64.max)
        case "thismonth", "month":
            if let i = cal.dateInterval(of: .month, for: now) { return (secs(i.start), Int64.max) }
            return nil
        case "thisyear", "year":
            if let i = cal.dateInterval(of: .year, for: now) { return (secs(i.start), Int64.max) }
            return nil
        default: break
        }
        var op = ""
        var body = s
        for o in [">=", "<=", ">", "<", "="] where s.hasPrefix(o) { op = o; body = String(s.dropFirst(o.count)); break }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        guard let d = f.date(from: body) else { return nil }
        let (lo, hi) = dayRange(d)
        switch op {
        case ">": return (hi + 1, Int64.max)
        case ">=": return (lo, Int64.max)
        case "<": return (Int64.min, lo - 1)
        case "<=": return (Int64.min, hi)
        default: return (lo, hi)
        }
    }

    /// Syntax: words (all must match), "exact phrase", -exclude, ext:pdf,png, *.pdf, kind:folder,
    /// in:~/Documents, path:text, text/with/slash, size:>10mb, dm:today, case:Word, word:cat,
    /// wild*card?, regex:^img_[0-9]+, content:word
    static func parse(_ text: String, category: Category) -> Query {
        var q = Query()
        for tok in tokens(text) {
            var t = tok
            var neg = false
            if t.hasPrefix("-") && t.count > 1 { neg = true; t.removeFirst() }
            var lower = norm(t)
            while true {
                if lower.hasPrefix("case:") { q.caseSensitive = true; t = String(t.dropFirst(5)); lower = norm(t) }
                else if lower.hasPrefix("word:") { q.wholeWord = true; t = String(t.dropFirst(5)); lower = norm(t) }
                else { break }
            }
            if t.isEmpty { continue }
            func addExts(_ list: String) {
                for e in list.split(whereSeparator: { $0 == "," || $0 == ";" }) {
                    var x = String(e)
                    if x.hasPrefix(".") { x.removeFirst() }
                    if !x.isEmpty { q.exts.append(Array(norm(x).utf8)) }
                }
            }
            if lower.hasPrefix("ext:") { addExts(String(lower.dropFirst(4))); continue }
            if lower.hasPrefix("kind:") {
                switch lower.dropFirst(5) {
                case "folder", "dir", "d", "directory": q.kind = .dir
                case "file", "f": q.kind = .file
                default: break
                }
                continue
            }
            if lower.hasPrefix("in:") {
                var p = String(t.dropFirst(3))
                if p.hasPrefix("~") { p = NSHomeDirectory() + p.dropFirst() }
                while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
                if !p.isEmpty { q.scopes.append(Array(norm(p).utf8)) }
                continue
            }
            if lower.hasPrefix("size:") {
                if let (lo, hi) = parseSize(String(lower.dropFirst(5))) { q.sizeMin = lo; q.sizeMax = hi }
                continue
            }
            if lower.hasPrefix("dm:") || lower.hasPrefix("datemodified:") {
                let v = String(lower[lower.index(after: lower.firstIndex(of: ":")!)...])
                if let (lo, hi) = parseDate(v) { q.dateMin = lo; q.dateMax = hi }
                continue
            }
            if lower.hasPrefix("regex:") {
                let r = String(t.dropFirst(6))
                if !r.isEmpty { q.regexes.append(r) }
                continue
            }
            if lower.hasPrefix("content:") {
                let w = String(t.dropFirst(8))
                if !w.isEmpty { q.content = w }
                continue
            }
            if lower.hasPrefix("*.") && !lower.dropFirst(2).contains("*") && !lower.dropFirst(2).contains("?") && !neg {
                addExts(String(lower.dropFirst(2)))
                continue
            }
            var isPath = false
            var body = lower
            if lower.hasPrefix("path:") { isPath = true; body = String(lower.dropFirst(5)) }
            else if lower.contains("/") { isPath = true }
            if body.isEmpty { continue }
            let glob = !neg && !isPath && (body.contains("*") || body.contains("?"))
            q.terms.append(Term(bytes: Array(body.utf8), raw: Array(t.precomposedStringWithCanonicalMapping.utf8),
                                negated: neg, path: isPath, glob: glob))
            if !neg && !isPath {
                if glob { q.highlight += t.split(whereSeparator: { $0 == "*" || $0 == "?" }).map(String.init) }
                else { q.highlight.append(t) }
            }
        }
        if category == .folders { q.kind = .dir }
        else if !category.exts.isEmpty && q.exts.isEmpty { q.exts = category.exts.map { Array($0.utf8) } }
        return q
    }
}

enum Category: String, CaseIterable, Identifiable {
    case all, folders, documents, images, code, media, archives, apps
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .folders: "Folders"
        case .documents: "Documents"
        case .images: "Images"
        case .code: "Code"
        case .media: "Audio & Video"
        case .archives: "Archives"
        case .apps: "Apps"
        }
    }
    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .folders: "folder"
        case .documents: "doc.text"
        case .images: "photo"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .media: "play.rectangle"
        case .archives: "archivebox"
        case .apps: "app.dashed"
        }
    }
    var exts: [String] {
        switch self {
        case .documents: ["pdf", "doc", "docx", "txt", "rtf", "md", "pages", "xls", "xlsx", "numbers", "ppt", "pptx", "key", "csv", "epub"]
        case .images: ["png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "tiff", "bmp", "raw", "psd", "ai", "sketch", "fig"]
        case .code: ["swift", "js", "ts", "tsx", "jsx", "py", "rb", "go", "rs", "java", "kt", "c", "h", "cpp", "hpp", "cs", "php", "sh", "json", "yaml", "yml", "toml", "html", "css", "sql"]
        case .media: ["mp3", "m4a", "wav", "flac", "aac", "mp4", "mov", "mkv", "avi", "webm"]
        case .archives: ["zip", "tar", "gz", "tgz", "rar", "7z", "dmg", "iso", "pkg"]
        case .apps: ["app"]
        default: []
        }
    }
}

// MARK: - Results

struct Hit: Identifiable, Hashable {
    let path: String
    let name: String
    var isDir: Bool
    var size: Int64 = -1
    var mtime: Date? = nil
    var btime: Date? = nil        // creation date, read from the disk when the column is shown
    var id: String { path }

    mutating func fillMeta() -> Bool {
        var st = stat()
        if lstat(path, &st) != 0 { return false }
        isDir = (st.st_mode & S_IFMT) == S_IFDIR
        size = isDir ? -1 : Int64(st.st_size)
        mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
        btime = Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec))
        return true
    }
}

struct SearchOutput {
    var hits: [Hit] = []
    var total = 0
    var note: String? = nil       // set when a sort covers only the first results
    var fallback = false          // true when hits are in best-match order, not the asked order
}

struct SortSpec {
    var mode: SortMode = .relevance
    var ascending = true
}

private struct PathKey { var id: UInt32; var bytes: [UInt8] }

/// Merge sorted chunks and keep the first `limit` items.
private func mergeTop<T>(_ chunks: [[T]], limit: Int, less: (T, T) -> Bool) -> [T] {
    var heads = [Int](repeating: 0, count: chunks.count)
    var out: [T] = []
    out.reserveCapacity(limit)
    while out.count < limit {
        var best = -1
        for c in 0..<chunks.count where heads[c] < chunks[c].count {
            if best < 0 || less(chunks[c][heads[c]], chunks[best][heads[best]]) { best = c }
        }
        if best < 0 { break }
        out.append(chunks[best][heads[best]])
        heads[best] += 1
    }
    return out
}

final class Cancel {
    private let lock = NSLock()
    private var flag = false
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
}

struct DeltaEntry {
    let path: String
    let name: String
    let lowerName: [UInt8]
    let lowerPath: [UInt8]
    let isDir: Bool
    let depth: Int
    let addedAt: Date
}

// MARK: - Needles (query bytes in stable memory)

final class Needles {
    struct N { let p: UnsafePointer<UInt8>; let n: Int }
    var nameTerms: [N] = []      // text to find inside the name (for a wildcard term: its longest plain part)
    var nameRaw: [N] = []        // same terms with the typed case, for case:
    var nameGlob: [N?] = []      // full wildcard pattern when the term has * or ?
    var globOnly: [N] = []       // wildcard terms with no plain part, such as "??"
    var negTerms: [N] = []
    var pathTerms: [N] = []
    var negPath: [N] = []
    var exts: [N] = []
    var scopes: [N] = []
    var regexes: [UnsafeMutablePointer<regex_t>] = []
    var invalidRegex = false
    var caseSensitive = false
    var wholeWord = false
    var hasExtras = false
    var sizeMin: Int64 = -1, sizeMax: Int64 = -1
    var dateMin: Int64 = Int64.min, dateMax: Int64 = Int64.max
    var needsStat = false
    var anchor = -1
    var anchorN: N? = nil
    var anchorIsExt = false
    var kind = 0
    var needsPath = false
    private var allocs: [UnsafeMutablePointer<UInt8>] = []

    private func make(_ b: [UInt8]) -> N {
        let p = UnsafeMutablePointer<UInt8>.allocate(capacity: max(b.count, 1))
        b.withUnsafeBufferPointer { if let s = $0.baseAddress { p.initialize(from: s, count: b.count) } }
        allocs.append(p)
        return N(p: UnsafePointer(p), n: b.count)
    }

    static func longestLiteral(_ b: [UInt8]) -> [UInt8] {
        var best: [UInt8] = [], cur: [UInt8] = []
        for c in b {
            if c == 42 || c == 63 { if cur.count > best.count { best = cur }; cur = [] } else { cur.append(c) }
        }
        return cur.count > best.count ? cur : best
    }

    init(_ q: Query) {
        for t in q.terms {
            switch (t.negated, t.path) {
            case (false, false):
                if t.glob {
                    let lit = Self.longestLiteral(t.bytes)
                    let full = make(t.bytes)
                    if lit.isEmpty { globOnly.append(full) }
                    else { nameTerms.append(make(lit)); nameRaw.append(make(lit)); nameGlob.append(full) }
                } else {
                    nameTerms.append(make(t.bytes)); nameRaw.append(make(t.raw)); nameGlob.append(nil)
                }
            case (true, false): negTerms.append(make(t.bytes))
            case (false, true): pathTerms.append(make(t.bytes))
            case (true, true): negPath.append(make(t.bytes))
            }
        }
        exts = q.exts.map { make($0) }
        scopes = q.scopes.map { make($0) }
        kind = q.kind == .any ? 0 : (q.kind == .file ? 1 : 2)
        needsPath = !pathTerms.isEmpty || !negPath.isEmpty || !scopes.isEmpty
        caseSensitive = q.caseSensitive
        wholeWord = q.wholeWord
        sizeMin = q.sizeMin; sizeMax = q.sizeMax; dateMin = q.dateMin; dateMax = q.dateMax
        needsStat = q.needsStat
        for pat in q.regexes {
            let re = UnsafeMutablePointer<regex_t>.allocate(capacity: 1)
            if regcomp(re, pat, REG_EXTENDED | REG_ICASE | REG_NOSUB) == 0 { regexes.append(re) }
            else { re.deallocate(); invalidRegex = true }
        }
        hasExtras = caseSensitive || wholeWord || nameGlob.contains { $0 != nil } || !globOnly.isEmpty || !regexes.isEmpty
        var best = 0
        for (i, t) in nameTerms.enumerated() where t.n > best { best = t.n; anchor = i }
        if anchor >= 0 { anchorN = nameTerms[anchor] }
        else if nameTerms.isEmpty && q.exts.count == 1 {
            // ".ext" plus the 0 end mark finds names that end with this type
            anchorN = make(Array(".".utf8) + q.exts[0] + [0])
            anchorIsExt = true
        }
    }

    deinit {
        for p in allocs { p.deallocate() }
        for r in regexes { regfree(r); r.deallocate() }
    }
}

/// True when the lowercase name ends with one of the wanted file types.
@inline(__always)
func extMatches(_ exts: [Needles.N], _ np: UnsafePointer<UInt8>, _ len: Int) -> Bool {
    var dot = len - 1
    while dot >= 0 && np[dot] != 46 { dot -= 1 }
    if dot < 0 { return false }
    let el = len - dot - 1
    for x in exts where x.n == el && memcmp(np + dot + 1, x.p, el) == 0 { return true }
    return false
}

/// Path terms, excluded path terms and folder scopes, checked on a lowercase full path.
func pathMatches(_ nd: Needles, _ pp: UnsafePointer<UInt8>, _ pn: Int) -> Bool {
    for t in nd.pathTerms where findBytes(pp, pn, t.p, t.n) < 0 { return false }
    for t in nd.negPath where findBytes(pp, pn, t.p, t.n) >= 0 { return false }
    if !nd.scopes.isEmpty {
        for sc in nd.scopes where sc.n <= pn && memcmp(pp, sc.p, sc.n) == 0 {
            if sc.n == pn || pp[sc.n] == 47 || pp[sc.n - 1] == 47 { return true }
        }
        return false
    }
    return true
}

/// Wildcard match on the whole name: * is any run, ? is one byte.
func globMatch(_ pat: UnsafePointer<UInt8>, _ pn: Int, _ s: UnsafePointer<UInt8>, _ sn: Int) -> Bool {
    var pi = 0, si = 0, star = -1, mark = 0
    while si < sn {
        if pi < pn && (pat[pi] == 63 || pat[pi] == s[si]) && pat[pi] != 42 { pi += 1; si += 1 }
        else if pi < pn && pat[pi] == 42 { star = pi; mark = si; pi += 1 }
        else if star >= 0 { pi = star + 1; mark += 1; si = mark }
        else { return false }
    }
    while pi < pn && pat[pi] == 42 { pi += 1 }
    return pi == pn
}

@inline(__always) func isWordByte(_ c: UInt8) -> Bool { (c >= 48 && c <= 57) || (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c >= 0x80 }

func hasWord(_ hay: UnsafePointer<UInt8>, _ hn: Int, _ nd: UnsafePointer<UInt8>, _ nn: Int) -> Bool {
    var from = 0
    while from < hn {
        let r = findBytes(hay + from, hn - from, nd, nn)
        if r < 0 { return false }
        let p = from + r
        let before = p == 0 || !isWordByte(hay[p - 1])
        let after = p + nn >= hn || !isWordByte(hay[p + nn])
        if before && after { return true }
        from = p + 1
    }
    return false
}

/// Wildcard, whole word, case and regex checks on one name. `np` must end with a 0 byte.
func extraChecks(_ nd: Needles, np: UnsafePointer<UInt8>, len: Int, op: UnsafePointer<UInt8>, olen: Int) -> Bool {
    for g in nd.nameGlob { if let g, !globMatch(g.p, g.n, np, len) { return false } }
    for g in nd.globOnly where !globMatch(g.p, g.n, np, len) { return false }
    if nd.wholeWord {
        for (i, t) in nd.nameTerms.enumerated() where nd.nameGlob[i] == nil && !hasWord(np, len, t.p, t.n) { return false }
    }
    if nd.caseSensitive {
        for (i, t) in nd.nameRaw.enumerated() where nd.nameGlob[i] == nil && findBytes(op, olen, t.p, t.n) < 0 { return false }
    }
    for re in nd.regexes {
        if regexec(re, UnsafeRawPointer(np).assumingMemoryBound(to: CChar.self), 0, nil, 0) != 0 { return false }
    }
    return true
}

func statMatches(_ st: stat, isDir: Bool, _ nd: Needles) -> Bool {
    if (nd.sizeMin >= 0 || nd.sizeMax >= 0) {
        if isDir { return false }
        let sz = Int64(st.st_size)
        if nd.sizeMin >= 0 && sz < nd.sizeMin { return false }
        if nd.sizeMax >= 0 && sz > nd.sizeMax { return false }
    }
    let m = Int64(st.st_mtimespec.tv_sec)
    return m >= nd.dateMin && m <= nd.dateMax
}

@inline(__always)
func findBytes(_ hay: UnsafePointer<UInt8>, _ hn: Int, _ nd: UnsafePointer<UInt8>, _ nn: Int) -> Int {
    if nn > hn { return -1 }
    guard let r = memmem(hay, hn, nd, nn) else { return -1 }
    return UnsafeRawPointer(hay).distance(to: UnsafeRawPointer(r))
}

@inline(__always)
func rankTier(_ np: UnsafePointer<UInt8>, _ len: Int, pos: Int, needle: Int) -> UInt64 {
    if pos < 0 { return 3 }
    if pos == 0 { return len == needle ? 0 : 1 }
    let c = np[pos - 1]
    let alnum = (c >= 48 && c <= 57) || (c >= 97 && c <= 122) || c >= 0x80
    return alnum ? 3 : 2
}

// MARK: - Chunk scanner

struct ChunkScanner {
    let s: Snapshot
    let nd: Needles
    let limit: Int
    // Local copies: reading class properties in the hot loop costs atomic refcount traffic.
    let lower: UnsafeMutablePointer<UInt8>
    let nameOff: UnsafeMutablePointer<UInt32>
    let flagsP: UnsafeMutablePointer<UInt8>
    let depthP: UnsafeMutablePointer<UInt8>
    let fsizeP: UnsafeMutablePointer<UInt64>
    let mtimeP: UnsafeMutablePointer<UInt32>
    let nameTerms: [Needles.N]
    let negTerms: [Needles.N]
    let exts: [Needles.N]
    let anchor: Int
    let anchorN: Needles.N?
    let anchorIsExt: Bool
    let kind: Int
    let needsPath: Bool
    var keys: [UInt64] = []
    var worst: UInt64 = .max
    var total = 0
    var pathBuf: [UInt8] = []
    var chain: [Int] = []
    var collect = false
    var ids: [UInt32] = []

    init(s: Snapshot, nd: Needles, limit: Int) {
        self.s = s; self.nd = nd; self.limit = limit
        lower = s.lower; nameOff = s.nameOff; flagsP = s.flags; depthP = s.depth; fsizeP = s.fsize; mtimeP = s.mtime
        nameTerms = nd.nameTerms; negTerms = nd.negTerms; exts = nd.exts; anchor = nd.anchor
        anchorN = nd.anchorN; anchorIsExt = nd.anchorIsExt; kind = nd.kind; needsPath = nd.needsPath
        keys.reserveCapacity(min(limit * 2, 4096))
    }

    mutating func buildPath(_ e: Int) {
        pathBuf.removeAll(keepingCapacity: true)
        chain.removeAll(keepingCapacity: true)
        var cur = UInt32(e)
        while cur != NONE { chain.append(Int(cur)); cur = s.parent[Int(cur)] }
        for idx in chain.reversed() {
            if !pathBuf.isEmpty && pathBuf[pathBuf.count - 1] != 47 { pathBuf.append(47) }
            let o = Int(s.nameOff[idx])
            let n = Int(s.nameOff[idx + 1]) - 1 - o
            pathBuf.append(contentsOf: UnsafeBufferPointer(start: s.lower + o, count: n))
        }
    }

    mutating func eval(_ e: Int, anchorPos: Int) {
        let fl = flagsP[e]
        if fl & F.root != 0 { return }
        let isDir = fl & F.dir != 0
        if kind == 1 && isDir { return }
        if kind == 2 && !isDir { return }
        let off = Int(nameOff[e])
        let len = Int(nameOff[e + 1]) - 1 - off
        let np = UnsafePointer(lower + off)

        if !exts.isEmpty && !extMatches(exts, np, len) { return }
        for (i, t) in nameTerms.enumerated() where i != anchor {
            if findBytes(np, len, t.p, t.n) < 0 { return }
        }
        for t in negTerms where findBytes(np, len, t.p, t.n) >= 0 { return }
        if needsPath {
            buildPath(e)
            let ok: Bool = pathBuf.withUnsafeBufferPointer { pathMatches(nd, $0.baseAddress!, $0.count) }
            if !ok { return }
        }

        if nd.hasExtras {
            let op: UnsafePointer<UInt8>
            var ol = len
            if nd.caseSensitive && fl & F.orig != 0 {
                op = UnsafePointer(s.orig + Int(s.origOff[e]))
                ol = Int(strlen(UnsafeRawPointer(op).assumingMemoryBound(to: CChar.self)))
            } else { op = np }
            if !extraChecks(nd, np: np, len: len, op: op, olen: ol) { return }
        }
        if nd.needsStat {
            if nd.sizeMin >= 0 || nd.sizeMax >= 0 {
                if isDir { return }
                let sz = Int64(clamping: fsizeP[e])
                if nd.sizeMin >= 0 && sz < nd.sizeMin { return }
                if nd.sizeMax >= 0 && sz > nd.sizeMax { return }
            }
            let m = Int64(mtimeP[e])
            if m < nd.dateMin || m > nd.dateMax { return }
        }

        total += 1
        if collect { ids.append(UInt32(e)) }
        let needleLen = anchor >= 0 ? nameTerms[anchor].n : 0
        let tier = rankTier(np, len, pos: anchorPos, needle: needleLen)
        let cost = min(len + Int(depthP[e]) * 3, 0xFFFF)
        let key = tier << 48 | UInt64(cost) << 32 | UInt64(e)
        if key < worst {
            keys.append(key)
            if keys.count >= limit * 4 { trim() }
        }
    }

    mutating func trim() {
        keys.sort()
        if keys.count > limit { keys.removeSubrange(limit...) }
        if keys.count == limit { worst = keys[limit - 1] }
    }

    mutating func scanAnchored(_ e0: Int, _ e1: Int, _ cancel: Cancel) {
        let start = Int(nameOff[e0]), end = Int(nameOff[e1])
        let a = anchorN!
        var pos = start
        var e = e0
        var iter = 0
        while pos < end {
            iter &+= 1
            if iter & 1023 == 0 && cancel.isCancelled { return }
            guard let r = memmem(lower + pos, end - pos, a.p, a.n) else { break }
            let h = UnsafeRawPointer(lower).distance(to: UnsafeRawPointer(r))
            // Walk a few entries first (dense hits), then binary search (sparse hits).
            var steps = 0
            while steps < 6 && e + 1 < e1 && Int(nameOff[e + 1]) <= h { e += 1; steps += 1 }
            if e + 1 < e1 && Int(nameOff[e + 1]) <= h {
                var lo = e + 1, hi = e1 - 1
                while lo < hi {
                    let mid = (lo + hi + 1) >> 1
                    if Int(nameOff[mid]) <= h { lo = mid } else { hi = mid - 1 }
                }
                e = lo
            }
            eval(e, anchorPos: anchorIsExt ? -1 : h - Int(nameOff[e]))
            pos = Int(nameOff[e + 1])
            e += 1
        }
    }

    mutating func scanLinear(_ e0: Int, _ e1: Int, _ cancel: Cancel) {
        var e = e0
        while e < e1 {
            if e & 4095 == 0 && cancel.isCancelled { return }
            eval(e, anchorPos: -1)
            e += 1
        }
    }
}

// MARK: - Engine

final class SearchEngine {
    private let lock = NSLock()
    private var snap: Snapshot?
    private var delta: [DeltaEntry] = []
    private var deltaPaths = Set<String>()
    var onOverflow: (() -> Void)?
    var contentRoots: [String] = [NSHomeDirectory()]

    var count: Int { lock.lock(); defer { lock.unlock() }; return (snap?.count ?? 0) + delta.count }
    var deltaCount: Int { lock.lock(); defer { lock.unlock() }; return delta.count }
    var snapshotAge: TimeInterval { lock.lock(); defer { lock.unlock() }; return snap.map { Date().timeIntervalSince($0.builtAt) } ?? .infinity }

    func install(_ s: Snapshot, crawlStart: Date) {
        lock.lock()
        snap = s
        delta.removeAll { $0.addedAt < crawlStart }
        deltaPaths = Set(delta.map { $0.path })
        lock.unlock()
    }

    // Live changes -----------------------------------------------------------

    func apply(events: [(String, UInt32)], filter: CrawlFilter) {
        var adds: [DeltaEntry] = []
        var removes: [String] = []
        for (path, fl) in events {
            if filter.excludes(path: path) { continue }
            var st = stat()
            if lstat(path, &st) != 0 { removes.append(path); continue }
            let created = fl & (UInt32(kFSEventStreamEventFlagItemCreated) | UInt32(kFSEventStreamEventFlagItemRenamed)) != 0
            if !created { continue }
            let isDir = (st.st_mode & S_IFMT) == S_IFDIR
            adds.append(Self.entry(path: path, isDir: isDir))
            if isDir { adds += Self.subtree(path, filter: filter, cap: 20000) }
        }
        // Events the system dropped: a full rescan is the only safe answer.
        let lost = UInt32(kFSEventStreamEventFlagMustScanSubDirs) | UInt32(kFSEventStreamEventFlagUserDropped)
            | UInt32(kFSEventStreamEventFlagKernelDropped) | UInt32(kFSEventStreamEventFlagEventIdsWrapped)
        let needsRescan = events.contains { $0.1 & lost != 0 }
        lock.lock()
        for p in removes {
            if deltaPaths.contains(p) || delta.contains(where: { $0.path.hasPrefix(p + "/") }) {
                delta.removeAll { $0.path == p || $0.path.hasPrefix(p + "/") }
                deltaPaths = Set(delta.map { $0.path })
            }
        }
        for a in adds where !deltaPaths.contains(a.path) {
            delta.append(a)
            deltaPaths.insert(a.path)
        }
        let overflow = delta.count > 20000 || needsRescan
        lock.unlock()
        if overflow { onOverflow?() }
    }

    static func entry(path: String, isDir: Bool) -> DeltaEntry {
        let name = (path as NSString).lastPathComponent
        let slashes = path.reduce(0) { $1 == "/" ? $0 + 1 : $0 }
        return DeltaEntry(path: path, name: name, lowerName: Array(Query.norm(name).utf8),
                          lowerPath: Array(Query.norm(path).utf8), isDir: isDir, depth: slashes, addedAt: Date())
    }

    static func subtree(_ root: String, filter: CrawlFilter, cap: Int) -> [DeltaEntry] {
        var out: [DeltaEntry] = []
        var stack = [root]
        while let dir = stack.popLast(), out.count < cap {
            guard let d = opendir(dir) else { continue }
            while let ent = readdir(d) {
                let name = withUnsafePointer(to: &ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                let p = (dir == "/" ? "" : dir) + "/" + name
                if filter.excludes(path: p) { continue }
                let isDir = ent.pointee.d_type == UInt8(DT_DIR)
                out.append(entry(path: p, isDir: isDir))
                if isDir { stack.append(p) }
            }
            closedir(d)
        }
        return out
    }

    // Search -----------------------------------------------------------------

    static let pathSortCap = 300_000
    static let createdSortCap = 200_000

    static func hitLess(_ a: Hit, _ b: Hit, _ sp: SortSpec) -> Bool {
        let r: Bool
        switch sp.mode {
        case .name, .relevance:
            let x = a.name.lowercased(), y = b.name.lowercased()
            if x == y { return a.path < b.path }
            r = x < y
        case .path:
            r = a.path.lowercased() < b.path.lowercased()
        case .size:
            if a.size == b.size { return a.path < b.path }
            r = a.size < b.size
        case .modified:
            let x = a.mtime ?? .distantPast, y = b.mtime ?? .distantPast
            if x == y { return a.path < b.path }
            r = x < y
        case .created:
            let x = a.btime ?? .distantPast, y = b.btime ?? .distantPast
            if x == y { return a.path < b.path }
            r = x < y
        case .kind:
            let c = KindName.of(a).localizedStandardCompare(KindName.of(b))
            if c != .orderedSame { r = c == .orderedAscending; break }
            let x = a.name.lowercased(), y = b.name.lowercased()
            if x == y { return a.path < b.path }
            r = x < y
        }
        return sp.ascending ? r : !r
    }

    func search(_ q: Query, limit: Int, cancel: Cancel, sort: SortSpec = SortSpec()) -> SearchOutput {
        var out = searchCore(q, limit: limit, cancel: cancel, sort: sort)
        lock.lock()
        let legacy = snap?.legacyFolders ?? 0
        lock.unlock()
        let usesStat = q.needsStat || sort.mode == .size || sort.mode == .modified
        if usesStat && legacy > 0 && out.note == nil {
            out.note = "Size and date are not known for \(legacy) folders on a volume that does not report them."
        }
        return out
    }

    private func searchCore(_ q: Query, limit: Int, cancel: Cancel, sort: SortSpec) -> SearchOutput {
        lock.lock()
        var s = snap
        var d = delta
        lock.unlock()

        let nd = Needles(q)
        if nd.invalidRegex {
            var o = SearchOutput()
            o.note = "The regular expression is not valid. Use POSIX syntax, for example [0-9]+"
            return o
        }
        if let word = q.content {
            // Spotlight finds the files; the rest of the query filters them.
            let paths = Self.spotlight(word, roots: contentRoots, cancel: cancel)
            d = paths.map { p in
                var st = stat()
                let isDir = lstat(p, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
                return Self.entry(path: p, isDir: isDir)
            }
            s = nil
        }
        let sorted = sort.mode != .relevance
        var keys: [UInt64] = []
        var total = 0
        var idChunks: [[UInt32]] = []

        if let s, s.count > 0 {
            let chunks = max(1, min(64, ProcessInfo.processInfo.activeProcessorCount * 4))
            var outKeys = [[UInt64]](repeating: [], count: chunks)
            var outTotal = [Int](repeating: 0, count: chunks)
            var outIds = [[UInt32]](repeating: [], count: chunks)
            let n = s.count
            outKeys.withUnsafeMutableBufferPointer { ok in
                outTotal.withUnsafeMutableBufferPointer { ot in
                    outIds.withUnsafeMutableBufferPointer { oi in
                        let okp = ok.baseAddress!, otp = ot.baseAddress!, oip = oi.baseAddress!
                        DispatchQueue.concurrentPerform(iterations: chunks) { c in
                            if cancel.isCancelled { return }
                            let e0 = n * c / chunks, e1 = n * (c + 1) / chunks
                            if e1 <= e0 { return }
                            var sc = ChunkScanner(s: s, nd: nd, limit: limit)
                            sc.collect = sorted
                            if nd.anchorN != nil { sc.scanAnchored(e0, e1, cancel) } else { sc.scanLinear(e0, e1, cancel) }
                            sc.trim()
                            okp[c] = sc.keys
                            otp[c] = sc.total
                            oip[c] = sc.ids
                        }
                    }
                }
            }
            for c in 0..<chunks { keys += outKeys[c]; total += outTotal[c] }
            idChunks = outIds
        }
        if cancel.isCancelled { return SearchOutput() }

        // Live changes that the saved index does not know yet.
        var deltaHits: [Hit] = []
        for (i, e) in d.enumerated() {
            if nd.kind == 1 && e.isDir { continue }
            if nd.kind == 2 && !e.isDir { continue }
            if let m = Self.matchDelta(e, nd), Self.deltaExtras(e, nd) {
                total += 1
                let cost = min(e.lowerName.count + e.depth * 3, 0xFFFF)
                keys.append(m << 48 | UInt64(cost) << 32 | UInt64(0x8000_0000 | UInt32(i)))
                deltaHits.append(Hit(path: e.path, name: e.name, isDir: e.isDir))
            }
        }

        var out = SearchOutput()
        out.total = total
        var seen = Set<String>()

        // Sorted over all matches: pick the first `limit` ids in the asked order.
        if sorted, let s {
            let mainTotal = idChunks.reduce(0) { $0 + $1.count }
            var top: [UInt32]? = nil
            switch sort.mode {
            case .name:
                top = Self.topByName(s, idChunks, sort.ascending, limit)
            case .path:
                if mainTotal <= Self.pathSortCap { top = Self.topByPath(s, idChunks, sort.ascending, limit) }
            case .size, .modified:
                top = Self.topByNumber(s, idChunks, sort, limit)
            case .kind:
                top = Self.topByKind(s, idChunks, sort.ascending, limit, cancel)
            case .created:
                // The index has no creation date, so every match is read from the disk.
                if mainTotal <= Self.createdSortCap { top = Self.topByCreated(s, idChunks, sort.ascending, limit, cancel) }
            case .relevance: break
            }
            if cancel.isCancelled { return SearchOutput() }
            if let top {
                for id in top {
                    var h = Hit(path: s.path(Int(id)), name: s.name(Int(id)), isDir: s.flags[Int(id)] & F.dir != 0)
                    if !h.fillMeta() { continue }
                    if !deltaHits.isEmpty { seen.insert(h.path) }
                    out.hits.append(h)
                }
                for var h in deltaHits where seen.insert(h.path).inserted {
                    if h.fillMeta() { out.hits.append(h) }
                }
                out.hits.sort { Self.hitLess($0, $1, sort) }
                if out.hits.count > limit { out.hits.removeSubrange(limit...) }
                return out
            }
            out.fallback = true
            let what = sort.mode == .created ? "Date Created" : "Path"
            out.note = "\(what) sort covers the first \(limit) best matches. Narrow the search to sort all."
            seen.removeAll()
        }

        keys.sort()
        let eager = limit   // check every returned result against the disk
        var live = 0
        for key in keys {
            if out.hits.count >= limit { break }
            let e = UInt32(key & 0xFFFF_FFFF)
            var hit: Hit
            if e & 0x8000_0000 != 0 {
                let de = d[Int(e & 0x7FFF_FFFF)]
                hit = Hit(path: de.path, name: de.name, isDir: de.isDir)
            } else if let s {
                let i = Int(e)
                hit = Hit(path: s.path(i), name: s.name(i), isDir: s.flags[i] & F.dir != 0)
            } else { continue }
            if !d.isEmpty && !seen.insert(hit.path).inserted { continue }
            if live < eager || s == nil {
                if !hit.fillMeta() { continue }   // file is gone since the scan
                live += 1
            }
            out.hits.append(hit)
        }
        if sorted && (s == nil || (out.fallback && sort.mode == .created)) { out.hits.sort { Self.hitLess($0, $1, sort) } }
        return out
    }

    /// Files whose text holds the word, from the Spotlight index.
    static func spotlight(_ word: String, roots: [String], cancel: Cancel, cap: Int = 5000) -> [String] {
        let esc = word.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let query = "kMDItemTextContent == \"\(esc)*\"cd"
        var out: [String] = []
        for root in roots where out.count < cap {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
            p.arguments = ["-onlyin", root, query]
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { continue }
            var buf = Data()
            let h = pipe.fileHandleForReading
            while true {
                if cancel.isCancelled || out.count >= cap { p.terminate(); break }
                let chunk = h.availableData
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 10) {
                    if let line = String(data: buf[buf.startIndex..<nl], encoding: .utf8), !line.isEmpty { out.append(line) }
                    buf.removeSubrange(buf.startIndex...nl)
                }
            }
            p.waitUntilExit()
        }
        return out
    }

    private static func deltaExtras(_ e: DeltaEntry, _ nd: Needles) -> Bool {
        if nd.hasExtras {
            var low = e.lowerName
            low.append(0)
            let raw = Array(e.name.utf8) + [0]
            let ok: Bool = low.withUnsafeBufferPointer { lp in
                raw.withUnsafeBufferPointer { rp in
                    extraChecks(nd, np: lp.baseAddress!, len: lp.count - 1, op: rp.baseAddress!, olen: rp.count - 1)
                }
            }
            if !ok { return false }
        }
        if nd.needsStat {
            var st = stat()
            if lstat(e.path, &st) != 0 || !statMatches(st, isDir: e.isDir, nd) { return false }
        }
        return true
    }

    // Sort helpers -----------------------------------------------------------

    private static func topByName(_ s: Snapshot, _ chunks: [[UInt32]], _ asc: Bool, _ limit: Int) -> [UInt32] {
        let lower = s.lower, off = s.nameOff
        func cmp(_ a: UInt32, _ b: UInt32) -> Int {
            let oa = Int(off[Int(a)]), ob = Int(off[Int(b)])
            let la = Int(off[Int(a) + 1]) - 1 - oa, lb = Int(off[Int(b) + 1]) - 1 - ob
            let r = memcmp(lower + oa, lower + ob, min(la, lb))
            if r != 0 { return Int(r) }
            if la != lb { return la - lb }
            return Int(a) - Int(b)
        }
        var work = chunks
        work.withUnsafeMutableBufferPointer { wp in
            let base = wp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: wp.count) { c in
                base[c].sort { asc ? cmp($0, $1) < 0 : cmp($0, $1) > 0 }
            }
        }
        return mergeTop(work, limit: limit) { asc ? cmp($0, $1) < 0 : cmp($0, $1) > 0 }
    }

    private static func topByPath(_ s: Snapshot, _ chunks: [[UInt32]], _ asc: Bool, _ limit: Int) -> [UInt32] {
        var work = [[PathKey]](repeating: [], count: chunks.count)
        work.withUnsafeMutableBufferPointer { wp in
            let base = wp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: chunks.count) { c in
                var out: [PathKey] = []
                out.reserveCapacity(chunks[c].count)
                var chain: [Int] = []
                for id in chunks[c] {
                    var bytes: [UInt8] = []
                    chain.removeAll(keepingCapacity: true)
                    var cur = id
                    while cur != NONE { chain.append(Int(cur)); cur = s.parent[Int(cur)] }
                    for idx in chain.reversed() {
                        if !bytes.isEmpty && bytes[bytes.count - 1] != 47 { bytes.append(47) }
                        let o = Int(s.nameOff[idx])
                        bytes.append(contentsOf: UnsafeBufferPointer(start: s.lower + o, count: Int(s.nameOff[idx + 1]) - 1 - o))
                    }
                    out.append(PathKey(id: id, bytes: bytes))
                }
                out.sort { asc ? $0.bytes.lexicographicallyPrecedes($1.bytes) : $1.bytes.lexicographicallyPrecedes($0.bytes) }
                base[c] = out
            }
        }
        return mergeTop(work, limit: limit) { asc ? $0.bytes.lexicographicallyPrecedes($1.bytes) : $1.bytes.lexicographicallyPrecedes($0.bytes) }.map { $0.id }
    }

    /// Size and date come from the index, so sorting all matches needs no file system calls.
    private static func topByNumber(_ s: Snapshot, _ chunks: [[UInt32]], _ sort: SortSpec, _ limit: Int) -> [UInt32] {
        let asc = sort.ascending
        let isSize = sort.mode == .size
        let sizes = s.fsize, times = s.mtime
        @inline(__always) func val(_ id: UInt32) -> UInt64 { isSize ? sizes[Int(id)] : UInt64(times[Int(id)]) }
        func less(_ a: UInt32, _ b: UInt32) -> Bool {
            let x = val(a), y = val(b)
            if x == y { return a < b }
            return asc ? x < y : x > y
        }
        var work = chunks
        work.withUnsafeMutableBufferPointer { wp in
            let base = wp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: wp.count) { c in base[c].sort(by: less) }
        }
        return mergeTop(work, limit: limit, less: less)
    }

    /// Groups the matches by the type that the Type column shows, then sorts by name inside a type.
    private static func topByKind(_ s: Snapshot, _ chunks: [[UInt32]], _ asc: Bool, _ limit: Int, _ cancel: Cancel) -> [UInt32] {
        let lower = s.lower, off = s.nameOff
        // "/d" is a folder, "/a" an app, "" a file without an extension.
        func typeKey(_ i: Int) -> String {
            let start = Int(off[i]), len = Int(off[i + 1]) - 1 - start
            var dot = len - 1
            while dot > 0 && lower[start + dot] != 46 { dot -= 1 }
            let ext = dot > 0 ? String(decoding: UnsafeBufferPointer(start: lower + start + dot + 1, count: len - dot - 1), as: UTF8.self) : ""
            if s.flags[i] & F.dir != 0 { return ext == "app" ? "/a" : "/d" }
            return ext
        }
        var keys = [[String]](repeating: [], count: chunks.count)
        keys.withUnsafeMutableBufferPointer { kp in
            let base = kp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: chunks.count) { c in
                if !cancel.isCancelled { base[c] = chunks[c].map { typeKey(Int($0)) } }
            }
        }
        if cancel.isCancelled { return [] }     // the user typed more, so this result is not needed
        var names: [String: String] = [:]
        for chunk in keys {
            for k in chunk where names[k] == nil {
                names[k] = k == "/d" ? "Folder" : (k == "/a" ? "Application" : KindName.label(ext: k))
            }
        }
        var rank: [String: Int] = [:]
        var n = 0, last = ""
        for (k, name) in names.sorted(by: { $0.value.localizedStandardCompare($1.value) == .orderedAscending }) {
            if name != last { n += 1; last = name }
            rank[k] = n
        }
        func less(_ a: (Int, UInt32), _ b: (Int, UInt32)) -> Bool {
            if a.0 != b.0 { return asc ? a.0 < b.0 : a.0 > b.0 }
            let oa = Int(off[Int(a.1)]), ob = Int(off[Int(b.1)])
            let la = Int(off[Int(a.1) + 1]) - 1 - oa, lb = Int(off[Int(b.1) + 1]) - 1 - ob
            var r = Int(memcmp(lower + oa, lower + ob, min(la, lb)))
            if r == 0 { r = la != lb ? la - lb : Int(a.1) - Int(b.1) }
            return asc ? r < 0 : r > 0
        }
        var work = [[(Int, UInt32)]](repeating: [], count: chunks.count)
        work.withUnsafeMutableBufferPointer { wp in
            let base = wp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: chunks.count) { c in
                var out = zip(keys[c], chunks[c]).map { (rank[$0.0]!, $0.1) }
                out.sort(by: less)
                base[c] = out
            }
        }
        return mergeTop(work, limit: limit, less: less).map { $0.1 }
    }

    private static func topByCreated(_ s: Snapshot, _ chunks: [[UInt32]], _ asc: Bool, _ limit: Int, _ cancel: Cancel) -> [UInt32] {
        func less(_ a: (Int, UInt32), _ b: (Int, UInt32)) -> Bool {
            if a.0 == b.0 { return a.1 < b.1 }
            return asc ? a.0 < b.0 : a.0 > b.0
        }
        var work = [[(Int, UInt32)]](repeating: [], count: chunks.count)
        work.withUnsafeMutableBufferPointer { wp in
            let base = wp.baseAddress!
            DispatchQueue.concurrentPerform(iterations: chunks.count) { c in
                var out: [(Int, UInt32)] = []
                out.reserveCapacity(chunks[c].count)
                for id in chunks[c] {
                    if cancel.isCancelled { return }
                    var st = stat()
                    if lstat(s.path(Int(id)), &st) == 0 { out.append((Int(st.st_birthtimespec.tv_sec), id)) }
                }
                out.sort(by: less)
                base[c] = out
            }
        }
        return mergeTop(work, limit: limit, less: less).map { $0.1 }
    }

    private static func matchDelta(_ e: DeltaEntry, _ nd: Needles) -> UInt64? {
        e.lowerName.withUnsafeBufferPointer { nb -> UInt64? in
            let np = nb.baseAddress ?? UnsafePointer(bitPattern: 1)!
            let len = nb.count
            if !nd.exts.isEmpty && !extMatches(nd.exts, np, len) { return nil }
            var tier: UInt64 = 3
            for (i, t) in nd.nameTerms.enumerated() {
                let p = findBytes(np, len, t.p, t.n)
                if p < 0 { return nil }
                if i == nd.anchor { tier = rankTier(np, len, pos: p, needle: t.n) }
            }
            for t in nd.negTerms where findBytes(np, len, t.p, t.n) >= 0 { return nil }
            return e.lowerPath.withUnsafeBufferPointer { pb -> UInt64? in
                let pp = pb.baseAddress ?? UnsafePointer(bitPattern: 1)!
                return pathMatches(nd, pp, pb.count) ? tier : nil
            }
        }
    }
}
