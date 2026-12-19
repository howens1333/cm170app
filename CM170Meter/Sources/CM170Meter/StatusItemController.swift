#if os(macOS)
import AppKit
import SwiftUI
import CM170Core
import Combine

/// Menu bar icon (plus the live number while connected) and the popover it opens.
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var subscription: AnyCancellable?

    init(model: MeterModel) {
        super.init()

        popover.behavior = .transient            // closes when you click elsewhere
        popover.contentSize = NSSize(width: PopoverView.size.width, height: PopoverView.size.height)
        popover.contentViewController = NSHostingController(rootView: PopoverView(model: model))

        if let button = statusItem.button {
            if let icon = NSImage(systemSymbolName: "waveform", accessibilityDescription: "CM170 sound level") {
                button.image = icon
                button.imagePosition = .imageLeading
            } else {
                button.title = "dB"
            }
            button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        subscription = model.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.render($0) }
    }

    private func render(_ state: MeterState) {
        guard let button = statusItem.button else { return }
        if case .live(let reading) = state {
            button.appearsDisabled = false
            button.title = String(format: " %.1f", reading.decibels)
        } else {
            button.appearsDisabled = true       // dimmed icon = no live reading
            button.title = ""
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
#endif
