import Foundation

public enum RecordingKind: String, Equatable, Codable {
    case manual
    case scheduled

    public var displayName: String { self == .manual ? "Manual" : "Scheduled" }
}

/// One stored measurement. The level is kept as integer tenths of a dB, exactly as the
/// meter reports it, so nothing is lost to floating point.
public struct Sample: Equatable {
    public let timestamp: Date
    public let tenths: Int
    public let weighting: MeterReading.FrequencyWeighting

    public var decibels: Double { Double(tenths) / 10.0 }

    public init(timestamp: Date, tenths: Int, weighting: MeterReading.FrequencyWeighting) {
        self.timestamp = timestamp
        self.tenths = tenths
        self.weighting = weighting
    }

    public init(timestamp: Date, reading: MeterReading) {
        self.init(timestamp: timestamp,
                  tenths: Int((reading.decibels * 10).rounded()),
                  weighting: reading.frequencyWeighting)
    }
}

/// A recording session. `end == nil` means it is still in progress.
public struct Recording: Equatable, Identifiable {
    public let id: UUID
    public let kind: RecordingKind
    public let start: Date
    public var end: Date?
    /// Filled in by `RecordingStore.recordings()`.
    public var sampleCount: Int

    public init(id: UUID = UUID(), kind: RecordingKind, start: Date, end: Date? = nil, sampleCount: Int = 0) {
        self.id = id; self.kind = kind; self.start = start; self.end = end; self.sampleCount = sampleCount
    }

    public var isActive: Bool { end == nil }

    public func duration(at now: Date = Date()) -> TimeInterval {
        max(0, (end ?? now).timeIntervalSince(start))
    }
}

/// Persistent storage for recordings. Implemented with SQLite in `CM170Data`.
public protocol RecordingStore: AnyObject {
    func createRecording(_ recording: Recording) throws
    func finishRecording(id: UUID, end: Date) throws
    func addSample(_ sample: Sample, to id: UUID) throws

    /// Newest first, including any recording still in progress.
    func recordings() throws -> [Recording]
    func recording(id: UUID) throws -> Recording?
    func unfinishedRecordings() throws -> [Recording]
    func samples(for id: UUID) throws -> [Sample]
    func lastSampleDate(for id: UUID) throws -> Date?
    func sampleCount(for id: UUID) throws -> Int

    func setting(_ key: String) throws -> String?
    func setSetting(_ key: String, _ value: String?) throws
}
