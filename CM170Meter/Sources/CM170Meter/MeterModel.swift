#if os(macOS)
import AppKit
import Foundation
import os
import CM170Core
import CM170Data
import CM170HID
import CM170Server

/// Bridges the background services (meter monitor, recording engine, local server) to SwiftUI/AppKit.
/// There is exactly one USB pipeline (`monitor`); the menu bar, the recorder and the local server all
/// consume its output. Recording and serving live here, not in any view, so they run with every window closed.
final class MeterModel: ObservableObject {
    @Published private(set) var state: MeterState = .disconnected
    @Published private(set) var recording: RecordingEngine.Status?
    @Published private(set) var storageError: String?
    @Published private(set) var serverConfig: LocalServerConfiguration
    @Published private(set) var serverStatus = LocalServerStatus(state: .disabled, port: nil, allowNetwork: false)

    let store: RecordingStore?
    let engine: RecordingEngine?
    let server: LocalServer
    /// Development only: `--simulate` replaces the USB meter with a fake one (and a separate database).
    let isSimulated: Bool

    private let hub = LiveDataHub()
    private let monitor: MeterMonitor
    private var keepAwake: NSObjectProtocol?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private enum Defaults {
        static let enabled = "localServer.enabled"
        static let port = "localServer.port"
        static let network = "localServer.allowNetwork"
    }

    init() {
        let logger = Logger(subsystem: "CM170Meter", category: "app")
        let log: CM170Log = { message in logger.notice("\(message, privacy: .public)") }

        isSimulated = CommandLine.arguments.contains("--simulate") || ProcessInfo.processInfo.environment["CM170_SIMULATE"] == "1"
        hub.isSimulated = isSimulated
        let provider: HIDDeviceProvider = isSimulated ? SimulatedMeterProvider() : IOHIDDeviceProvider(log: log)
        monitor = MeterMonitor(provider: provider, log: log)

        do {
            let file = isSimulated ? "recordings-simulated.sqlite" : "recordings.sqlite"
            let s = try SQLiteRecordingStore(path: SQLiteRecordingStore.defaultURL(fileName: file).path)
            store = s
            engine = RecordingEngine(store: s, log: log)
        } catch {
            store = nil
            engine = nil
            storageError = "Recordings are unavailable: \(error.localizedDescription)"
        }

        let d = UserDefaults.standard
        let savedPort = d.object(forKey: Defaults.port) as? Int
        serverConfig = LocalServerConfiguration(
            enabled: d.object(forKey: Defaults.enabled) as? Bool ?? true,      // on by default
            port: UInt16(exactly: savedPort ?? Int(LocalServerConfiguration.defaultPort)) ?? LocalServerConfiguration.defaultPort,
            allowNetwork: d.object(forKey: Defaults.network) as? Bool ?? false)  // this Mac only by default
        server = LocalServer(hub: hub)
    }

    func start() {
        engine?.onStatusChange = { [weak self] status in
            self?.hub.update(recording: status)
            DispatchQueue.main.async { self?.apply(status) }
        }
        monitor.onReading = { [weak self] reading in self?.hub.update(reading: reading) }
        monitor.onStateChange = { [weak self] newState in
            self?.engine?.meterStateChanged(newState)
            self?.hub.update(state: newState)
            DispatchQueue.main.async { self?.state = newState }
        }
        server.onStatusChange = { [weak self] status in
            DispatchQueue.main.async { self?.serverStatus = status }
        }
        engine?.start()
        monitor.start()
        server.apply(serverConfig)          // starts the local server automatically (unless the user turned it off)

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
        server.stop()
        engine?.stop()
        monitor.stop()
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
    }

    func toggleRecording() {
        guard let engine = engine else { return }
        if recording?.active != nil { engine.stopRecording() } else { engine.startManualRecording() }
    }

    // MARK: Local server settings

    func setServerEnabled(_ on: Bool) { updateServer { $0.enabled = on } }
    func setServerPort(_ port: UInt16) { updateServer { $0.port = port } }
    func setServerAllowsNetwork(_ on: Bool) { updateServer { $0.allowNetwork = on } }
    func restartServer() { server.restart(serverConfig) }

    private func updateServer(_ change: (inout LocalServerConfiguration) -> Void) {
        var c = serverConfig
        change(&c)
        serverConfig = c
        let d = UserDefaults.standard
        d.set(c.enabled, forKey: Defaults.enabled)
        d.set(Int(c.port), forKey: Defaults.port)
        d.set(c.allowNetwork, forKey: Defaults.network)
        server.apply(c)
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
