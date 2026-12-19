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
print("CM170Meter is a macOS menu bar app.")
#endif
