#if os(macOS)
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = MeterModel()
    private var statusItemController: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItemController = StatusItemController(model: model)
        model.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}
#endif
