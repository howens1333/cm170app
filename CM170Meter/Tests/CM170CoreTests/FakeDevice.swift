import Foundation
@testable import CM170Core

/// Simulates the device side of the protocol as reverse-engineered from the Windows
/// software. This checks our implementation is self-consistent with that reading of
/// the protocol; it cannot prove the real hardware behaves identically.
final class FakeMeterDevice: HIDTransport {
    var reportSizes = HIDReportSizes.holtekDefault

    // Scriptable behaviour
    var tenthsOfDB: Int = 585
    var flags1: UInt8 = 0x08 | 0x10          // A-weighted, FAST
    var flags2: UInt8 = 0
    var responds = true
    var failFeatureWrites = 0                // fail the next N feature writes
    var removed = false

    // Observations
    private(set) var featureReports: [[UInt8]] = []
    private(set) var outputReports: [[UInt8]] = []
    private(set) var receivedCommands: [[UInt8]] = []
    private(set) var closed = false

    private var expectedCommandBytes = 0
    private var commandBuffer: [UInt8] = []
    private var pendingReadLength = 0
    private var pendingResponse: [UInt8] = []
    private var inputQueue: [[UInt8]] = []
    private let lock = NSCondition()

    func sendFeatureReport(_ bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        if removed { throw TransportError.disconnected }
        if failFeatureWrites > 0 { failFeatureWrites -= 1; throw TransportError.ioFailure(code: -1) }
        featureReports.append(bytes)
        precondition(bytes.count == reportSizes.feature)
        precondition(bytes[0] == 0x43)
        let len = Int(bytes[2]) | (Int(bytes[3]) << 8)
        switch bytes[1] {
        case 0x01: expectedCommandBytes = len; commandBuffer = []
        case 0x04:
            pendingReadLength = len
            deliverResponseIfReady()
        default: preconditionFailure("unknown control op")
        }
    }

    func sendOutputReport(_ bytes: [UInt8]) throws {
        lock.lock(); defer { lock.unlock() }
        if removed { throw TransportError.disconnected }
        outputReports.append(bytes)
        precondition(bytes.count == reportSizes.output)
        let n = Int(bytes[0])
        precondition(n >= 1 && n <= reportSizes.output - 1)
        commandBuffer.append(contentsOf: bytes[1...n])
        if commandBuffer.count >= expectedCommandBytes && expectedCommandBytes > 0 {
            receivedCommands.append(commandBuffer)
            handle(command: commandBuffer)
            commandBuffer = []; expectedCommandBytes = 0
        }
    }

    private func handle(command c: [UInt8]) {
        guard responds, c.count == 7, c[0] == 2, c[6] == 3 else { return }
        var f = [UInt8](repeating: 0, count: 32)
        f[0] = 2; f[31] = 3
        f[1] = flags1; f[2] = flags2
        f[5] = UInt8(tenthsOfDB >> 8); f[6] = UInt8(tenthsOfDB & 0xFF)
        if c[1] == 0x41 { f[0x1E] = c[5] }
        if c[1] == 0x4B { f[0x17] = 0x33; f[0x18] = 0x32; f[0x19] = 0x33 }
        pendingResponse = f
    }

    /// The device sends the response only after the host's read request (43 04 ...).
    private func deliverResponseIfReady() {
        guard !pendingResponse.isEmpty else { return }
        let data = Array(pendingResponse.prefix(pendingReadLength))
        pendingResponse = []
        var i = 0
        while i < data.count {
            let n = min(reportSizes.input - 1, data.count - i)
            var r = [UInt8](repeating: 0xFF, count: reportSizes.input)
            r[0] = UInt8(n)
            for k in 0..<n { r[1 + k] = data[i + k] }
            inputQueue.append(r)
            i += n
        }
        lock.broadcast()
    }

    func flushInputReports() {
        lock.lock(); inputQueue.removeAll(); lock.unlock()
    }

    func receiveInputReport(timeout: TimeInterval) throws -> [UInt8] {
        lock.lock(); defer { lock.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while inputQueue.isEmpty {
            if removed { throw TransportError.disconnected }
            if !lock.wait(until: deadline) { throw TransportError.timeout }
        }
        return inputQueue.removeFirst()
    }

    func close() { lock.lock(); closed = true; lock.unlock() }
}

final class FakeProvider: HIDDeviceProvider {
    var onDevicesChanged: (() -> Void)?
    private let lock = NSLock()
    private var _present = false
    private(set) var current: FakeMeterDevice?
    var openError: TransportError?
    var factory: () -> FakeMeterDevice = { FakeMeterDevice() }

    var isDevicePresent: Bool { lock.lock(); defer { lock.unlock() }; return _present }
    func start() {}
    func stop() {}

    func plugIn() { lock.lock(); _present = true; lock.unlock(); onDevicesChanged?() }
    func unplug() {
        lock.lock(); _present = false; let d = current; lock.unlock()
        d?.removed = true
        onDevicesChanged?()
    }

    func openDevice() throws -> HIDTransport {
        if let e = openError { throw e }
        let d = factory()
        lock.lock(); current = d; lock.unlock()
        return d
    }
}
