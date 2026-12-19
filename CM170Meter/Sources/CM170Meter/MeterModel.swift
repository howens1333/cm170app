#if os(macOS)
import AppKit
import Foundation
import os
import CM170Core
import CM170Data
import CM170HID

/// Bridges the background services (meter monitor, recording engine) to SwiftUI/AppKit.
/// Recording lives here, not in any view, so it continues whether or not the popover is open.
final class MeterModel: ObservableObject {
    @Published private(set) var state: MeterState = .disconnected
    @Published private(set) var recording: RecordingEngine.Status?
    @Published private(set) var storageError: String?

    let store: RecordingStore?
    let engine: RecordingEngine?

    private let monitor: MeterMonitor
    private var keepAwake: NSObjectProtocol?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init() {
        let logger = Logger(subsystem: "CM170Meter", category: "usb")
        let log: CM170Log = { message in logger.notice("\(message, privacy: .public)") }
        monitor = MeterMonitor(provider: IOHIDDeviceProvider(log: log), log: log)

        do {
            let s = try SQLiteRecordingStore(path: SQLiteRecordingStore.defaultURL().path)
            store = s
            engine = RecordingEngine(store: s, log: log)
        } catch {
            store = nil
            engine = nil
            storageError = "Recordings are unavailable: \(error.localizedDescription)"
        }
    }

    func start() {
        engine?.onStatusChange = { [weak self] status in
            DispatchQueue.main.async { self?.apply(status) }
        }
        monitor.onStateChange = { [weak self] newState in
            self?.engine?.meterStateChanged(newState)
            DispatchQueue.main.async { self?.state = newState }
        }
        engine?.start()
        monitor.start()

        // After sleep, or a clock / time zone change, re-evaluate the schedule immediately.
        let wake = NSWorkspace.shared.notificationCenter
        observers.append((wake, wake.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) {
            [weak self] _ in self?.engine?.kick()
        }))
        let center = NotificationCenter.default
        for name in [Notification.Name.NSSystemTimeZoneDidChange, Notification.Name.NSSystemClockDidChange] {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: nil) {
                [weak self] _ in self?.engine?.kick()
            }))
        }
    }

    func stop() {
        engine?.stop()
        monitor.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func toggleRecording() {
        guard let engine = engine else { return }
        if recording?.active != nil { engine.stopRecording() } else { engine.startManualRecording() }
    }

    private func apply(_ status: RecordingEngine.Status) {
        recording = status
        // Don't let the Mac idle-sleep mid-recording (a closed lid still sleeps it).
        if status.active != nil, keepAwake == nil {
            keepAwake = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated],
                reason: "Recording sound level measurements")
        } else if status.active == nil, let token = keepAwake {
            ProcessInfo.processInfo.endActivity(token)
            keepAwake = nil
        }
    }
}
#endif
