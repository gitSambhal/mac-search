import Foundation
import Darwin
import CoreServices

let NONE: UInt32 = .max

enum F {
    static let dir: UInt8 = 1
    static let root: UInt8 = 2
    static let orig: UInt8 = 4      // entry has a mixed-case name in the `orig` blob
    static let descend: UInt8 = 8   // crawler only: enter this folder
}

/// Immutable index. All data sits in a few flat buffers so a search is a
/// memory scan with no per-file objects.
///
/// lower:   lowercase names, each ended by a 0 byte (what the search scans)
/// orig:    original-case names, only for names that contain upper case
/// parent:  index of the parent entry (NONE for a root)
final class Snapshot {
    let count: Int
    let lowerCount: Int
    let origCount: Int
    let lower: UnsafeMutablePointer<UInt8>
    let nameOff: UnsafeMutablePointer<UInt32>   // count + 1 entries
    let parent: UnsafeMutablePointer<UInt32>
    let flags: UnsafeMutablePointer<UInt8>
    let depth: UnsafeMutablePointer<UInt8>
    let origOff: UnsafeMutablePointer<UInt32>
    let orig: UnsafeMutablePointer<UInt8>
    let fsize: UnsafeMutablePointer<UInt64>     // file size in bytes, 0 for folders
    let mtime: UnsafeMutablePointer<UInt32>     // seconds since 1970
    var builtAt = Date()
    var unreadable = 0
    var legacyFolders = 0       // folders read without size and date (volume has no bulk call)

    init(count: Int, lowerCount: Int, origCount: Int) {
        self.count = count
        self.lowerCount = lowerCount
        self.origCount = origCount
        lower = .allocate(capacity: max(lowerCount, 1))
        nameOff = .allocate(capacity: count + 1)
        parent = .allocate(capacity: max(count, 1))
        flags = .allocate(capacity: max(count, 1))
        depth = .allocate(capacity: max(count, 1))
        origOff = .allocate(capacity: max(count, 1))
        orig = .allocate(capacity: max(origCount, 1))
        fsize = .allocate(capacity: max(count, 1))
        mtime = .allocate(capacity: max(count, 1))
    }

    deinit {
        lower.deallocate(); nameOff.deallocate(); parent.deallocate(); flags.deallocate()
        depth.deallocate(); origOff.deallocate(); orig.deallocate(); fsize.deallocate(); mtime.deallocate()
    }

    func name(_ i: Int) -> String {
        if flags[i] & F.orig != 0 {
            let start = Int(origOff[i])
            var end = start
            while orig[end] != 0 { end += 1 }
            return String(decoding: UnsafeBufferPointer(start: orig + start, count: end - start), as: UTF8.self)
        }
        let s = Int(nameOff[i])
        let n = Int(nameOff[i + 1]) - 1 - s
        return String(decoding: UnsafeBufferPointer(start: lower + s, count: n), as: UTF8.self)
    }

    func path(_ i: Int) -> String {
        var comps: [String] = []
        var cur = UInt32(i)
        while cur != NONE {
            comps.append(name(Int(cur)))
            cur = parent[Int(cur)]
        }
        var s = comps.removeLast()
        for c in comps.reversed() {
            if !s.hasSuffix("/") { s += "/" }
            s += c
        }
        return s
    }
}

/// Entries read from one folder. Built on worker threads, merged in order.
struct Batch {
    var lower: [UInt8] = []
    var lens: [UInt16] = []
    var flags: [UInt8] = []
    var orig: [UInt8] = []
    var origLens: [UInt16] = []
    var dirNames: [String] = []
    var sizes: [UInt64] = []
    var mtimes: [UInt32] = []
    var failed = false      // the folder could not be opened for lack of permission
    var legacy = false      // read without size and date
}

final class Builder {
    var lower: [UInt8] = []
    var nameOff: [UInt32] = []
    var parent: [UInt32] = []
    var flags: [UInt8] = []
    var depth: [UInt8] = []
    var origOff: [UInt32] = []
    var orig: [UInt8] = []
    var sizes: [UInt64] = []
    var mtimes: [UInt32] = []
    var overflow = false
    var unreadable = 0
    var legacyFolders = 0

    init() {
        lower.reserveCapacity(1 << 24)
        nameOff.reserveCapacity(1 << 20); parent.reserveCapacity(1 << 20)
        flags.reserveCapacity(1 << 20); depth.reserveCapacity(1 << 20); origOff.reserveCapacity(1 << 20)
    }

    var count: Int { parent.count }

    func addRoot(_ path: String) -> UInt32 {
        let id = UInt32(parent.count)
        let bytes = Array(path.utf8)
        let low = Array(Query.norm(path).utf8)
        nameOff.append(UInt32(lower.count))
        lower.append(contentsOf: low); lower.append(0)
        var fl = F.dir | F.root
        if low != bytes {
            fl |= F.orig
            origOff.append(UInt32(orig.count))
            orig.append(contentsOf: bytes); orig.append(0)
        } else {
            origOff.append(0)
        }
        parent.append(NONE); flags.append(fl); depth.append(0)
        sizes.append(0); mtimes.append(0)
        return id
    }

    /// Append one folder's entries. Returns the child folders to read next.
    func merge(_ b: Batch, parentID: UInt32, parentPath: String, level: UInt8, skip: Set<String>) -> [(UInt32, String)] {
        if b.failed { unreadable += 1 }
        if b.legacy { legacyFolders += 1 }
        if lower.count > Int(UInt32.max) - (1 << 22) || parent.count > Int(Int32.max) - 16 {
            overflow = true
            return []
        }
        var cum = UInt32(lower.count)
        lower.append(contentsOf: b.lower)
        var origRun = UInt32(orig.count)
        orig.append(contentsOf: b.orig)
        let firstID = UInt32(parent.count)
        let prefix = parentPath == "/" ? "" : parentPath
        var oi = 0, di = 0
        var next: [(UInt32, String)] = []
        for i in 0..<b.lens.count {
            nameOff.append(cum)
            cum += UInt32(b.lens[i]) + 1
            parent.append(parentID)
            depth.append(level)
            sizes.append(b.sizes[i])
            mtimes.append(b.mtimes[i])
            let fl = b.flags[i]
            if fl & F.orig != 0 {
                origOff.append(origRun)
                origRun += UInt32(b.origLens[oi]) + 1
                oi += 1
            } else {
                origOff.append(0)
            }
            if fl & F.descend != 0 {
                let name = b.dirNames[di]
                di += 1
                let cp = prefix + "/" + name
                if !skip.contains(cp) { next.append((firstID + UInt32(i), cp)) }
            }
            flags.append(fl & ~F.descend)
        }
        return next
    }

    func finish() -> Snapshot {
        nameOff.append(UInt32(lower.count))
        let s = Snapshot(count: parent.count, lowerCount: lower.count, origCount: orig.count)
        func copy<T>(_ a: [T], _ p: UnsafeMutablePointer<T>) {
            a.withUnsafeBufferPointer { if let b = $0.baseAddress { p.initialize(from: b, count: a.count) } }
        }
        copy(lower, s.lower); copy(nameOff, s.nameOff); copy(parent, s.parent); copy(flags, s.flags)
        copy(depth, s.depth); copy(origOff, s.origOff); copy(orig, s.orig)
        copy(sizes, s.fsize); copy(mtimes, s.mtime)
        s.unreadable = unreadable
        s.legacyFolders = legacyFolders
        return s
    }
}

enum Crawler {
    /// Breadth-first crawl. Every level reads its folders on all cores.
    static func crawl(config: IndexConfig, progress: @escaping (Int) -> Void) -> Snapshot {
        let filter = CrawlFilter(config)
        let b = Builder()
        var level: [(UInt32, String)] = []
        for r in config.roots {
            var st = stat()
            if stat(r, &st) == 0 { level.append((b.addRoot(r), r)) }
        }
        var depth: UInt8 = 1
        while !level.isEmpty && !b.overflow {
            let lv = level
            var batches = [Batch](repeating: Batch(), count: lv.count)
            batches.withUnsafeMutableBufferPointer { bp in
                let base = bp.baseAddress!
                DispatchQueue.concurrentPerform(iterations: lv.count) { i in
                    base[i] = readDir(lv[i].1, filter)
                }
            }
            var next: [(UInt32, String)] = []
            for i in 0..<lv.count {
                next += b.merge(batches[i], parentID: lv[i].0, parentPath: lv[i].1, level: depth, skip: filter.skipPaths)
            }
            progress(b.count)
            level = next
            if depth < 255 { depth += 1 }
        }
        return b.finish()
    }

    /// One system call returns names, types, sizes and dates for many files.
    static func readDir(_ path: String, _ f: CrawlFilter) -> Batch {
        var b = Batch()
        let fd = open(path, O_RDONLY | O_DIRECTORY)
        if fd < 0 {
            if errno == EPERM || errno == EACCES { b.failed = true }
            return b
        }
        defer { close(fd) }
        var al = attrlist()
        al.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        al.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME)
        al.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)
        let bufSize = 32 * 1024
        var legacy = false
        withUnsafeTemporaryAllocation(byteCount: bufSize, alignment: 8) { tmp in
        let buf = tmp.baseAddress!
        var first = true
        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n < 0 {
                if first && (errno == ENOTSUP || errno == EINVAL) { legacy = true }
                break
            }
            if n == 0 { break }
            first = false
            var p = UnsafeRawPointer(buf)
            for _ in 0..<Int(n) {
                let entryLen = Int(p.loadUnaligned(as: UInt32.self))
                var q = p + 4
                let ret = q.loadUnaligned(as: attribute_set_t.self)
                q += MemoryLayout<attribute_set_t>.size
                let refPos = q
                let ref = q.loadUnaligned(as: attrreference_t.self)
                q += MemoryLayout<attrreference_t>.size
                let objtype = q.loadUnaligned(as: UInt32.self)
                q += 4
                let ts = q.loadUnaligned(as: timespec.self)
                q += MemoryLayout<timespec>.size
                var size: Int64 = 0
                let isDir = objtype == 2   // VDIR
                if !isDir && ret.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { size = q.loadUnaligned(as: Int64.self) }
                let nlen = Int(ref.attr_length) - 1   // the stored length counts the 0 end mark
                if nlen > 0 {
                    let np = (refPos + Int(ref.attr_dataoffset)).assumingMemoryBound(to: UInt8.self)
                    add(np, nlen, isDir: isDir, size: size, mtime: Int64(ts.tv_sec), to: &b, f)
                }
                p += entryLen
            }
        }
        }
        return legacy ? readDirLegacy(path, f) : b
    }

    /// For file systems without getattrlistbulk. Sizes and dates stay 0 for these folders,
    /// and the snapshot counts them so a size or date search can say so.
    static func readDirLegacy(_ path: String, _ f: CrawlFilter) -> Batch {
        var b = Batch()
        b.legacy = true
        guard let d = opendir(path) else {
            if errno == EPERM || errno == EACCES { b.failed = true }
            return b
        }
        defer { closedir(d) }
        while let ent = readdir(d) {
            if ent.pointee.d_ino == 0 { continue }
            let n = Int(ent.pointee.d_namlen)
            if n == 0 { continue }
            let isDir = ent.pointee.d_type == UInt8(DT_DIR)
            withUnsafePointer(to: &ent.pointee.d_name) { tp in
                tp.withMemoryRebound(to: UInt8.self, capacity: n + 1) { p in
                    add(p, n, isDir: isDir, size: 0, mtime: 0, to: &b, f)
                }
            }
        }
        return b
    }

    /// Add one entry to the batch, unless a rule skips it.
    static func add(_ p: UnsafePointer<UInt8>, _ n: Int, isDir: Bool, size: Int64, mtime: Int64, to b: inout Batch, _ f: CrawlFilter) {
        if p[0] == 46 {
            if n == 1 || (n == 2 && p[1] == 46) { return }
            if !f.hidden { return }
        }
        if CrawlFilter.isJunk(p, n) { return }

        var ascii = true
        var hasUpper = false
        for i in 0..<n {
            let c = p[i]
            if c >= 0x80 { ascii = false; break }
            if c >= 65 && c <= 90 { hasUpper = true }
        }
        var fl: UInt8 = isDir ? F.dir : 0
        let start = b.lower.count
        var lowLen = n
        if ascii {
            if hasUpper {
                for i in 0..<n { let c = p[i]; b.lower.append((c >= 65 && c <= 90) ? c + 32 : c) }
                for i in 0..<n { b.orig.append(p[i]) }
                b.orig.append(0)
                b.origLens.append(UInt16(n))
                fl |= F.orig
            } else {
                b.lower.append(contentsOf: UnsafeBufferPointer(start: p, count: n))
            }
        } else {
            let raw = UnsafeBufferPointer(start: p, count: n)
            let s = String(decoding: raw, as: UTF8.self)
            let low = Array(Query.norm(s).utf8)
            lowLen = min(low.count, 65000)
            b.lower.append(contentsOf: low.prefix(lowLen))
            if !low.elementsEqual(raw) {
                b.orig.append(contentsOf: raw)
                b.orig.append(0)
                b.origLens.append(UInt16(n))
                fl |= F.orig
            }
        }
        b.lower.append(0)
        b.lens.append(UInt16(lowLen))
        if isDir && !f.skipDescent(lower: b.lower, start: start, len: lowLen) {
            fl |= F.descend
            b.dirNames.append(String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self))
        }
        b.flags.append(fl)
        b.sizes.append(isDir ? 0 : UInt64(max(size, 0)))
        b.mtimes.append(UInt32(clamping: max(mtime, 0)))
    }
}

/// What the saved index file records besides the index itself.
struct IndexMeta: Codable {
    var config: IndexConfig
    var eventId: UInt64          // file system event id from just before the crawl
    var volumeUUID: String       // event ids only mean something on the same volume
    var fullDiskAccess: Bool     // access state when the crawl ran
    var unreadable: Int
    var legacyFolders: Int? = nil
}

enum VolumeID {
    static func uuid(for path: String) -> String {
        var st = stat()
        guard stat(path, &st) == 0, let u = FSEventsCopyUUIDForDevice(st.st_dev) else { return "" }
        return (CFUUIDCreateString(nil, u) as String?) ?? ""
    }
}

extension Snapshot {
    /// Checks that every offset and parent link stays inside the buffers, so a damaged or
    /// forged index file cannot make a search read outside them or loop for ever.
    func isConsistent() -> Bool {
        if count > 0 && (lowerCount == 0 || lower[lowerCount - 1] != 0) { return false }
        if origCount > 0 && orig[origCount - 1] != 0 { return false }
        if nameOff[count] > UInt32(lowerCount) { return false }
        for i in 0..<count {
            // Names are in order, each one ends with a NUL byte, and a parent comes before its child.
            if nameOff[i + 1] <= nameOff[i] || nameOff[i + 1] > UInt32(lowerCount) { return false }
            if lower[Int(nameOff[i + 1]) - 1] != 0 { return false }
            let p = parent[i]
            if p != NONE && p >= UInt32(i) { return false }
            if flags[i] & F.orig != 0 && Int(origOff[i]) >= origCount { return false }
        }
        return true
    }
}

/// Saves the index so the next start is instant.
enum Persistence {
    static let magic: UInt64 = 0x33_58_44_49_4B_45_45_53   // "SEEKIDX3"
    static var overrideURL: URL?

    static var url: URL {
        if let o = overrideURL { return o }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Seek", isDirectory: true)
        // Only the owner may read the index. It lists the name of every file on the disk.
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        var res = URLResourceValues(); res.isExcludedFromBackup = true
        var d = dir; try? d.setResourceValues(res)
        return dir.appendingPathComponent("index-v3.bin")
    }

    private static func pad(_ n: Int) -> Int { (8 - n % 8) % 8 }

    static func save(_ s: Snapshot, meta: IndexMeta) {
        guard let cfg = try? JSONEncoder().encode(meta) else { return }
        let tmp = url.appendingPathExtension("tmp")
        FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
        guard let h = try? FileHandle(forWritingTo: tmp) else { return }
        do {
            func raw(_ p: UnsafeRawPointer, _ n: Int) throws {
                if n > 0 { try h.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: p), count: n, deallocator: .none)) }
                let z = pad(n)
                if z > 0 { try h.write(contentsOf: Data(count: z)) }
            }
            let header: [UInt64] = [magic, UInt64(s.count), UInt64(s.lowerCount), UInt64(s.origCount),
                                    UInt64(cfg.count), UInt64(s.builtAt.timeIntervalSince1970.bitPattern)]
            try header.withUnsafeBytes { try raw($0.baseAddress!, $0.count) }
            try cfg.withUnsafeBytes { try raw($0.baseAddress!, $0.count) }
            try raw(s.lower, s.lowerCount)
            try raw(s.nameOff, (s.count + 1) * 4)
            try raw(s.parent, s.count * 4)
            try raw(s.flags, s.count)
            try raw(s.depth, s.count)
            try raw(s.origOff, s.count * 4)
            try raw(s.orig, s.origCount)
            try raw(s.fsize, s.count * 8)
            try raw(s.mtime, s.count * 4)
            try h.close()
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
        } catch {
            try? h.close()
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    static func load(config: IndexConfig) -> (Snapshot, IndexMeta)? {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 48 else { return nil }
        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> (Snapshot, IndexMeta)? in
            let base = buf.baseAddress!
            func u64(_ i: Int) -> UInt64 { base.load(fromByteOffset: i * 8, as: UInt64.self) }
            guard u64(0) == magic else { return nil }
            // The file is untrusted input: reject sizes that overflow or exceed the file.
            let limit = UInt64(buf.count)
            guard u64(1) < UInt64(Int32.max), u64(2) < limit, u64(3) < limit, u64(4) < limit, u64(4) > 0 else { return nil }
            let count = Int(u64(1)), lowerCount = Int(u64(2)), origCount = Int(u64(3)), cfgLen = Int(u64(4))
            var off = 48
            guard off + cfgLen <= buf.count else { return nil }
            let saved = Data(bytes: base + off, count: cfgLen)
            guard let meta = try? JSONDecoder().decode(IndexMeta.self, from: saved), meta.config == config else { return nil }
            off += cfgLen + pad(cfgLen)
            let sizes = [lowerCount, (count + 1) * 4, count * 4, count, count, count * 4, origCount, count * 8, count * 4]
            var need = off
            for z in sizes { need += z + pad(z) }
            guard need <= buf.count else { return nil }
            let s = Snapshot(count: count, lowerCount: lowerCount, origCount: origCount)
            s.builtAt = Date(timeIntervalSince1970: Double(bitPattern: u64(5)))
            s.unreadable = meta.unreadable
            s.legacyFolders = meta.legacyFolders ?? 0
            let dests: [UnsafeMutableRawPointer] = [UnsafeMutableRawPointer(s.lower), UnsafeMutableRawPointer(s.nameOff),
                UnsafeMutableRawPointer(s.parent), UnsafeMutableRawPointer(s.flags), UnsafeMutableRawPointer(s.depth),
                UnsafeMutableRawPointer(s.origOff), UnsafeMutableRawPointer(s.orig),
                UnsafeMutableRawPointer(s.fsize), UnsafeMutableRawPointer(s.mtime)]
            for (i, z) in sizes.enumerated() {
                if z > 0 { memcpy(dests[i], base + off, z) }
                off += z + pad(z)
            }
            guard s.isConsistent() else { return nil }
            return (s, meta)
        }
    }
}
