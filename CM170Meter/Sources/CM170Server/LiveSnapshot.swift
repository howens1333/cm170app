import Foundation
import CM170Core

/// What the outside world is allowed to see: the current state only. No history, no stored recordings.
public struct LiveSnapshot: Equatable {
    public enum Status: String, Equatable {
        case live, connecting, disconnected, notResponding, accessDenied, error
        /// The meter claims to be live but no fresh reading has arrived recently.
        case stale
    }

    public var status: Status
    public var decibels: Double?
    public var weighting: String?          // "A" / "C"
    public var timeWeighting: String?      // "FAST" / "SLOW"
    public var overRange: Bool
    public var underRange: Bool
    public var recording: Bool
    public var recordingId: String?
    public var recordingType: String?
    public var simulated: Bool
    public var lastMeasurementAt: Date?
    public var timestamp: Date

    /// True only while the meter is delivering fresh readings.
    public var connected: Bool { status == .live }
    public var available: Bool { decibels != nil }
    public var unit: String? { weighting.map { "dB" + $0 } }

    /// Equality ignoring the two time fields (used to decide whether anything changed worth pushing).
    func sameContent(as o: LiveSnapshot) -> Bool {
        var a = self, b = o
        a.timestamp = b.timestamp; a.lastMeasurementAt = b.lastMeasurementAt
        return a == b
    }

    /// Compact JSON, written by hand so the output is identical on every platform
    /// (decibels always have exactly one decimal). Unavailable values are explicit `null`s,
    /// never zeros or last-known numbers.
    public func jsonData(timeZone: TimeZone = .current) -> Data {
        let f = ISO8601DateFormatter()
        f.timeZone = timeZone
        f.formatOptions = [.withInternetDateTime]

        func string(_ s: String?) -> String {
            guard let s = s else { return "null" }
            var out = "\""
            for ch in s.unicodeScalars {
                switch ch {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case let c where c.value < 0x20: out += String(format: "\\u%04x", c.value)
                default: out.unicodeScalars.append(ch)
                }
            }
            return out + "\""
        }
        func bool(_ b: Bool) -> String { b ? "true" : "false" }

        let fields: [(String, String)] = [
            ("available", bool(available)),
            ("connected", bool(connected)),
            ("decibels", decibels.map { String(format: "%.1f", $0) } ?? "null"),
            ("lastMeasurementAt", string(lastMeasurementAt.map { f.string(from: $0) })),
            ("overRange", bool(overRange)),
            ("recording", bool(recording)),
            ("recordingId", string(recordingId)),
            ("recordingType", string(recordingType)),
            ("simulated", bool(simulated)),
            ("status", string(status.rawValue)),
            ("timeWeighting", string(timeWeighting)),
            ("timestamp", string(f.string(from: timestamp))),
            ("underRange", bool(underRange)),
            ("unit", string(unit)),
            ("weighting", string(weighting)),
        ]
        return Data(("{" + fields.map { "\"\($0.0)\":\($0.1)" }.joined(separator: ",") + "}").utf8)
    }
}

/// The single place the API and display read from. The app's existing pipeline (the one USB
/// connection) pushes into it; the server only ever reads from it.
public final class LiveDataHub {
    private let lock = NSLock()
    private let clock: () -> Date
    /// A reading older than this is treated as unavailable.
    public var freshness: TimeInterval = 5
    public var isSimulated = false

    private var state: MeterState = .disconnected
    private var lastReading: (reading: MeterReading, at: Date)?
    private var recording: (id: UUID, kind: RecordingKind)?
    private var subscribers: [Int: (LiveSnapshot) -> Void] = [:]
    private var nextToken = 0
    private var lastPublished: LiveSnapshot?

    public init(clock: @escaping () -> Date = Date.init) { self.clock = clock }

    public func update(state newState: MeterState) {
        lock.lock()
        state = newState
        if case .live(let r) = newState, lastReading == nil || lastReading!.reading != r {
            lastReading = (r, clock())
        }
        lock.unlock()
        publishIfChanged()
    }

    public func update(reading: MeterReading) {
        lock.lock(); lastReading = (reading, clock()); lock.unlock()
        publishIfChanged()
    }

    public func update(recording status: RecordingEngine.Status) {
        lock.lock()
        recording = status.active.map { ($0.id, $0.kind) }
        lock.unlock()
        publishIfChanged()
    }

    public func snapshot() -> LiveSnapshot {
        lock.lock(); defer { lock.unlock() }
        return makeSnapshot()
    }

    /// Re-evaluate freshness (called about once a second by the server).
    public func refresh() { publishIfChanged() }

    @discardableResult
    public func subscribe(_ handler: @escaping (LiveSnapshot) -> Void) -> Int {
        lock.lock(); defer { lock.unlock() }
        nextToken += 1
        subscribers[nextToken] = handler
        return nextToken
    }

    public func unsubscribe(_ token: Int) {
        lock.lock(); subscribers[token] = nil; lock.unlock()
    }

    public var subscriberCount: Int { lock.lock(); defer { lock.unlock() }; return subscribers.count }

    // MARK: Internals (lock held)

    private func makeSnapshot() -> LiveSnapshot {
        let now = clock()
        var status: LiveSnapshot.Status
        switch state {
        case .live: status = .live
        case .connecting: status = .connecting
        case .disconnected: status = .disconnected
        case .notResponding: status = .notResponding
        case .accessDenied: status = .accessDenied
        case .failed: status = .error
        }
        var reading: MeterReading?
        if case .live(let r) = state {
            if let last = lastReading, now.timeIntervalSince(last.at) <= freshness {
                reading = last.reading
            } else {
                status = .stale
            }
            _ = r
        }
        return LiveSnapshot(
            status: status,
            decibels: reading?.decibels,
            weighting: reading?.frequencyWeighting.rawValue,
            timeWeighting: reading?.timeWeighting.rawValue,
            overRange: reading?.isOverRange ?? false,
            underRange: reading?.isUnderRange ?? false,
            recording: recording != nil,
            recordingId: recording?.id.uuidString,
            recordingType: recording?.kind.rawValue,
            simulated: isSimulated,
            lastMeasurementAt: lastReading?.at,
            timestamp: now)
    }

    private func publishIfChanged() {
        lock.lock()
        let snap = makeSnapshot()
        let changed = lastPublished.map { !$0.sameContent(as: snap) } ?? true
        if changed { lastPublished = snap }
        let handlers = changed ? Array(subscribers.values) : []
        lock.unlock()
        for h in handlers { h(snap) }
    }
}
