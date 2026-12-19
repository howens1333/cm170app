#if os(macOS)
import Foundation
import os
import CM170Core
import CM170HID

/// Bridges the background MeterMonitor to SwiftUI/AppKit on the main thread.
final class MeterModel: ObservableObject {
    @Published private(set) var state: MeterState = .disconnected

    private let monitor: MeterMonitor

    init() {
        let logger = Logger(subsystem: "CM170Meter", category: "usb")
        let log: CM170Log = { message in logger.notice("\(message, privacy: .public)") }
        monitor = MeterMonitor(provider: IOHIDDeviceProvider(log: log), log: log)
    }

    func start() {
        monitor.onStateChange = { [weak self] newState in
            DispatchQueue.main.async { self?.state = newState }
        }
        monitor.start()
    }

    func stop() { monitor.stop() }
}
#endif
