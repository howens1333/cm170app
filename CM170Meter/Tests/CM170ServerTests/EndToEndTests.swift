import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import CM170Server
import CM170Core
import CM170Data

/// The app's real wiring (monitor -> hub -> server, monitor -> recorder), with only the USB device simulated.
final class EndToEndTests: XCTestCase {
    private func fetch(_ port: UInt16, _ path: String) -> [String: Any]? {
        let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
        var result: [String: Any]?
        let done = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url); req.timeoutInterval = 2
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let d = data { result = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 3)
        return result
    }

    private func wait(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.02) }
        return cond()
    }

    func testLiveReadingsRecordingAndAPIShareOneUSBPipeline() throws {
        let provider = SimulatedMeterProvider()
        let hub = LiveDataHub(); hub.isSimulated = true
        var timing = MeterMonitor.Timing(); timing.pollInterval = 0.05
        let monitor = MeterMonitor(provider: provider, timing: timing)
        let store = try SQLiteRecordingStore(path: NSTemporaryDirectory() + "e2e-\(UUID().uuidString).sqlite")
        // Isolate from the real clock: the live Sunday schedule must not start a recording mid-test.
        let off = WeeklySchedule(enabled: false, weekday: 1, startMinutes: 360, endMinutes: 780)
        try store.setSetting("schedule", String(decoding: try JSONEncoder().encode(off), as: UTF8.self))
        let engine = RecordingEngine(store: store, sampleInterval: 0.2)
        let server = LocalServer(hub: hub)

        engine.onStatusChange = { hub.update(recording: $0) }
        monitor.onReading = { hub.update(reading: $0) }
        monitor.onStateChange = { engine.meterStateChanged($0); hub.update(state: $0) }
        engine.start(); monitor.start()
        server.apply(LocalServerConfiguration(port: 0))
        defer { server.stop(); engine.stop(); monitor.stop() }
        let port = try XCTUnwrap(server.status.port)

        // 1. The API serves real values coming through the real protocol stack.
        XCTAssertTrue(wait { (self.fetch(port, "/api/current")?["decibels"] as? Double) != nil }, "live reading reaches the API")
        let live = try XCTUnwrap(fetch(port, "/api/current"))
        XCTAssertEqual(live["connected"] as? Bool, true)
        let db = try XCTUnwrap(live["decibels"] as? Double)
        XCTAssertTrue((50...95).contains(db), "\(db)")
        XCTAssertEqual(live["simulated"] as? Bool, true)
        XCTAssertEqual(live["recording"] as? Bool, false)

        // 2. Values keep changing (it is live, not a snapshot).
        var seen = Set<Double>()
        _ = wait(4) { if let v = self.fetch(port, "/api/current")?["decibels"] as? Double { seen.insert(v) }; return seen.count >= 3 }
        XCTAssertGreaterThanOrEqual(seen.count, 3)

        // 3. Recording runs while the API keeps serving, and the API reports it.
        engine.startManualRecording()
        XCTAssertTrue(wait { self.fetch(port, "/api/current")?["recording"] as? Bool == true })
        let during = try XCTUnwrap(fetch(port, "/api/current"))
        XCTAssertNotNil(during["recordingId"] as? String); XCTAssertEqual(during["recordingType"] as? String, "manual")
        XCTAssertNotNil(during["decibels"] as? Double, "live display continues during recording")
        Thread.sleep(forTimeInterval: 1.5)
        engine.stopRecording()
        XCTAssertTrue(wait { self.fetch(port, "/api/current")?["recording"] as? Bool == false })

        let rec = try XCTUnwrap(try store.recordings().first)
        let samples = try store.samples(for: rec.id)
        XCTAssertGreaterThanOrEqual(samples.count, 4, "recorder sampled normally while the server was active")
        XCTAssertTrue(samples.allSatisfy { (50...95).contains($0.decibels) })

        // 4. Exactly one USB pipeline, no matter how many consumers.
        XCTAssertEqual(provider.openCount, 1)
    }
}
