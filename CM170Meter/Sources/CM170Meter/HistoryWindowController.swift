#if os(macOS)
import AppKit
import SwiftUI

/// The separate "Recordings" window, so the popover stays small.
final class HistoryWindowController {
    private var window: NSWindow?
    private let model: MeterModel
    private let history: HistoryModel

    init(model: MeterModel) {
        self.model = model
        self.history = HistoryModel(store: model.store)
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: HistoryView(model: model, history: history))
            let w = NSWindow(contentViewController: host)
            w.title = "CM170 Recordings"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 860, height: 540))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        history.reload()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
#endif
