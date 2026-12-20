#if os(macOS)
import AppKit

if CommandLine.arguments.contains("--probe") {
    Probe.run()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)   // menu bar only: no Dock icon, no app menu
    app.run()
}
#else
// Development harness for non-macOS machines: the real hub + HTTP server fed by a simulated meter.
// (The product is the macOS menu bar app above.)
import Foundation
import CM170Core
import CM170Server

let hub = LiveDataHub()
hub.isSimulated = true
let monitor = MeterMonitor(provider: SimulatedMeterProvider())
monitor.onReading = { hub.update(reading: $0) }
monitor.onStateChange = { hub.update(state: $0) }
monitor.start()
let server = LocalServer(hub: hub)
server.apply(LocalServerConfiguration(port: UInt16(ProcessInfo.processInfo.environment["PORT"] ?? "") ?? 8170))
print("CM170 dev harness (simulated meter): \(server.status)")
dispatchMain()
#endif
