// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CM170Meter",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "CM170Meter", targets: ["CM170Meter"]),
    ],
    targets: [
        // Pure Swift (Foundation only): wire protocol, parsing, polling state machine.
        // Builds and is unit-tested on any platform.
        .target(name: "CM170Core"),

        // macOS-only: IOKit HID transport that plugs into CM170Core.
        .target(name: "CM170HID", dependencies: ["CM170Core"]),

        // macOS-only: menu bar app (AppKit status item + NSPopover + SwiftUI content).
        .executableTarget(name: "CM170Meter", dependencies: ["CM170Core", "CM170HID"]),

        .testTarget(name: "CM170CoreTests", dependencies: ["CM170Core"]),
    ]
)
