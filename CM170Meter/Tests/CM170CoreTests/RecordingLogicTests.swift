import XCTest
@testable import CM170Core

private func sample(_ t: TimeInterval, _ tenths: Int, _ w: MeterReading.FrequencyWeighting = .a) -> Sample {
    Sample(timestamp: Date(timeIntervalSince1970: t), tenths: tenths, weighting: w)
}

final class StatisticsTests: XCTestCase {
    func testMeanMedianMinMaxOddCount() {
        let s = RecordingStatistics(samples: [sample(0, 650), sample(5, 600), sample(10, 700)], duration: 10)
        XCTAssertEqual(s.count, 3)
        XCTAssertEqual(s.mean!, 65.0, accuracy: 1e-9)
        XCTAssertEqual(s.median!, 65.0)
        XCTAssertEqual(s.maximum, 70.0)
        XCTAssertEqual(s.minimum, 60.0)
        XCTAssertEqual(s.duration, 10)
    }

    func testMedianEvenCountAveragesMiddlePair() {
        let s = RecordingStatistics(samples: [sample(0, 600), sample(1, 641), sample(2, 650), sample(3, 900)], duration: 3)
        XCTAssertEqual(s.median!, (64.1 + 65.0) / 2, accuracy: 1e-9)
    }

    func testMedianIsNotInputOrder() {
        let s = RecordingStatistics(samples: [sample(0, 900), sample(1, 100), sample(2, 500)], duration: 2)
        XCTAssertEqual(s.median, 50.0)
    }

    func testLeqIsEnergyAverageNotArithmeticMean() {
        let s = RecordingStatistics(samples: [sample(0, 500), sample(5, 600)], duration: 5)
        XCTAssertEqual(s.mean!, 55.0, accuracy: 1e-9)                    // arithmetic
        XCTAssertEqual(s.leq!, 10 * log10((1e5 + 1e6) / 2), accuracy: 1e-9)   // 57.40...
        XCTAssertEqual(s.leq!, 57.40, accuracy: 0.01)
        XCTAssertGreaterThan(s.leq!, s.mean!)
    }

    func testLeqOfConstantLevelEqualsThatLevel() {
        let s = RecordingStatistics(samples: (0..<10).map { sample(Double($0), 723) }, duration: 9)
        XCTAssertEqual(s.leq!, 72.3, accuracy: 1e-9)
        XCTAssertEqual(s.mean!, 72.3, accuracy: 1e-9)
    }

    func testEmptyRecordingHasNoStatistics() {
        let s = RecordingStatistics(samples: [], duration: 30)
        XCTAssertEqual(s.count, 0)
        XCTAssertNil(s.mean); XCTAssertNil(s.median); XCTAssertNil(s.maximum); XCTAssertNil(s.leq)
    }

    func testDurationFormatting() {
        XCTAssertEqual(Formatting.duration(0), "0:00:00")
        XCTAssertEqual(Formatting.duration(7 * 3600), "7:00:00")
        XCTAssertEqual(Formatting.duration(3725), "1:02:05")
    }
}

final class ScheduleTests: XCTestCase {
    private func calendar(_ tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: tz)!; return c
    }
    private func date(_ c: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0, _ s: Int = 0) -> Date {
        c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }

    func testSundayWindowBoundaries() {
        let c = calendar("America/Chicago"); let sch = WeeklySchedule.sundayMorning
        // 2026-12-20 is a Sunday.
        XCTAssertNil(sch.window(containing: date(c, 2026, 12, 20, 5, 59, 59), calendar: c))
        let w = sch.window(containing: date(c, 2026, 12, 20, 6), calendar: c)
        XCTAssertEqual(w?.start, date(c, 2026, 12, 20, 6)); XCTAssertEqual(w?.end, date(c, 2026, 12, 20, 13))
        XCTAssertNotNil(sch.window(containing: date(c, 2026, 12, 20, 12, 59, 59), calendar: c))
        XCTAssertNil(sch.window(containing: date(c, 2026, 12, 20, 13), calendar: c))
        XCTAssertNil(sch.window(containing: date(c, 2026, 12, 19, 8), calendar: c), "Saturday")
        XCTAssertNil(sch.window(containing: date(c, 2026, 12, 21, 8), calendar: c), "Monday")
    }

    func testNextWindowStart() {
        let c = calendar("America/Chicago"); let sch = WeeklySchedule.sundayMorning
        XCTAssertEqual(sch.nextWindowStart(after: date(c, 2026, 12, 19, 12), calendar: c), date(c, 2026, 12, 20, 6))
        XCTAssertEqual(sch.nextWindowStart(after: date(c, 2026, 12, 20, 6), calendar: c), date(c, 2026, 12, 27, 6))
        XCTAssertEqual(sch.nextWindowStart(after: date(c, 2026, 12, 20, 14), calendar: c), date(c, 2026, 12, 27, 6))
        XCTAssertEqual(sch.nextWindowStart(after: date(c, 2026, 12, 20, 5), calendar: c), date(c, 2026, 12, 20, 6))
    }

    func testFollowsLocalTimeAcrossDaylightSavingChange() {
        let c = calendar("America/Chicago")          // US clocks spring forward Sunday 2027-03-14 at 2 AM
        let w = WeeklySchedule.sundayMorning.window(containing: date(c, 2027, 3, 14, 7), calendar: c)!
        XCTAssertEqual(c.component(.hour, from: w.start), 6)
        XCTAssertEqual(c.component(.hour, from: w.end), 13)
        let fall = WeeklySchedule.sundayMorning.window(containing: date(c, 2027, 11, 7, 7), calendar: c)!  // fall back day
        XCTAssertEqual(c.component(.hour, from: fall.start), 6)
        XCTAssertEqual(c.component(.hour, from: fall.end), 13)
    }

    func testUsesTheMacsTimeZone() {
        let ny = calendar("America/New_York"), la = calendar("America/Los_Angeles")
        let instant = date(ny, 2026, 12, 20, 6)      // 6 AM in New York is 3 AM in Los Angeles
        XCTAssertNotNil(WeeklySchedule.sundayMorning.window(containing: instant, calendar: ny))
        XCTAssertNil(WeeklySchedule.sundayMorning.window(containing: instant, calendar: la))
    }

    func testCodableRoundTripAndSummary() throws {
        let data = try JSONEncoder().encode(WeeklySchedule.sundayMorning)
        XCTAssertEqual(try JSONDecoder().decode(WeeklySchedule.self, from: data), .sundayMorning)
        XCTAssertEqual(WeeklySchedule.sundayMorning.summary, "Sundays, 6:00 AM to 1:00 PM")
    }
}

final class CSVTests: XCTestCase {
    func testCSVUsesActualTimestampsAndIncludesSummary() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/Chicago")!
        let t0 = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 6))!
        // Deliberately irregular spacing: the export must not assume a perfect 5 s grid.
        let samples = [Sample(timestamp: t0, tenths: 652, weighting: .a),
                       Sample(timestamp: t0.addingTimeInterval(5), tenths: 661, weighting: .a),
                       Sample(timestamp: t0.addingTimeInterval(11), tenths: 648, weighting: .a)]
        let rec = Recording(kind: .scheduled, start: t0, end: t0.addingTimeInterval(7 * 3600))
        let csv = CSVExport.csv(recording: rec, samples: samples, timeZone: cal.timeZone)
        let lines = csv.components(separatedBy: "\r\n")

        XCTAssertEqual(lines[0], "Timestamp,dB Reading,,Summary,Value")
        XCTAssertTrue(lines[1].hasPrefix("2026-12-20 06:00:00,65.2,,Recording date,2026-12-20"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("2026-12-20 06:00:05,66.1,,Recording type,Scheduled"), lines[2])
        XCTAssertTrue(lines[3].hasPrefix("2026-12-20 06:00:11,64.8,,Start,"), lines[3])   // real 6 s gap preserved
        XCTAssertTrue(csv.contains("Duration (h:mm:ss),7:00:00"))
        XCTAssertTrue(csv.contains("Sample count,3"))
        XCTAssertTrue(csv.contains("Mean dB (arithmetic),65.37"))
        XCTAssertTrue(csv.contains("Median dB,65.2"))
        XCTAssertTrue(csv.contains("Maximum dB,66.1"))
        XCTAssertTrue(csv.contains("Minimum dB,64.8"))
        XCTAssertTrue(csv.contains("Leq dB (energy average of samples),"))
        XCTAssertTrue(csv.contains("Frequency weighting,dBA"))
        XCTAssertTrue(csv.contains("Time zone,America/Chicago"))
        XCTAssertTrue(csv.hasSuffix("\r\n"))
    }

    func testSummaryLongerThanDataStillExportsEveryRow() {
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let rec = Recording(kind: .manual, start: t0, end: t0.addingTimeInterval(60))
        let csv = CSVExport.csv(recording: rec, samples: [], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(csv.contains("Recording type,Manual"))
        XCTAssertTrue(csv.contains("Sample count,0"))
        XCTAssertEqual(Set(csv.components(separatedBy: "\r\n").filter { !$0.isEmpty }.map { $0.filter { $0 == "," }.count }), [4])
    }

    func testEscaping() {
        XCTAssertEqual(CSVExport.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(CSVExport.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(CSVExport.escape("plain"), "plain")
    }
}
