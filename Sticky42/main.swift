import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Created only for a real launch. Under unit tests the app is
    /// merely the test host: creating the controller would load the
    /// user's real stickies and register real hotkeys, autostart
    /// and the status item, so tests must never touch it.
    private var controller: AppController?

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo
            .environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Self.isRunningUnitTests else { return }
        let controller = AppController()
        self.controller = controller
        controller.applicationDidFinishLaunching()
    }

    func applicationShouldTerminate(
        _ sender: NSApplication
    ) -> NSApplication.TerminateReply {
        controller?.applicationShouldTerminate() ?? .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.applicationWillTerminate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        guard let controller = controller else { return false }
        controller.showOverview()
        return false
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
