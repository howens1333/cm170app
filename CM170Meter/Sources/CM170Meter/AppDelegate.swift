#if os(macOS)
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = MeterModel()
    private var statusItemController: StatusItemController?
    private var historyWindow: HistoryWindowController?
    private var settingsWindow: SettingsWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let history = HistoryWindowController(model: model)
        historyWindow = history
        let settings = SettingsWindowController(model: model)
        settingsWindow = settings
        statusItemController = StatusItemController(model: model, openHistory: { history.show() },
                                                    openSettings: { settings.show() })
        model.start()

        // First launch: register as a login item so the Sunday schedule works unattended.
        // It stays visible and switchable in the History window and System Settings > Login Items.
        let key = "didOfferLoginItem"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            try? LoginItem.setEnabled(true)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}
#endif
