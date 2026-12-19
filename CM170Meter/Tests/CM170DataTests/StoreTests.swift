import XCTest
@testable import CM170Core
@testable import CM170Data

func makeTempDBPath() -> String {
    NSTemporaryDirectory() + "cm170-test-\(UUID().uuidString).sqlite"
}

final class SQLiteStoreTests: XCTestCase {
    func testRoundTripAndOrdering() throws {
        let store = try SQLiteRecordingStore(path: makeTempDBPath())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000.25)
        let r = Recording(kind: .scheduled, start: t0)
        try store.createRecording(r)
        try store.addSample(Sample(timestamp: t0.addingTimeInterval(5), tenths: 611, weighting: .a), to: r.id)
        try store.addSample(Sample(timestamp: t0, tenths: 600, weighting: .c), to: r.id)
        let s = try store.samples(for: r.id)
        XCTAssertEqual(s.map { $0.tenths }, [600, 611], "ordered by timestamp")
        XCTAssertEqual(s[0].timestamp, t0, "sub-second timestamps are preserved")
        XCTAssertEqual(s.map { $0.weighting }, [.c, .a])

        var list = try store.recordings()
        XCTAssertEqual(list.count, 1)
        XCTAssertTrue(list[0].isActive); XCTAssertEqual(list[0].sampleCount, 2); XCTAssertEqual(list[0].kind, .scheduled)

        try store.finishRecording(id: r.id, end: t0.addingTimeInterval(60))
        list = try store.recordings()
        XCTAssertEqual(list[0].end, t0.addingTimeInterval(60)); XCTAssertEqual(list[0].duration(), 60)
        XCTAssertTrue(try store.unfinishedRecordings().isEmpty)
        XCTAssertEqual(try store.lastSampleDate(for: r.id), t0.addingTimeInterval(5))
    }

    func testDataSurvivesReopeningTheDatabase() throws {
        let path = makeTempDBPath()
        let r = Recording(kind: .manual, start: Date(timeIntervalSince1970: 1_800_000_000))
        do {
            let store = try SQLiteRecordingStore(path: path)
            try store.createRecording(r)
            try store.addSample(Sample(timestamp: r.start, tenths: 555, weighting: .a), to: r.id)
            try store.finishRecording(id: r.id, end: r.start.addingTimeInterval(5))
            try store.setSetting("k", "v")
        }   // store deallocated: connection closed, as after quitting the app
        let reopened = try SQLiteRecordingStore(path: path)
        XCTAssertEqual(try reopened.recordings().map { $0.id }, [r.id])
        XCTAssertEqual(try reopened.samples(for: r.id).map { $0.tenths }, [555])
        XCTAssertEqual(try reopened.setting("k"), "v")
    }

    func testListIsNewestFirst() throws {
        let store = try SQLiteRecordingStore(path: makeTempDBPath())
        let a = Recording(kind: .manual, start: Date(timeIntervalSince1970: 100), end: Date(timeIntervalSince1970: 200))
        let b = Recording(kind: .scheduled, start: Date(timeIntervalSince1970: 300), end: Date(timeIntervalSince1970: 400))
        try store.createRecording(a); try store.createRecording(b)
        XCTAssertEqual(try store.recordings().map { $0.id }, [b.id, a.id])
    }

    func testDatabaseRefusesTwoRecordingsInProgress() throws {
        let store = try SQLiteRecordingStore(path: makeTempDBPath())
        try store.createRecording(Recording(kind: .manual, start: Date()))
        XCTAssertThrowsError(try store.createRecording(Recording(kind: .scheduled, start: Date())),
                             "a second in-progress recording must be impossible")
    }

    func testSettingsInsertUpdateDelete() throws {
        let store = try SQLiteRecordingStore(path: makeTempDBPath())
        XCTAssertNil(try store.setting("a"))
        try store.setSetting("a", "1"); try store.setSetting("a", "2")
        XCTAssertEqual(try store.setting("a"), "2")
        try store.setSetting("a", nil)
        XCTAssertNil(try store.setting("a"))
    }
}
