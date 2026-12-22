import Foundation
import Combine
import AppKit

/// Everything that changes what the crawler indexes. Saved with the index file,
/// so a changed setting makes the saved index invalid.
struct IndexConfig: Codable, Equatable {
    var home: String
    var entireDisk: Bool
    var includeApps: Bool
    var includeExternal: Bool
    var includeHidden: Bool
    var includePackages: Bool
    var skipDevFolders: Bool

    var roots: [String] {
        var r: [String] = []
        if entireDisk {
            r.append("/")
        } else {
            r.append(home)
            if includeApps { r += ["/Applications", "/System/Applications"] }
        }
        if includeExternal { r += IndexConfig.externalVolumes() }
        return r
    }

    /// Folders the crawler never enters.
    var skipPaths: Set<String> {
        var s: Set<String> = [
            "/System/Volumes", "/dev", "/Volumes", "/private/var/vm", "/private/var/folders",
            "/cores", "/.vol", "/Network", "/home", "/net",
        ]
        // These folders trigger a "access data from other apps" prompt.
        for sub in ["Library/Containers", "Library/Group Containers", "Library/Caches"] {
            s.insert(home + "/" + sub)
        }
        // Network and FUSE mounts (for example OrbStack) are slow and huge.
        for m in IndexConfig.remoteMounts() where !roots.contains(m) { s.insert(m) }
        return s
    }

    static func remoteMounts() -> [String] {
        var ptr: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&ptr, MNT_NOWAIT)
        guard let list = ptr, n > 0 else { return [] }
        var out: [String] = []
        for i in 0..<Int(n) where list[i].f_flags & UInt32(MNT_LOCAL) == 0 {
            out.append(withUnsafePointer(to: &list[i].f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            })
        }
        return out
    }

    static func externalVolumes() -> [String] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return urls.map { $0.path }.filter { $0.hasPrefix("/Volumes/") }
    }
}

enum Access {
    /// True when the app has Full Disk Access. Only then can it read the system privacy database.
    static func hasFullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        if fd >= 0 { close(fd); return true }
        return false
    }
}

final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Published var entireDisk: Bool { didSet { UserDefaults.standard.set(entireDisk, forKey: "entireDisk") } }
    @Published var includeApps: Bool { didSet { UserDefaults.standard.set(includeApps, forKey: "includeApps") } }
    @Published var includeExternal: Bool { didSet { UserDefaults.standard.set(includeExternal, forKey: "includeExternal") } }
    @Published var includeHidden: Bool { didSet { UserDefaults.standard.set(includeHidden, forKey: "includeHidden") } }
    @Published var includePackages: Bool { didSet { UserDefaults.standard.set(includePackages, forKey: "includePackages") } }
    @Published var skipDevFolders: Bool { didSet { UserDefaults.standard.set(skipDevFolders, forKey: "skipDevFolders") } }
    @Published var hotkeyOpensQuickSearch: Bool { didSet { UserDefaults.standard.set(hotkeyOpensQuickSearch, forKey: "hotkeyQuick") } }
    @Published var frosted: Bool { didSet { UserDefaults.standard.set(frosted, forKey: "frosted") } }
    @Published var theme: AppTheme { didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") } }
    @Published var showInDock: Bool { didSet { UserDefaults.standard.set(showInDock, forKey: "showInDock") } }
    @Published var hotkeyCode: Int { didSet { UserDefaults.standard.set(hotkeyCode, forKey: "hotkeyCode") } }
    @Published var hotkeyMods: Int { didSet { UserDefaults.standard.set(hotkeyMods, forKey: "hotkeyMods") } }
    @Published var hotkeyLabel: String { didSet { UserDefaults.standard.set(hotkeyLabel, forKey: "hotkeyLabel") } }
    @Published var recordingHotkey = false

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "entireDisk": false, "includeApps": true, "includeExternal": false,
            "includeHidden": true, "includePackages": false, "skipDevFolders": true,
            "showInDock": true, "frosted": true, "hotkeyQuick": true, "hotkeyCode": 49, "hotkeyMods": 4096 | 2048, "hotkeyLabel": "⌃⌥Space",
        ])
        entireDisk = d.bool(forKey: "entireDisk")
        includeApps = d.bool(forKey: "includeApps")
        includeExternal = d.bool(forKey: "includeExternal")
        includeHidden = d.bool(forKey: "includeHidden")
        includePackages = d.bool(forKey: "includePackages")
        skipDevFolders = d.bool(forKey: "skipDevFolders")
        showInDock = d.bool(forKey: "showInDock")
        frosted = d.bool(forKey: "frosted")
        hotkeyOpensQuickSearch = d.bool(forKey: "hotkeyQuick")
        theme = AppTheme(rawValue: d.string(forKey: "theme") ?? "") ?? .system
        hotkeyCode = d.integer(forKey: "hotkeyCode")
        hotkeyMods = d.integer(forKey: "hotkeyMods")
        hotkeyLabel = d.string(forKey: "hotkeyLabel") ?? "⌃⌥Space"
    }

    var config: IndexConfig {
        IndexConfig(home: NSHomeDirectory(), entireDisk: entireDisk, includeApps: includeApps,
                    includeExternal: includeExternal, includeHidden: includeHidden,
                    includePackages: includePackages, skipDevFolders: skipDevFolders)
    }
}

/// Rules that decide which names the crawler and the live watcher keep.
struct CrawlFilter {
    let hidden: Bool
    let packages: Bool
    let dev: Bool
    let skipPaths: Set<String>

    init(_ c: IndexConfig) {
        hidden = c.includeHidden
        packages = c.includePackages
        dev = c.skipDevFolders
        skipPaths = c.skipPaths
    }

    static let junk: [[UInt8]] = [".DS_Store", ".Spotlight-V100", ".fseventsd", ".Trashes",
                                  ".DocumentRevisions-V100", ".TemporaryItems", ".localized", ".VolumeIcon.icns"].map { Array($0.utf8) }
    static let devNames: [[UInt8]] = ["node_modules", ".git", "__pycache__", ".gradle"].map { Array($0.utf8) }
    static let pkgSuffixes: [[UInt8]] = [".app", ".framework", ".bundle", ".plugin", ".xcodeproj", ".xcworkspace",
                                         ".photoslibrary", ".musiclibrary", ".fcpbundle", ".sparsebundle", ".xpc",
                                         ".appex", ".kext", ".lproj"].map { Array($0.utf8) }

    @inline(__always)
    static func isJunk(_ p: UnsafePointer<UInt8>, _ n: Int) -> Bool {
        if p[0] != 46 { return false }   // every junk name starts with "."
        for j in junk where j.count == n {
            var same = true
            for i in 0..<n where p[i] != j[i] { same = false; break }
            if same { return true }
        }
        return false
    }

    /// True when the crawler must keep the folder entry but not enter it.
    func skipDescent(lower a: [UInt8], start: Int, len: Int) -> Bool {
        if dev {
            for nme in CrawlFilter.devNames where nme.count == len {
                var same = true
                for i in 0..<len where a[start + i] != nme[i] { same = false; break }
                if same { return true }
            }
        }
        if !packages {
            for suf in CrawlFilter.pkgSuffixes where suf.count <= len {
                var same = true
                let off = start + len - suf.count
                for i in 0..<suf.count where a[off + i] != suf[i] { same = false; break }
                if same { return true }
            }
        }
        return false
    }

    /// Path check for the live watcher. It works on strings because events are rare.
    func excludes(path: String) -> Bool {
        for s in skipPaths where path == s || path.hasPrefix(s + "/") { return true }
        let comps = path.split(separator: "/", omittingEmptySubsequences: true)
        for (i, c) in comps.enumerated() {
            let b = Array(c.utf8)
            if b.isEmpty { continue }
            if !hidden && b[0] == 46 { return true }
            if CrawlFilter.junk.contains(b) { return true }
            let lower = Array(String(c).lowercased().utf8)
            if skipDescent(lower: lower, start: 0, len: lower.count), i < comps.count - 1 { return true }
        }
        return false
    }
}
