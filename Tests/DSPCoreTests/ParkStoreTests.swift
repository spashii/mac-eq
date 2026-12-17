import XCTest
@testable import DSPCore

final class ParkStoreTests: XCTestCase {
    private func store() -> ParkStore {
        ParkStore(url: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("parked-output.json"))
    }

    private let record = ParkRecord(pid: 1, originalUID: "may", wasSystemDefault: true, fallbackUID: "speakers",
                                    mute: 0, volumes: ["0": 0.5, "1": 0.25])

    func testRoundTrip() {
        let s = store()
        XCTAssertNil(s.load())
        XCTAssertTrue(s.save(record))
        XCTAssertEqual(s.load(), record)
        s.clear()
        XCTAssertNil(s.load())
    }

    func testUnreadableRecordIsDropped() throws {
        let s = store()
        try FileManager.default.createDirectory(at: s.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nope".utf8).write(to: s.url)
        XCTAssertNil(s.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: s.url.path))
    }

    func testRecordOfALiveProcessIsLeftAlone() {
        let s = store()
        var r = record
        r.pid = getppid()
        s.save(r)
        XCTAssertFalse(AudioRoute.recoverParked(store: s))
        XCTAssertNotNil(s.load())
    }

    func testRecordOfADeadProcessIsRestoredAndRemoved() {
        let s = store()
        var r = record
        r.pid = 0x7ffffffe
        s.save(r)
        XCTAssertTrue(AudioRoute.recoverParked(store: s, waitForOutput: 0))
        XCTAssertNil(s.load())
    }
}
