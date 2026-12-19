import Foundation

/// Owns recording sessions: manual start/stop, the weekly schedule, 5-second sampling and persistence.
///
/// Rules (see README "Recording rules"):
///  * At most one session exists at any time, so there is only ever one measurement stream.
///  * Every sample is written to the store the moment it is taken; a crash loses at most one sample.
///  * Samples are only stored from live readings. While the meter is unavailable nothing is invented;
///    the recording simply has a gap.
///  * Scheduled sessions end at the window's end. Manual sessions end only when the user stops them,
///    even if they overlap a window. A session started manually before the window opens is not
///    duplicated or converted when the window arrives.
///  * If the user stops a recording during a window, the schedule stays quiet for the rest of that window.
public final class RecordingEngine {
    public struct Status: Equatable {
        public var active: Recording?
        public var sampleCount: Int
        public var lastSample: Sample?
        /// True while the meter is delivering live readings.
        public var meterLive: Bool
        public var schedule: WeeklySchedule
        public var nextScheduledStart: Date?
        public var errorMessage: String?
    }

    public var onStatusChange: ((Status) -> Void)?
    /// Fired when a session starts or finishes (not for every sample).
    public var onRecordingsChanged: (() -> Void)?

    public let sampleInterval: TimeInterval

    // Internal so tests can drive it deterministically.
    let queue = DispatchQueue(label: "cm170.recorder")

    private let store: RecordingStore
    private var calendar: Calendar
    private let clock: () -> Date
    private let runsTimer: Bool
    private let log: CM170Log?

    // Queue-confined state.
    private var running = false
    private var schedule = WeeklySchedule.sundayMorning
    private var suppressedWindowStart: Date?
    private var active: Recording?
    private var activeWindowEnd: Date?
    private var sampleCount = 0
    private var lastSample: Sample?
    private var nextSampleAt = Date.distantFuture
    private var latestReading: MeterReading?
    private var lastError: String?
    private var retryStartAfter = Date.distantPast
    private var generation = 0
    private var lastStatus: Status?

    private enum Key { static let schedule = "schedule"; static let suppressed = "suppressedWindowStart" }

    public init(store: RecordingStore,
                calendar: Calendar = .autoupdatingCurrent,
                sampleInterval: TimeInterval = 5,
                clock: @escaping () -> Date = Date.init,
                runsTimer: Bool = true,
                log: CM170Log? = nil) {
        self.store = store
        self.calendar = calendar
        self.sampleInterval = sampleInterval
        self.clock = clock
        self.runsTimer = runsTimer
        self.log = log
    }

    // MARK: Public API (thread-safe)

    public func start() {
        queue.async {
            guard !self.running else { return }
            self.running = true
            self.loadSettings()
            let now = self.clock()
            self.recoverUnfinished(now: now)
            self.tick(now)
        }
    }

    /// Graceful shutdown: finalizes any active session so the data is complete.
    public func stop() {
        queue.sync {
            let now = clock()
            running = false
            generation += 1
            if active != nil { endSession(at: now) }
            publish(now)
        }
    }

    public func startManualRecording() {
        queue.async {
            let now = self.clock()
            if self.active == nil { _ = self.begin(.manual, at: now, windowEnd: nil) }
            self.tick(now)
        }
    }

    /// User-initiated stop (manual or scheduled session).
    public func stopRecording() {
        queue.async {
            let now = self.clock()
            guard self.active != nil else { return }
            self.endSession(at: now)
            if let w = self.schedule.window(containing: now, calendar: self.calendar) {
                self.setSuppressed(w.start)       // the user's stop wins for the rest of this window
            }
            self.tick(now)
        }
    }

    public func setScheduleEnabled(_ enabled: Bool) {
        queue.async {
            let now = self.clock()
            self.schedule.enabled = enabled
            self.persistSchedule()
            if enabled {
                self.setSuppressed(nil)
            } else if self.active?.kind == .scheduled {
                self.endSession(at: now)
            }
            self.tick(now)
        }
    }

    public func meterStateChanged(_ state: MeterState) {
        queue.async {
            if case .live(let reading) = state { self.latestReading = reading } else { self.latestReading = nil }
            self.tick(self.clock())
        }
    }

    /// Re-evaluate now (system wake, clock or time zone change).
    public func kick() {
        queue.async { self.tick(self.clock()) }
    }

    public var status: Status { queue.sync { makeStatus(clock()) } }

    // MARK: Core

    func tick(_ now: Date) {
        guard running else { return }

        // 1. A scheduled session ends exactly at its window's end.
        if let a = active, a.kind == .scheduled, let end = activeWindowEnd, now >= end {
            endSession(at: end)
        }

        // 2. Take a sample when one is due and the meter is live.
        if let a = active, now >= nextSampleAt, let reading = latestReading {
            let sample = Sample(timestamp: now, reading: reading)
            do {
                try store.addSample(sample, to: a.id)
                sampleCount += 1
                lastSample = sample
                lastError = nil
            } catch {
                lastError = "Could not save a measurement: \(error.localizedDescription)"
                log?(lastError!)
            }
            // Keep a steady cadence; if we were late (meter just connected, sleep), restart it from now.
            nextSampleAt = now.timeIntervalSince(nextSampleAt) > 0.5
                ? now.addingTimeInterval(sampleInterval)
                : nextSampleAt.addingTimeInterval(sampleInterval)
        }

        // 3. Start the scheduled session if we are inside a window, nothing is recording, and the
        //    user has not stopped this window. This also covers launching late (missed start).
        if active == nil, schedule.enabled, now >= retryStartAfter,
           let w = schedule.window(containing: now, calendar: calendar),
           !isSuppressed(w.start) {
            if !begin(.scheduled, at: now, windowEnd: w.end) { retryStartAfter = now.addingTimeInterval(10) }
        }

        publish(now)
        scheduleNext(now)
    }

    @discardableResult
    private func begin(_ kind: RecordingKind, at now: Date, windowEnd: Date?) -> Bool {
        let recording = Recording(kind: kind, start: now)
        do { try store.createRecording(recording) }
        catch {
            lastError = "Could not start recording: \(error.localizedDescription)"
            log?(lastError!)
            return false
        }
        active = recording
        activeWindowEnd = windowEnd
        sampleCount = 0
        lastSample = nil
        nextSampleAt = now           // first sample as soon as a live reading exists
        lastError = nil
        log?("recording started (\(kind.rawValue))")
        onRecordingsChanged?()
        return true
    }

    private func endSession(at end: Date) {
        guard let a = active else { return }
        do { try store.finishRecording(id: a.id, end: max(end, a.start)) }
        catch {
            lastError = "Could not finalize recording: \(error.localizedDescription)"
            log?(lastError!)
        }
        log?("recording finished (\(sampleCount) samples)")
        active = nil
        activeWindowEnd = nil
        nextSampleAt = .distantFuture
        onRecordingsChanged?()
    }

    private func recoverUnfinished(now: Date) {
        let unfinished = (try? store.unfinishedRecordings()) ?? []
        for r in unfinished {
            let last = (try? store.lastSampleDate(for: r.id)) ?? nil
            let lastActivity = last ?? r.start
            if active == nil, r.kind == .scheduled, schedule.enabled,
               let w = schedule.window(containing: now, calendar: calendar), w.contains(r.start),
               now.timeIntervalSince(lastActivity) < 120 {
                // The app was interrupted a moment ago in the middle of this window: carry on in the same session.
                active = r
                activeWindowEnd = w.end
                sampleCount = (try? store.sampleCount(for: r.id)) ?? 0
                nextSampleAt = now
                log?("resumed interrupted scheduled recording")
            } else {
                try? store.finishRecording(id: r.id, end: max(lastActivity, r.start))
                log?("closed interrupted recording")
            }
        }
        if !unfinished.isEmpty { onRecordingsChanged?() }
    }

    // MARK: Settings

    private func loadSettings() {
        if let json = (try? store.setting(Key.schedule)) ?? nil,
           let data = json.data(using: .utf8),
           let saved = try? JSONDecoder().decode(WeeklySchedule.self, from: data) {
            schedule = saved
        }
        if let text = (try? store.setting(Key.suppressed)) ?? nil, let t = TimeInterval(text) {
            suppressedWindowStart = Date(timeIntervalSince1970: t)
        }
    }

    private func persistSchedule() {
        if let data = try? JSONEncoder().encode(schedule), let json = String(data: data, encoding: .utf8) {
            try? store.setSetting(Key.schedule, json)
        }
    }

    private func setSuppressed(_ date: Date?) {
        suppressedWindowStart = date
        try? store.setSetting(Key.suppressed, date.map { String($0.timeIntervalSince1970) })
    }

    private func isSuppressed(_ windowStart: Date) -> Bool {
        guard let s = suppressedWindowStart else { return false }
        return abs(s.timeIntervalSince(windowStart)) < 1
    }

    // MARK: Status + timer

    private func makeStatus(_ now: Date) -> Status {
        Status(active: active, sampleCount: sampleCount, lastSample: lastSample,
               meterLive: latestReading != nil, schedule: schedule,
               nextScheduledStart: schedule.enabled ? schedule.nextWindowStart(after: now, calendar: calendar) : nil,
               errorMessage: lastError)
    }

    private func publish(_ now: Date) {
        let s = makeStatus(now)
        guard s != lastStatus else { return }
        lastStatus = s
        onStatusChange?(s)
    }

    private func scheduleNext(_ now: Date) {
        guard running, runsTimer else { return }
        var delay: TimeInterval = 30
        if active != nil {
            delay = 1
            let untilSample = nextSampleAt.timeIntervalSince(now)
            delay = min(delay, untilSample > 0 ? untilSample : 0.25)      // 0.25: due, waiting for the meter
            if let end = activeWindowEnd { delay = min(delay, max(0.02, end.timeIntervalSince(now))) }
        } else if schedule.enabled, let next = schedule.nextWindowStart(after: now, calendar: calendar) {
            delay = min(30, max(0.02, next.timeIntervalSince(now)))
        }
        generation += 1
        let token = generation
        // Wall-clock deadline so timers keep correct time across system sleep.
        queue.asyncAfter(wallDeadline: .now() + max(0.02, delay)) { [weak self] in
            guard let self = self, self.running, token == self.generation else { return }
            self.tick(self.clock())
        }
    }
}
