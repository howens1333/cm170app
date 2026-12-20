#if os(macOS)
import AppKit
import SwiftUI
import Combine
import CM170Core

/// Menu bar icon (plus the live number while connected, and a red dot while recording)
/// and the popover it opens.
final class StatusItemController: NSObject {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var subscription: AnyCancellable?
    private let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    init(model: MeterModel, openHistory: @escaping () -> Void, openSettings: @escaping () -> Void) {
        super.init()

        let root = PopoverView(model: model,
                               openHistory: { [weak self] in self?.popover.performClose(nil); openHistory() },
                               openSettings: { [weak self] in self?.popover.performClose(nil); openSettings() })
        popover.behavior = .transient            // closes when you click elsewhere
        popover.contentSize = NSSize(width: PopoverView.size.width, height: PopoverView.size.height)
        popover.contentViewController = NSHostingController(rootView: root)

        if let button = statusItem.button {
            if let icon = NSImage(systemSymbolName: "waveform", accessibilityDescription: "CM170 sound level") {
                button.image = icon
                button.imagePosition = .imageLeading
            } else {
                button.title = "dB"
            }
            button.target = self
            button.action = #selector(togglePopover(_:))
        }

        subscription = Publishers.CombineLatest(model.$state, model.$recording)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state, recording in self?.render(state, recording) }
    }

    private func render(_ state: MeterState, _ recording: RecordingEngine.Status?) {
        guard let button = statusItem.button else { return }
        let isRecording = recording?.active != nil
        let title = NSMutableAttributedString()
        if isRecording {
            title.append(NSAttributedString(string: " \u{25CF}",
                                            attributes: [.foregroundColor: NSColor.systemRed, .font: font]))
        }
        var isLive = false
        if case .live(let reading) = state {
            isLive = true
            title.append(NSAttributedString(string: String(format: " %.1f", reading.decibels),
                                            attributes: [.font: font]))
        }
        button.attributedTitle = title
        button.appearsDisabled = !isLive && !isRecording     // dimmed icon = nothing live
        button.toolTip = isRecording ? "CM170 Meter: recording" : "CM170 Meter"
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
