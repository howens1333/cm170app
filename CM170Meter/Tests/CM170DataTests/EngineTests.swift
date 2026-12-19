import XCTest
@testable import CM170Core
@testable import CM170Data

/// Drives the real RecordingEngine against a real SQLite file with a fake clock (no timers).
private final class Harness {
    let path = makeTempDBPath()
    var store: SQLiteRecordingStore
    var engine: RecordingEngine!
    var now: Date
    let cal: Calendar

    init(start: Date? = nil, cal: Calendar) throws {
        self.cal = cal
        store = try SQLiteRecordingStore(path: path)
        now = start ?? Date(timeIntervalSince1970: 0)
        engine = RecordingEngine(store: store, calendar: cal, clock: { [unowned self] in self.now }, runsTimer: false)
    }

    /// Simulates quitting and relaunching the app (new engine, same database file).
    func relaunch(at date: Date, reopenDatabase: Bool = true) throws {
        now = date
        if reopenDatabase { store = try SQLiteRecordingStore(path: path) }
        engine = RecordingEngine(store: store, calendar: cal, clock: { [unowned self] in self.now }, runsTimer: false)
        engine.start(); flush()
    }

    func flush() { engine.queue.sync {} }
    func advance(to date: Date) { now = date; engine.queue.sync { engine.tick(date) } }
    func live(_ tenths: Int) { engine.meterStateChanged(.live(Harness.reading(tenths))); flush() }
    func lose() { engine.meterStateChanged(.disconnected); flush() }
    func all() throws -> [Recording] { try store.recordings() }

    static func reading(_ tenths: Int, weighting: UInt8 = 0x18) -> MeterReading {
        var f = [UInt8](repeating: 0, count: 32)
        f[0] = 2; f[31] = 3; f[1] = weighting
        f[5] = UInt8(tenths >> 8); f[6] = UInt8(tenths & 0xFF)
        return try! MeterReading(frame: f)
    }
}

final class EngineTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Chicago")!; return c
    }()
    private func d(_ day: Int, _ h: Int, _ m: Int = 0, _ s: Int = 0, month: Int = 12) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: h, minute: m, second: s))!
    }
    private func harness(at date: Date) throws -> Harness {
        let h = try Harness(start: date, cal: cal); h.engine.start(); h.flush(); return h
    }

    // Saturday 2026-12-19 is outside the Sunday window; Sunday is 2026-12-20.

    func testManualRecordingSamplesEveryFiveSecondsWithExactTimestamps() throws {
        let t0 = d(19, 10)
        let h = try harness(at: t0)
        h.live(600)
        h.engine.startManualRecording(); h.flush()
        XCTAssertEqual(h.engine.status.active?.kind, .manual)

        h.advance(to: t0.addingTimeInterval(4.9))         // not due yet
        h.live(612)
        h.advance(to: t0.addingTimeInterval(5))
        h.live(655)
        h.advance(to: t0.addingTimeInterval(10))
        h.engine.stopRecording(); h.flush()

        let rec = try h.all()[0]
        XCTAssertFalse(rec.isActive); XCTAssertEqual(rec.kind, .manual)
        XCTAssertEqual(rec.start, t0); XCTAssertEqual(rec.end, t0.addingTimeInterval(10))
        let s = try h.store.samples(for: rec.id)
        XCTAssertEqual(s.map { $0.timestamp }, [t0, t0.addingTimeInterval(5), t0.addingTimeInterval(10)])
        XCTAssertEqual(s.map { $0.tenths }, [600, 612, 655])      // latest live value at each capture instant
    }

    func testLiveMonitoringDoesNotNeedRecordingAndNothingIsStoredWhenIdle() throws {
        let h = try harness(at: d(19, 10))
        h.live(600); h.advance(to: d(19, 10, 5)); h.live(700); h.advance(to: d(19, 10, 10))
        XCTAssertTrue(try h.all().isEmpty)
        XCTAssertNil(h.engine.status.active)
    }

    func testNoSamplesAreInventedWhileMeterIsUnavailable() throws {
        let t0 = d(19, 10)
        let h = try harness(at: t0)
        h.engine.startManualRecording(); h.flush()           // meter not live yet
        h.advance(to: t0.addingTimeInterval(5)); h.advance(to: t0.addingTimeInterval(10))
        XCTAssertEqual(try h.store.samples(for: try h.all()[0].id).count, 0)

        h.now = t0.addingTimeInterval(12); h.live(640)        // meter appears: first sample immediately
        h.advance(to: t0.addingTimeInterval(14)); h.advance(to: t0.addingTimeInterval(17))
        let s = try h.store.samples(for: try h.all()[0].id)
        XCTAssertEqual(s.map { $0.timestamp }, [t0.addingTimeInterval(12), t0.addingTimeInterval(17)])

        h.lose(); h.advance(to: t0.addingTimeInterval(22)); h.advance(to: t0.addingTimeInterval(27))
        XCTAssertEqual(try h.store.samples(for: try h.all()[0].id).count, 2, "gap while disconnected")
    }

    func testScheduledRecordingStartsAt6AMAndEndsAt1PMExactly() throws {
        let h = try harness(at: d(20, 5, 59, 59))
        h.live(600)
        h.advance(to: d(20, 5, 59, 59))
        XCTAssertNil(h.engine.status.active)

        h.advance(to: d(20, 6))
        let a = h.engine.status.active
        XCTAssertEqual(a?.kind, .scheduled); XCTAssertEqual(a?.start, d(20, 6))

        h.advance(to: d(20, 12, 59, 59)); XCTAssertNotNil(h.engine.status.active)
        h.advance(to: d(20, 13))
        XCTAssertNil(h.engine.status.active)
        h.advance(to: d(20, 13, 0, 30)); h.advance(to: d(20, 14))
        let list = try h.all()
        XCTAssertEqual(list.count, 1, "no restart after the window")
        XCTAssertEqual(list[0].end, d(20, 13))
        XCTAssertEqual(list[0].duration(), 7 * 3600)
    }

    func testMissedStartWhenLaunchedMidWindowStartsImmediately() throws {
        let h = try harness(at: d(20, 8, 30))
        h.live(600)
        h.advance(to: d(20, 8, 30, 1))
        XCTAssertEqual(h.engine.status.active?.kind, .scheduled)
        XCTAssertEqual(h.engine.status.active?.start, d(20, 8, 30))
        h.advance(to: d(20, 13))
        XCTAssertEqual(try h.all()[0].end, d(20, 13))
    }

    func testNoScheduledRecordingWhenLaunchedAfterWindow() throws {
        let h = try harness(at: d(20, 13, 30)); h.live(600); h.advance(to: d(20, 14))
        XCTAssertTrue(try h.all().isEmpty)
    }

    func testManualRecordingRunningWhenWindowOpensIsNotDuplicatedOrConverted() throws {
        let h = try harness(at: d(20, 5, 30)); h.live(600)
        h.engine.startManualRecording(); h.flush()
        h.advance(to: d(20, 6)); h.advance(to: d(20, 6, 0, 5))
        XCTAssertEqual(try h.all().count, 1, "one session, one measurement stream")
        XCTAssertEqual(h.engine.status.active?.kind, .manual)
        h.advance(to: d(20, 13, 0, 1))
        XCTAssertEqual(h.engine.status.active?.kind, .manual, "manual runs until the user stops it")
        h.engine.stopRecording(); h.flush()
        XCTAssertEqual(try h.all().count, 1)
    }

    func testManualStartDuringScheduledRecordingDoesNotCreateSecondSession() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.engine.startManualRecording(); h.flush()
        XCTAssertEqual(try h.all().count, 1)
        XCTAssertEqual(h.engine.status.active?.kind, .scheduled)
    }

    func testStoppingDuringWindowKeepsScheduleQuietForRestOfThatWindowAndSurvivesRelaunch() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.now = d(20, 9); h.engine.stopRecording(); h.flush()
        XCTAssertNil(h.engine.status.active)
        h.advance(to: d(20, 9, 0, 10)); h.advance(to: d(20, 10))
        XCTAssertEqual(try h.all().count, 1, "the user's stop is respected")

        try h.relaunch(at: d(20, 11)); h.live(600); h.advance(to: d(20, 11, 0, 5))
        XCTAssertEqual(try h.all().count, 1, "still suppressed after relaunch")

        h.advance(to: d(27, 6))                                     // next Sunday it runs again
        XCTAssertEqual(h.engine.status.active?.kind, .scheduled)
        XCTAssertEqual(try h.all().count, 2)
    }

    func testManualStartAfterStoppingInsideWindowIsAllowed() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.engine.stopRecording(); h.flush()
        h.engine.startManualRecording(); h.flush()
        XCTAssertEqual(h.engine.status.active?.kind, .manual)
        XCTAssertEqual(try h.all().count, 2)
    }

    func testGracefulQuitFinalizesAndRelaunchInWindowStartsNewScheduledSession() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.now = d(20, 8); h.engine.stop()
        XCTAssertFalse(try h.all()[0].isActive)
        XCTAssertEqual(try h.all()[0].end, d(20, 8))
        try h.relaunch(at: d(20, 8, 10)); h.live(600); h.advance(to: d(20, 8, 10, 1))
        XCTAssertEqual(h.engine.status.active?.kind, .scheduled)
        XCTAssertEqual(try h.all().count, 2)
    }

    func testCrashRecoveryResumesRecentScheduledSession() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.advance(to: d(20, 7, 0, 6))                                   // a couple of samples stored
        let id = try h.all()[0].id
        // Simulate a crash: no stop(), just a brand-new engine 20 seconds later.
        try h.relaunch(at: d(20, 7, 0, 26))
        XCTAssertEqual(h.engine.status.active?.id, id, "resumed the same session")
        XCTAssertEqual(try h.all().count, 1)
        h.live(610); h.advance(to: d(20, 7, 0, 27))
        XCTAssertGreaterThan(try h.store.samples(for: id).count, 2)
    }

    func testCrashRecoveryFinalizesStaleOrManualSessionsAtLastSample() throws {
        let t0 = d(19, 10)
        let h = try harness(at: t0); h.live(600)
        h.engine.startManualRecording(); h.flush(); h.advance(to: t0.addingTimeInterval(5))
        try h.relaunch(at: t0.addingTimeInterval(3600))                 // crash, back an hour later
        let rec = try h.all()[0]
        XCTAssertFalse(rec.isActive)
        XCTAssertEqual(rec.end, t0.addingTimeInterval(5), "closed at the last stored sample")
        XCTAssertNil(h.engine.status.active)
    }

    func testScheduleToggleIsPersistedAndStopsScheduledRecording() throws {
        let h = try harness(at: d(20, 7)); h.live(600); h.advance(to: d(20, 7, 0, 1))
        h.engine.setScheduleEnabled(false); h.flush()
        XCTAssertNil(h.engine.status.active)
        XCTAssertFalse(h.engine.status.schedule.enabled)
        try h.relaunch(at: d(20, 8)); h.live(600); h.advance(to: d(20, 8, 0, 5))
        XCTAssertFalse(h.engine.status.schedule.enabled, "persisted")
        XCTAssertNil(h.engine.status.active, "disabled schedule does not record")
        XCTAssertNil(h.engine.status.nextScheduledStart)
        h.engine.setScheduleEnabled(true); h.flush()
        XCTAssertEqual(h.engine.status.active?.kind, .scheduled, "re-enabling inside the window records")
    }

    func testCadenceRestartsAfterLongGapInsteadOfBursting() throws {
        let t0 = d(19, 10)
        let h = try harness(at: t0); h.live(600)
        h.engine.startManualRecording(); h.flush()
        h.advance(to: t0.addingTimeInterval(600))       // e.g. the Mac slept for 10 minutes
        h.advance(to: t0.addingTimeInterval(601))
        let s = try h.store.samples(for: try h.all()[0].id)
        XCTAssertEqual(s.map { $0.timestamp }, [t0, t0.addingTimeInterval(600)])
    }

    func testStatisticsComeFromStoredSamples() throws {
        let t0 = d(19, 10)
        let h = try harness(at: t0)
        h.engine.startManualRecording(); h.flush()
        for (i, v) in [600, 620, 640, 700].enumerated() {
            h.live(v); h.advance(to: t0.addingTimeInterval(Double(i) * 5))
        }
        h.engine.stopRecording(); h.flush()
        let rec = try h.all()[0]
        let stats = RecordingStatistics(samples: try h.store.samples(for: rec.id), duration: rec.duration())
        XCTAssertEqual(stats.count, 4); XCTAssertEqual(stats.maximum, 70.0); XCTAssertEqual(stats.minimum, 60.0)
        XCTAssertEqual(stats.mean!, 64.0, accuracy: 1e-9); XCTAssertEqual(stats.median!, 63.0, accuracy: 1e-9)
    }
}
