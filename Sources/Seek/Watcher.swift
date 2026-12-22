import Foundation
import CoreServices

/// Reports file changes under the index roots so new files appear in seconds.
final class FSWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "seek.fsevents", qos: .utility)
    private let handler: ([(String, UInt32)]) -> Void

    init(roots: [String], since: FSEventStreamEventId = FSEventStreamEventId(kFSEventStreamEventIdSinceNow), handler: @escaping ([(String, UInt32)]) -> Void) {
        self.handler = handler
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let cb: FSEventStreamCallback = { _, info, n, paths, flags, _ in
            let w = Unmanaged<FSWatcher>.fromOpaque(info!).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
            var out: [(String, UInt32)] = []
            out.reserveCapacity(n)
            for i in 0..<min(n, arr.count) { out.append((arr[i], flags[i])) }
            w.handler(out)
        }
        let f = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        stream = FSEventStreamCreate(nil, cb, &ctx, roots as CFArray, since, 0.5, f)
        if let s = stream {
            FSEventStreamSetDispatchQueue(s, queue)
            FSEventStreamStart(s)
        }
    }

    func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    deinit { stop() }
}
