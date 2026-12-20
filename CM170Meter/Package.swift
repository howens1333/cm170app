// swift-tools-version:5.9
import PackageDescription

var targets: [Target] = [
    // Pure Swift (Foundation only): wire protocol, parsing, polling state machine,
    // recording engine, schedule, statistics, CSV export. Unit tested on any platform.
    .target(name: "CM170Core"),

    // SQLite-backed RecordingStore.
    .target(name: "CM170Data", dependencies: ["CM170Core"]),

    // Local HTTP server: JSON API + live display page. Reads from a hub; never touches USB.
    .target(name: "CM170Server", dependencies: ["CM170Core"]),

    // macOS-only: IOKit HID transport that plugs into CM170Core.
    .target(name: "CM170HID", dependencies: ["CM170Core"]),

    // macOS-only: menu bar app (AppKit status item + NSPopover + SwiftUI content).
    .executableTarget(name: "CM170Meter", dependencies: ["CM170Core", "CM170Data", "CM170HID", "CM170Server"]),

    .testTarget(name: "CM170CoreTests", dependencies: ["CM170Core"]),
    .testTarget(name: "CM170ServerTests", dependencies: ["CM170Server", "CM170Core", "CM170Data"]),
    .testTarget(name: "CM170DataTests", dependencies: ["CM170Data", "CM170Core"]),
]

#if os(Linux)
// On macOS, SQLite comes from the SDK (`import SQLite3`). On Linux (used only for development
// and tests) it comes from the system libsqlite3.
targets.append(.systemLibrary(name: "CSQLite", pkgConfig: "sqlite3",
                              providers: [.apt(["libsqlite3-dev"])]))
if let i = targets.firstIndex(where: { $0.name == "CM170Data" }) {
    targets[i] = .target(name: "CM170Data", dependencies: ["CM170Core", "CSQLite"])
}
#endif

let package = Package(
    name: "CM170Meter",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "CM170Meter", targets: ["CM170Meter"])],
    targets: targets
)
