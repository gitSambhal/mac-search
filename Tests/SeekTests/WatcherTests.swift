import XCTest
import CoreServices
@testable import Seek

final class WatcherTests: XCTestCase {
    /// Changes made after a saved event id must come back when a new watcher starts from that id.
    func testReplayDeliversChangesMadeWhileClosed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("seek-replay-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        Thread.sleep(forTimeInterval: 1)
        let savedId = FSEventsGetCurrentEventId()
        Thread.sleep(forTimeInterval: 0.5)
        FileManager.default.createFile(atPath: root + "/made_while_closed.txt", contents: Data(count: 1))
        Thread.sleep(forTimeInterval: 2)

        let got = expectation(description: "replayed event")
        got.assertForOverFulfill = false
        let w = FSWatcher(roots: [root], since: savedId) { events in
            if events.contains(where: { $0.0.hasSuffix("made_while_closed.txt") }) { got.fulfill() }
        }
        wait(for: [got], timeout: 10)
        w.stop()
    }
}
