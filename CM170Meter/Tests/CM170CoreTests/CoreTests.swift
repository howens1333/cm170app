import XCTest
@testable import CM170Core

final class FramingTests: XCTestCase {
    func testPollFrameBytes() {
        XCTAssertEqual(MeterCommand.poll(sequence: 7).bytes, [0x02, 0x41, 0, 0, 0, 7, 0x03])
        XCTAssertEqual(MeterCommand.identify.bytes, [0x02, 0x4B, 0, 0, 0, 0, 0x03])
    }

    func testControlReport() {
        XCTAssertEqual(HTUSBFraming.controlReport(op: 1, length: 7, featureSize: 8),
                       [0x43, 0x01, 0x07, 0x00, 0, 0, 0, 0])
        XCTAssertEqual(HTUSBFraming.controlReport(op: 4, length: 0x20, featureSize: 8),
                       [0x43, 0x04, 0x20, 0x00, 0, 0, 0, 0])
        XCTAssertEqual(HTUSBFraming.controlReport(op: 4, length: 0x1234, featureSize: 8)[2...3], [0x34, 0x12])
    }

    func testOutputChunkingMatchesWindowsDLL() {
        // A 7-byte command fits exactly one 8-byte report: [07][7 bytes].
        let cmd = MeterCommand.poll(sequence: 9).bytes
        XCTAssertEqual(HTUSBFraming.outputReports(for: cmd, reportSize: 8),
                       [[0x07, 0x02, 0x41, 0, 0, 0, 9, 0x03]])
        // 10 bytes -> 7 + 3 with 0xFF padding.
        let r = HTUSBFraming.outputReports(for: Array(1...10), reportSize: 8)
        XCTAssertEqual(r, [[7, 1, 2, 3, 4, 5, 6, 7], [3, 8, 9, 10, 0xFF, 0xFF, 0xFF, 0xFF]])
    }

    func testInputPayloadExtraction() {
        XCTAssertEqual(HTUSBFraming.payload(fromInputReport: [3, 9, 8, 7, 0xFF, 0xFF, 0xFF, 0xFF]), [9, 8, 7])
        XCTAssertEqual(HTUSBFraming.payload(fromInputReport: [0, 1, 2]), [])
        XCTAssertEqual(HTUSBFraming.payload(fromInputReport: [9, 1, 2]), [1, 2])   // count clamped
        XCTAssertEqual(HTUSBFraming.payload(fromInputReport: []), [])
    }
}

final class ReadingTests: XCTestCase {
    private func frame(tenths: Int, f1: UInt8 = 0x18, f2: UInt8 = 0) -> [UInt8] {
        var f = [UInt8](repeating: 0, count: 32)
        f[0] = 2; f[31] = 3; f[1] = f1; f[2] = f2
        f[5] = UInt8(tenths >> 8); f[6] = UInt8(tenths & 0xFF)
        return f
    }

    func testDecibelDecoding() throws {
        XCTAssertEqual(try MeterReading(frame: frame(tenths: 582)).decibels, 58.2)
        XCTAssertEqual(try MeterReading(frame: frame(tenths: 1300)).decibels, 130.0)   // needs the high byte
        XCTAssertEqual(try MeterReading(frame: frame(tenths: 0)).decibels, 0.0)
        XCTAssertEqual(try MeterReading(frame: frame(tenths: 300)).decibels, 30.0)
    }

    func testFlags() throws {
        let a = try MeterReading(frame: frame(tenths: 500, f1: 0x08 | 0x10))
        XCTAssertEqual(a.frequencyWeighting, .a); XCTAssertEqual(a.timeWeighting, .fast); XCTAssertEqual(a.unit, "dBA")
        let c = try MeterReading(frame: frame(tenths: 500, f1: 0x00))
        XCTAssertEqual(c.frequencyWeighting, .c); XCTAssertEqual(c.timeWeighting, .slow); XCTAssertEqual(c.unit, "dBC")
        XCTAssertTrue(try MeterReading(frame: frame(tenths: 1, f1: 0x80)).isOverRange)
        XCTAssertTrue(try MeterReading(frame: frame(tenths: 1, f1: 0x40)).isUnderRange)
        XCTAssertTrue(try MeterReading(frame: frame(tenths: 1, f1: 0x04)).isMaxMinMode)
        XCTAssertTrue(try MeterReading(frame: frame(tenths: 1, f1: 0x01)).isRecording)
        XCTAssertTrue(try MeterReading(frame: frame(tenths: 1, f2: 0x10)).isMemoryFull)
    }

    func testRejectsBadFrames() {
        XCTAssertThrowsError(try MeterReading(frame: [UInt8](repeating: 0, count: 31)))
        var noStx = frame(tenths: 1); noStx[0] = 0
        XCTAssertThrowsError(try MeterReading(frame: noStx))
        var noEtx = frame(tenths: 1); noEtx[31] = 0
        XCTAssertThrowsError(try MeterReading(frame: noEtx))
    }
}

final class SessionTests: XCTestCase {
    func testFullExchangeAgainstFakeDevice() throws {
        let dev = FakeMeterDevice()
        dev.tenthsOfDB = 723
        let session = MeterSession(transport: dev)
        let r = try session.readMeasurement()
        XCTAssertEqual(r.decibels, 72.3)
        XCTAssertEqual(r.sequenceEcho, 1)

        // Exactly what the Windows app puts on the wire:
        XCTAssertEqual(dev.featureReports[0], [0x43, 0x01, 0x07, 0, 0, 0, 0, 0])
        XCTAssertEqual(dev.outputReports[0], [0x07, 0x02, 0x41, 0, 0, 0, 0x01, 0x03])
        XCTAssertEqual(dev.featureReports[1], [0x43, 0x04, 0x20, 0, 0, 0, 0, 0])

        let r2 = try session.readMeasurement()
        XCTAssertEqual(r2.sequenceEcho, 2)
    }

    func testIdentifyReturnsModelBytes() throws {
        let f = try MeterSession(transport: FakeMeterDevice()).identify()
        XCTAssertEqual(Array(f[0x17...0x19]), Array("323".utf8))
    }

    func testRetriesTransientFeatureFailure() throws {
        let dev = FakeMeterDevice(); dev.failFeatureWrites = 2
        XCTAssertNoThrow(try MeterSession(transport: dev).readMeasurement())
    }

    func testTimeoutWhenMeterSilent() {
        let dev = FakeMeterDevice(); dev.responds = false
        let s = MeterSession(transport: dev, readTimeout: 0.05)
        XCTAssertThrowsError(try s.readMeasurement()) { XCTAssertEqual($0 as? TransportError, .timeout) }
    }

    func testNeverSendsEraseOrQuit() throws {
        let dev = FakeMeterDevice()
        let s = MeterSession(transport: dev)
        for _ in 0..<5 { _ = try s.readMeasurement() }
        _ = try s.identify()
        for c in dev.receivedCommands {
            XCTAssertTrue(c[1] == 0x41 || c[1] == 0x4B, "unexpected command \(c)")
        }
    }
}

final class MonitorTests: XCTestCase {
    private func makeMonitor(_ p: FakeProvider) -> (MeterMonitor, () -> [MeterState]) {
        var t = MeterMonitor.Timing()
        t.pollInterval = 0.02; t.idleInterval = 0.05; t.retryInterval = 0.05
        t.readTimeout = 0.05; t.maxConsecutiveFailures = 3
        let m = MeterMonitor(provider: p, timing: t)
        let lock = NSLock(); var states: [MeterState] = []
        m.onStateChange = { lock.lock(); states.append($0); lock.unlock() }
        return (m, { lock.lock(); defer { lock.unlock() }; return states })
    }

    private func wait(_ timeout: TimeInterval = 3, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; Thread.sleep(forTimeInterval: 0.01) }
        return cond()
    }

    private func isLive(_ s: MeterState?) -> Bool { if case .live = s { return true }; return false }

    func testDisconnectedWhenNothingPlugged() {
        let p = FakeProvider(); let (m, states) = makeMonitor(p)
        m.start(); defer { m.stop() }
        XCTAssertTrue(wait { states().first == .disconnected })
    }

    func testPlugInShowsLiveReadingsThenUnplugAndReplug() {
        let p = FakeProvider(); let (m, states) = makeMonitor(p)
        m.start(); defer { m.stop() }
        XCTAssertTrue(wait { states().first == .disconnected })

        p.plugIn()
        XCTAssertTrue(wait { self.isLive(states().last) })
        p.current?.tenthsOfDB = 901
        XCTAssertTrue(wait { if case .live(let r)? = states().last { return r.decibels == 90.1 }; return false })

        p.unplug()
        XCTAssertTrue(wait { states().last == .disconnected })
        XCTAssertTrue(p.current?.closed ?? false, "device handle should be closed")

        p.plugIn()
        XCTAssertTrue(wait { self.isLive(states().last) }, "should recover after replug")
    }

    func testMeterPoweredOffThenBackOn() {
        let p = FakeProvider(); let (m, states) = makeMonitor(p)
        m.start(); defer { m.stop() }
        p.plugIn()
        XCTAssertTrue(wait { self.isLive(states().last) })
        p.current?.responds = false
        XCTAssertTrue(wait { states().last == .notResponding })
        // Next open gets a healthy device again.
        p.factory = { FakeMeterDevice() }
        XCTAssertTrue(wait { self.isLive(states().last) })
    }

    func testAccessDeniedIsReported() {
        let p = FakeProvider(); p.openError = .accessDenied
        let (m, states) = makeMonitor(p)
        m.start(); defer { m.stop() }
        p.plugIn()
        XCTAssertTrue(wait { states().last == .accessDenied })
        p.openError = nil
        XCTAssertTrue(wait { self.isLive(states().last) })
    }
}
